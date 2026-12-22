/**
 * MIB-177: turns a verified Retell webhook into a contract note request.
 * Called by RetellWebhookService (route /retell/webhook) after the signature check.
 *
 * For a call_analyzed event with a verified contract (collected dynamic variable
 * verified_contract_id) and the agent's post-call contract_note, publishes one
 * Retell_Call_Note__e. RetellCallNoteTrigger saves the note as the Retell integration user.
 * Returns "queued", "ignored" (other events) or "skipped: ...".
 */
public without sharing class RetellCallNotePublisher {

    @TestVisible
    private static final Integer MAX_NOTE_LENGTH = 5000;
    private static final Integer MAX_CALL_ID_LENGTH = 64;

    public static String handle(String body) {
        Map<String, Object> root;
        try {
            root = asMap(JSON.deserializeUntyped(body));
        } catch (Exception e) {
            return 'ignored';
        }
        if (root == null || text(root.get('event')) != 'call_analyzed') {
            return 'ignored';
        }
        Map<String, Object> call = asMap(root.get('call'));
        if (call == null) {
            return 'ignored';
        }
        Map<String, Object> vars = asMap(call.get('collected_dynamic_variables'));
        String contractId = vars == null ? null : text(vars.get('verified_contract_id'));
        if (!isContractId(contractId)) {
            return 'skipped: no verified contract';
        }
        Map<String, Object> analysis = asMap(call.get('call_analysis'));
        Map<String, Object> custom = analysis == null ? null : asMap(analysis.get('custom_analysis_data'));
        String note = custom == null ? null : text(custom.get('contract_note'));
        if (String.isBlank(note)) {
            return 'skipped: no contract_note';
        }
        String callId = text(call.get('call_id'));
        if (String.isBlank(callId) || callId.length() > MAX_CALL_ID_LENGTH) {
            return 'skipped: no call_id';
        }

        Database.SaveResult result = EventBus.publish(new Retell_Call_Note__e(
            Contract_Id__c = contractId,
            Retell_Call_Id__c = callId,
            Call_Started_At__c = toDatetime(call.get('start_timestamp')),
            Note_Text__c = note.left(MAX_NOTE_LENGTH)
        ));
        if (!result.isSuccess()) {
            throw new PublishException(result.getErrors()[0].getMessage());
        }
        return 'queued';
    }

    private static Boolean isContractId(String value) {
        if (String.isBlank(value)) {
            return false;
        }
        try {
            return Id.valueOf(value).getSobjectType() == InsurancePolicy.SObjectType;
        } catch (Exception e) {
            return false;
        }
    }

    private static Map<String, Object> asMap(Object value) {
        return value instanceof Map<String, Object> ? (Map<String, Object>) value : null;
    }

    private static String text(Object value) {
        return value == null ? null : String.valueOf(value).trim();
    }

    // Retell's start_timestamp is epoch milliseconds
    private static Datetime toDatetime(Object value) {
        String raw = text(value);
        return String.isNotBlank(raw) && raw.isNumeric() && raw.length() <= 15 ? Datetime.newInstance(Long.valueOf(raw)) : null;
    }

    private class PublishException extends Exception {}
}