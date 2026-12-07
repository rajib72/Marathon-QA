public class NotificationEventKeyGenerator {
    
    private static final String NULL_VALUE = '__NULL__';
    private static final String CLAIM_APPROVED_EVENT_CODE = 'CLAIM_APPROVED';

    // Transaction-local observations, separated by record and monitored field.
    // These are identity tokens, not a static 'already processed' flag.
    private static Map<String, FieldOccurrence> fieldOccurrences =
        new Map<String, FieldOccurrence>();

    private class FieldOccurrence {
        private String currentValue;
        private String token;

        private FieldOccurrence(String currentValue) {
            this.currentValue = currentValue;
        }
    }
    
    private NotificationEventKeyGenerator() {
    }
    
    /**
* Generates a unique internal identifier for one outbox event.
*
* This value is used for internal tracing and may later be supplied
* to the app team as an idempotency or correlation identifier.
*/
    public static String generateEventId() {
        return EncodingUtil.convertToHex(
            Crypto.generateAesKey(128)
        );
    }
    
    /**
* Generates a deterministic key for a record-change event.
*
* The event timestamp allows the same record to legitimately
* re-enter the same qualifying status later and generate a new event.
*/
    public static String forRecordEvent(
        String eventCode,
        Id sourceRecordId,
        String changedField,
        String oldValue,
        String newValue,
        Datetime eventTime
    ) {
        validateRequiredValue(eventCode, 'eventCode');
        validateRequiredValue(
            sourceRecordId == null
            ? null
            : String.valueOf(sourceRecordId),
            'sourceRecordId'
        );
        
        Datetime resolvedEventTime =
            eventTime == null ? System.now() : eventTime;
        
        String canonicalValue = String.join(
            new List<String>{
                normalize(eventCode),
                    String.valueOf(sourceRecordId),
                    normalize(changedField),
                    normalizeNullable(oldValue),
                    normalizeNullable(newValue),
                    String.valueOf(resolvedEventTime.getTime())
                    },
            '|'
        );
        
        return generateHash(canonicalValue);
    }
    
    /**
* Generates the deterministic key for the Claim Approved
* notification.
*
* Only one CLAIM_APPROVED notification is permitted for each
* parent Claim, regardless of how many eligible Claim Items later
* transition to Authorized.
*
* The Claim Id is intentionally used instead of the ClaimItem Id,
* and no event timestamp is included.
*/
    public static String forClaimApproved(
        Id claimId
    ) {
        validateRequiredValue(
            claimId == null
            ? null
            : String.valueOf(claimId),
            'claimId'
        );
        
        String canonicalValue = String.join(
            new List<String>{
                CLAIM_APPROVED_EVENT_CODE,
                    String.valueOf(claimId)
                    },
            '|'
        );
        
        return generateHash(
            canonicalValue
        );
    }
    
    /**
* Generates a deterministic reminder key.
*
* One reminder is permitted per:
* InsurancePolicy + Expiration Date.
*
* If the expiration date later changes, the newly calculated date
* generates a different key and becomes independently eligible.
*/
    public static String forContractExpiryReminder(
        Id insurancePolicyId,
        Date expirationDate
    ) {
        validateRequiredValue(
            insurancePolicyId == null
            ? null
            : String.valueOf(insurancePolicyId),
            'insurancePolicyId'
        );
        
        validateRequiredValue(
            expirationDate == null
            ? null
            : String.valueOf(expirationDate),
            'expirationDate'
        );
        
        String canonicalValue = String.join(
            new List<String>{
                'CONTRACT_EXPIRY_REMINDER_90',
                    String.valueOf(insurancePolicyId),
                    String.valueOf(expirationDate)
                    },
            '|'
        );
        
        return generateHash(canonicalValue);
    }
    
    /**
     * Observe every saved value of a monitored field, including values
     * which do not qualify for a notification. This re-arms the field
     * when it leaves a qualifying value and later returns to it.
     * No DML, SOQL or dispatch is performed here.
     */
    public static void observeFieldValue(
        Id sourceRecordId,
        String changedField,
        String newValue
    ) {
        String fieldKey = buildFieldKey(sourceRecordId, changedField);
        FieldOccurrence occurrence = fieldOccurrences.get(fieldKey);

        // Apex String equality is consistent with the existing status
        // comparisons. Null is retained as an actual observed value.
        if (occurrence == null || occurrence.currentValue != newValue) {
            fieldOccurrences.put(fieldKey, new FieldOccurrence(newValue));
        }
    }

    /**
     * Reuses the same event key for repeated observations of one field
     * occurrence within the transaction, even if event timestamps differ.
     * A genuinely observed different field value creates a new occurrence.
     * Call only after the existing old/new qualification check succeeds.
     *
     * Database uniqueness remains authoritative. A rolled-back insert can
     * be attempted again with the same key; this method never skips DML.
     */
    public static String forObservedRecordEvent(
        String eventCode,
        Id sourceRecordId,
        String changedField,
        String newValue
    ) {
        validateRequiredValue(eventCode, 'eventCode');
        observeFieldValue(sourceRecordId, changedField, newValue);

        String fieldKey = buildFieldKey(sourceRecordId, changedField);
        FieldOccurrence occurrence = fieldOccurrences.get(fieldKey);
        if (occurrence.token == null) {
            occurrence.token = generateEventId();
        }

        return generateHash(JSON.serialize(new List<String>{
            'FIELD_OCCURRENCE_V1',
            normalize(eventCode),
            String.valueOf(sourceRecordId),
            normalize(changedField),
            occurrence.token
        }));
    }

    private static String buildFieldKey(Id sourceRecordId, String changedField) {
        validateRequiredValue(
            sourceRecordId == null ? null : String.valueOf(sourceRecordId),
            'sourceRecordId'
        );
        validateRequiredValue(changedField, 'changedField');
        return String.valueOf(sourceRecordId) + '|' + normalize(changedField);
    }

    private static String generateHash(String canonicalValue) {
        return EncodingUtil.convertToHex(
            Crypto.generateDigest(
                'SHA-256',
                Blob.valueOf(canonicalValue)
            )
        );
    }
    
    private static String normalize(String value) {
        return String.isBlank(value)
            ? ''
            : value.trim().toUpperCase();
    }
    
    private static String normalizeNullable(String value) {
        return value == null
            ? NULL_VALUE
            : value.trim();
    }
    
    private static void validateRequiredValue(
        String value,
        String parameterName
    ) {
        if (String.isBlank(value)) {
            throw new IllegalArgumentException(
                parameterName + ' is required.'
            );
        }
    }
}