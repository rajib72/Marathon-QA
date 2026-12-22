/**
 * MIB-179: creates the claim for the Retell create_claim function. Called by
 * RetellClaimIntakeService after its checks, in the same request, as the Retell integration user,
 * so that user creates and owns the claim, as on internal claims.
 *
 * Same two steps as the screen flow Create_New_Claim_from_Contract:
 *   1. insert the claim with only contract, holder account, record type Regular, claim type,
 *      source and call ID (Status left to its default, Open; Name "CL-YYMM." for now);
 *   2. update it with the claim number ("CL-YYMM.<Claim_Autonumber__c>") and the intake details.
 * Doing the details in the update keeps Prevent_Processing_of_Ineligible_Claims from blocking a
 * new claim whose repair date or mileage is outside the coverage window (it skips saves that
 * change those fields; eligibility is decided by the adjuster, as on internal claims).
 *
 * Auto claims: Basic_Fields_Validation blocks any update that leaves Repair Date filled while
 * Miles, Labor Rate, Repair Order Number, Parts Warranty or Driven/Towed is blank. The bot doesn't
 * collect Parts Warranty, so for auto claims the date the vehicle came in goes into Summary and
 * Repair Date stays blank for the adjuster.
 *
 * One claim per Retell call ID, kept in the standard field Source System Identifier (with Source
 * System = "Retell AI"); RetellClaimIntakeService checks it before calling. If the claim can't be
 * saved, the caller logs the error and saveFailedNote keeps the intake as a note on the contract,
 * "AI Claim Intake - Not Created - <date time> ET".
 *
 * Why the standard field and not a custom one: Claim checks field access even in system-mode
 * Apex, and a new custom field would be readable only by the Retell user; the other profiles
 * already have Source System Identifier.
 */
public without sharing class RetellClaimRequestHandler {

    @TestVisible
    private static final String FAILED_NOTE_PREFIX = 'AI Claim Intake - Not Created - ';
    public static final String SOURCE_SYSTEM = 'Retell AI';
    private static final String TIME_ZONE = RetellClaimIntakeService.TIME_ZONE;

    @TestVisible
    private static Boolean forceFailure = false;

    private static final Map<String, String> LABELS = new Map<String, String>{
        'caller_type' => 'Caller type', 'complaint' => 'Complaint', 'cause' => 'What failed and why',
        'recommended_repair' => 'Recommended repair', 'diagnosed' => 'Diagnosed',
        'needed_to_diagnose' => 'Needed to diagnose', 'repair_order_number' => 'Repair order number',
        'date_in' => 'Date vehicle came in', 'visit_date' => 'Technician visit date',
        'date_first_noticed' => 'Date first noticed', 'odometer' => 'Odometer',
        'driven_or_towed' => 'Driven or towed', 'labor_rate' => 'Shop labor rate',
        'estimate_parts' => 'Estimate - parts total', 'estimate_labor_hours' => 'Estimate - labor hours',
        'estimate_total' => 'Estimate - total', 'shop_name' => 'Shop or company', 'shop_city' => 'Shop city',
        'shop_state' => 'Shop state', 'contact_name' => 'Service advisor or technician',
        'callback_number' => 'Callback number', 'email' => 'Email', 'item' => 'Item or system',
        'brand' => 'Brand', 'model' => 'Model', 'serial' => 'Serial', 'location_in_home' => 'Location in home',
        'gas_or_electric' => 'Gas or electric'
    };

    /**
     * Does nothing. Only so the first version's RetellClaimRequestTrigger, still in MAC QA, compiles
     * until it is deleted there by hand (it never reached main, so the pipeline can't delete it).
     * Remove this method once QA's trigger, subscriber config and Retell_Claim_Request__e are gone.
     */
    public static void handleAfterInsert(List<SObject> events) {
        return;
    }

    // ---------------------------------------------------------------------------------
    // Claim
    // ---------------------------------------------------------------------------------

    /** Creates the claim and returns its number. Throws if it can't be saved (caller rolls back). */
    public static String createClaim(InsurancePolicy contract, String callId, Datetime calledAt, Map<String, String> intake) {
        Datetime callTime = calledAt == null ? Datetime.now() : calledAt;
        String numberPrefix = 'CL-' + callTime.format('yyMM', TIME_ZONE) + '.';
        String contractType = contract.RecordType?.Name;

        Claim claim = new Claim(
            Name = numberPrefix,
            PolicyNumberId = contract.Id,
            AccountId = contract.NameInsuredId,
            RecordTypeId = regularRecordTypeId(),
            ClaimType = contractType == RetellClaimIntakeService.AUTO_RECORD_TYPE ? 'Auto'
                : contractType == RetellClaimIntakeService.HOME_RECORD_TYPE ? 'Home' : null,
            SourceSystem = SOURCE_SYSTEM,
            SourceSystemIdentifier = callId
        );
        insert claim;
        if (forceFailure) {
            throw new IntakeException('Forced failure (test)');
        }

        String autonumber = [SELECT Claim_Autonumber__c FROM Claim WHERE Id = :claim.Id].Claim_Autonumber__c;
        Claim details = new Claim(Id = claim.Id, Name = numberPrefix + autonumber);
        applyIntake(details, intake, contractType == RetellClaimIntakeService.AUTO_RECORD_TYPE, callTime, callId);
        update details;
        return details.Name;
    }

    /** Maps the intake onto the claim; anything that doesn't fit a field goes to Summary. */
    @TestVisible
    private static void applyIntake(Claim claim, Map<String, String> intake, Boolean isAuto, Datetime callTime, String callId) {
        List<String> summary = new List<String>();
        Set<String> used = new Set<String>();

        claim.Complaints__c = take(intake, 'complaint', 2000, used);
        claim.Cause__c = take(intake, 'cause', 2000, used);
        claim.Correction__c = take(intake, 'recommended_repair', 2000, used);
        claim.ReportNumber = take(intake, 'repair_order_number', 100, used);
        claim.RepairShop = take(intake, 'shop_name', 100, used);
        claim.Service_Contact__c = take(intake, 'contact_name', 255, used);

        String location = joinNonBlank(new List<String>{ intake.get('shop_city'), intake.get('shop_state') }, ', ');
        if (String.isNotBlank(location)) {
            claim.RepairShopLocation = location;
            used.addAll(new Set<String>{ 'shop_city', 'shop_state' });
        }

        claim.Mileage__c = toNumber(intake.get('odometer'));
        if (claim.Mileage__c != null) {
            used.add('odometer');
        }
        claim.Labor_Rate__c = toNumber(intake.get('labor_rate'));
        if (claim.Labor_Rate__c != null) {
            used.add('labor_rate');
        }
        String drivenOrTowed = toDrivenOrTowed(intake.get('driven_or_towed'));
        if (drivenOrTowed != null) {
            claim.Driven_or_Towed_In__c = drivenOrTowed;
            used.add('driven_or_towed');
        }
        String phone = toPhone(intake.get('callback_number'));
        if (phone != null) {
            claim.Service_Phone_Number__c = phone;
            used.add('callback_number');
        }
        String email = intake.get('email');
        if (String.isNotBlank(email) && email.length() <= 80
            && Pattern.matches('[^@\\s]+@[^@\\s]+\\.[A-Za-z]{2,}', email)) {
            claim.Repair_Email__c = email;
            used.add('email');
        }

        // Repair Date: date in (auto), visit date (contractor), date first noticed (homeowner),
        // else the call date
        String caller = intake.get('caller_type');
        String dateKey = caller == 'contractor' ? 'visit_date' : caller == 'homeowner' ? 'date_first_noticed' : 'date_in';
        Date reportDate = toDate(intake.get(dateKey));
        if (reportDate != null) {
            used.add(dateKey);
        } else {
            reportDate = Date.valueOf(callTime.format('yyyy-MM-dd', TIME_ZONE));
        }
        Boolean autoFieldsComplete = claim.Mileage__c != null && claim.Labor_Rate__c != null
            && String.isNotBlank(claim.ReportNumber) && String.isNotBlank(claim.Parts_Warranty__c)
            && String.isNotBlank(claim.Driven_or_Towed_In__c);
        if (!isAuto || autoFieldsComplete) {
            // Noon Eastern, so the date shows the same for every user
            claim.ReportDate = Datetime.newInstanceGmt(reportDate, Time.newInstance(17, 0, 0, 0));
        } else {
            used.remove(dateKey);
            if (!intake.containsKey(dateKey)) {
                summary.add('Repair date (call date): ' + String.valueOf(reportDate));
            }
        }

        for (String key : RetellClaimIntakeService.INTAKE_KEYS) {
            if (!used.contains(key) && intake.containsKey(key)) {
                summary.add(LABELS.get(key) + ': ' + intake.get(key));
            }
        }
        summary.add('Started by the Retell voice bot. Call ID: ' + callId);
        claim.Summary = String.join(summary, '\n').left(32000);
    }

    // ---------------------------------------------------------------------------------
    // Failure note
    // ---------------------------------------------------------------------------------

    public static void saveFailedNote(Id contractId, String callId, Datetime calledAt, Map<String, String> intake, String reason) {
        try {
            List<String> lines = new List<String>{
                'The Retell voice bot collected this claim intake, but the claim could not be created. Please enter the claim by hand.'
            };
            for (String key : RetellClaimIntakeService.INTAKE_KEYS) {
                if (intake.containsKey(key)) {
                    lines.add(LABELS.get(key) + ': ' + intake.get(key));
                }
            }
            lines.add('Retell call ID: ' + callId);
            lines.add('Why it failed (for an admin): ' + String.valueOf(reason).left(500));
            ContentNote note = new ContentNote(Title = failedNoteTitle(calledAt), Content = Blob.valueOf(toHtml(lines)));
            insert note;
            insert new ContentDocumentLink(
                ContentDocumentId = note.Id, LinkedEntityId = contractId, ShareType = 'I', Visibility = 'AllUsers');
        } catch (Exception e) {
            QDX_Log.error('MIB-179 Retell call ' + callId + ': intake note not saved on ' + contractId + ': ' + e.getMessage());
        }
    }

    @TestVisible
    private static String failedNoteTitle(Datetime calledAt) {
        Datetime callTime = calledAt == null ? Datetime.now() : calledAt;
        return FAILED_NOTE_PREFIX + callTime.format('yyyy-MM-dd h:mm a', TIME_ZONE) + ' ET';
    }

    private static String toHtml(List<String> lines) {
        List<String> paragraphs = new List<String>();
        for (String line : lines) {
            paragraphs.add('<p>' + line.escapeXml() + '</p>');
        }
        return String.join(paragraphs, '');
    }

    // ---------------------------------------------------------------------------------
    // Value helpers
    // ---------------------------------------------------------------------------------

    private static String take(Map<String, String> intake, String key, Integer maxLength, Set<String> used) {
        String value = intake.get(key);
        if (String.isBlank(value)) {
            return null;
        }
        if (value.length() <= maxLength) {
            used.add(key);
        }
        return value.left(maxLength);
    }

    /** "$1,450.50", "45,000 miles", "125 per hour" -> number; anything else -> null. */
    @TestVisible
    private static Decimal toNumber(String value) {
        if (String.isBlank(value)) {
            return null;
        }
        String cleaned = value.toLowerCase()
            .replaceAll('(miles|mile|mi|dollars|dollar|per hour|an hour|/hr|/hour|hours|hrs|hr)', '')
            .replaceAll('[\\s$,]', '');
        return Pattern.matches('\\d{1,9}(\\.\\d{1,2})?', cleaned) ? Decimal.valueOf(cleaned) : null;
    }

    /** "2026-12-15" or "12/15/2026" -> Date; anything else -> null. */
    @TestVisible
    private static Date toDate(String value) {
        if (String.isBlank(value)) {
            return null;
        }
        try {
            if (Pattern.matches('\\d{4}-\\d{2}-\\d{2}', value)) {
                return Date.valueOf(value);
            }
            if (Pattern.matches('\\d{1,2}/\\d{1,2}/\\d{4}', value)) {
                List<String> parts = value.split('/');
                return Date.newInstance(Integer.valueOf(parts[2]), Integer.valueOf(parts[0]), Integer.valueOf(parts[1]));
            }
        } catch (Exception e) {
            return null;
        }
        return null;
    }

    @TestVisible
    private static String toDrivenOrTowed(String value) {
        String lower = value == null ? '' : value.toLowerCase();
        if (lower.contains('tow')) {
            return 'Towed';
        }
        if (lower.contains('driv') || lower.contains('drove')) {
            return 'Driven';
        }
        return null;
    }

    /** 10 digits (or 11 starting with 1) -> (555) 555-0100; anything else -> null. */
    @TestVisible
    private static String toPhone(String value) {
        String digits = value == null ? '' : value.replaceAll('[^0-9]', '');
        if (digits.length() == 11 && digits.startsWith('1')) {
            digits = digits.substring(1);
        }
        if (digits.length() != 10) {
            return null;
        }
        return '(' + digits.left(3) + ') ' + digits.substring(3, 6) + '-' + digits.substring(6);
    }

    private static String joinNonBlank(List<String> values, String separator) {
        List<String> kept = new List<String>();
        for (String value : values) {
            if (String.isNotBlank(value)) {
                kept.add(value.trim());
            }
        }
        return String.join(kept, separator);
    }


    // Regular when the running user may use it (the Retell user gets it from Integration_Retell);
    // otherwise left to the user's default. Apex tests run this trigger as the Automated Process
    // user, which has no Claim record types.
    private static Id regularRecordTypeId() {
        Schema.RecordTypeInfo info = Schema.SObjectType.Claim.getRecordTypeInfosByDeveloperName().get('Regular');
        return info != null && info.isAvailable() ? info.getRecordTypeId() : null;
    }


    private class IntakeException extends Exception {}
}