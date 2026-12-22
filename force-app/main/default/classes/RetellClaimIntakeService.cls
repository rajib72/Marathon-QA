/**
 * MIB-179: the Retell in-call custom function create_claim, run as the Retell integration user.
 * Design: Jira MIB-179, decisions/2026-12-retell-claim-creation.md.
 *
 * Retell calls RetellWebhookService (/retell/function/create_claim) on the public Retell Site.
 * The Site's guest user can't read Policy Contracts or Claims (FSC insurance objects need the FSC
 * Insurance licence), so after its signature check it forwards the unchanged body and
 * X-Retell-Signature to this endpoint, logged in as the Retell user (RetellClaimForwarder,
 * client credentials of API Client - Retell). This class checks the signature again (it can be
 * reached with the app's credentials alone), then:
 *   1. contract exists and Status = Active                       else contract_not_active
 *   2. last name matches the contract holder (any one part of a
 *      two-part name); ZIP required and matched for home, matched
 *      for auto when one was given                                else not_verified
 *   3. caller type: repair_shop on auto; homeowner or contractor
 *      on home                                                     else not_allowed
 *   4. complaint and callback_number given                        else missing_fields
 *   5. no claim with this call ID, and no Open claim on the
 *      contract created today (Eastern time)                      else duplicate + claim_number
 *   6. creates the claim (RetellClaimRequestHandler)              -> created + claim_number
 * Who the caller is and which contract they were verified on come from the call's dynamic
 * variables, never from the bot's arguments.
 *
 * Every answer is JSON {"status": ...} (plus "claim_number" or "missing") with HTTP 200, so the
 * bot can read it; 401 for a bad signature. If the claim can't be saved: "error", and the intake is
 * saved as a note on the contract.
 */
@RestResource(urlMapping='/RetellClaim/*')
global without sharing class RetellClaimIntakeService {

    public static final String CREATED = 'created';
    public static final String DUPLICATE = 'duplicate';
    public static final String CONTRACT_NOT_ACTIVE = 'contract_not_active';
    public static final String NOT_VERIFIED = 'not_verified';
    public static final String NOT_ALLOWED = 'not_allowed';
    public static final String MISSING_FIELDS = 'missing_fields';
    public static final String ERROR = 'error';

    public static final String AUTO_RECORD_TYPE = 'Auto Warranty';
    public static final String HOME_RECORD_TYPE = 'Home Warranty';
    public static final String TIME_ZONE = 'America/New_York';

    private static final Integer MAX_CALL_ID_LENGTH = 64;
    private static final Integer MAX_VALUE_LENGTH = 2000;

    /** Argument names of the create_claim function, in the order they're shown to adjusters. */
    public static final List<String> INTAKE_KEYS = new List<String>{
        'caller_type', 'complaint', 'cause', 'recommended_repair', 'diagnosed', 'needed_to_diagnose',
        'repair_order_number', 'date_in', 'visit_date', 'date_first_noticed', 'odometer',
        'driven_or_towed', 'labor_rate', 'estimate_parts', 'estimate_labor_hours', 'estimate_total',
        'shop_name', 'shop_city', 'shop_state', 'contact_name', 'callback_number', 'email',
        'item', 'brand', 'model', 'serial', 'location_in_home', 'gas_or_electric'
    };

    public static final Map<String, Set<String>> ALLOWED_CALLERS = new Map<String, Set<String>>{
        AUTO_RECORD_TYPE => new Set<String>{ 'repair_shop' },
        HOME_RECORD_TYPE => new Set<String>{ 'homeowner', 'contractor' }
    };

    @TestVisible
    private static Datetime nowOverride;

    @HttpPost
    global static void receive() {
        RestRequest req = RestContext.request;
        String body = req.requestBody == null ? '' : req.requestBody.toString();
        String signature = null;
        if (req.headers != null) {
            for (String key : req.headers.keySet()) {
                if (key != null && key.equalsIgnoreCase('x-retell-signature')) {
                    signature = req.headers.get(key);
                }
            }
        }
        Integer statusCode = 200;
        Map<String, Object> response;
        if (!RetellWebhookService.signatureIsValid(body, signature)) {
            statusCode = 401;
            response = result('invalid signature');
        } else {
            response = handle(body);
        }
        RestResponse res = RestContext.response;
        res.statusCode = statusCode;
        res.addHeader('Content-Type', 'application/json');
        res.responseBody = Blob.valueOf(JSON.serialize(response));
    }

    public static Map<String, Object> handle(String body) {
        Map<String, Object> root;
        try {
            root = asMap(JSON.deserializeUntyped(body));
        } catch (Exception e) {
            root = null;
        }
        Map<String, Object> call = root == null ? null : asMap(root.get('call'));
        Map<String, Object> args = root == null ? null : asMap(root.get('args'));
        if (call == null || args == null) {
            return result(ERROR);
        }
        String callId = text(call.get('call_id'));
        if (String.isBlank(callId) || callId.length() > MAX_CALL_ID_LENGTH) {
            return result(ERROR);
        }

        // 1. Contract
        Map<String, Object> vars = variables(call);
        Id contractId = toContractId(text(vars.get('verified_contract_id')));
        if (contractId == null) {
            return result(NOT_VERIFIED);
        }
        List<InsurancePolicy> contracts = [
            SELECT Id, Status, NameInsuredId, RecordType.Name, Postal_Code__c, NameInsured.LastName, NameInsured.BillingPostalCode
            FROM InsurancePolicy WHERE Id = :contractId LIMIT 1
        ];
        if (contracts.isEmpty()) {
            return result(NOT_VERIFIED);
        }
        InsurancePolicy contract = contracts[0];
        if (contract.Status != 'Active') {
            return result(CONTRACT_NOT_ACTIVE);
        }
        String contractType = contract.RecordType?.Name;
        Boolean isHome = contractType == HOME_RECORD_TYPE;

        // 2. Caller
        List<String> lastNames = new List<String>{
            text(vars.get('last_name')), text(vars.get('last_name_part1')), text(vars.get('last_name_part2'))
        };
        String holderZip = isHome ? contract.Postal_Code__c : contract.NameInsured?.BillingPostalCode;
        if (!lastNameMatches(contract.NameInsured?.LastName, lastNames)
            || !zipMatches(holderZip, text(vars.get('zip_code')), isHome)) {
            return result(NOT_VERIFIED);
        }

        // 3. Caller type
        Map<String, String> intake = intake(args);
        String callerType = intake.get('caller_type');
        if (!ALLOWED_CALLERS.containsKey(contractType) || !ALLOWED_CALLERS.get(contractType).contains(callerType)) {
            return result(NOT_ALLOWED);
        }

        // 4. Required answers
        List<String> missing = new List<String>();
        for (String key : new List<String>{ 'complaint', 'callback_number' }) {
            if (String.isBlank(intake.get(key))) {
                missing.add(key);
            }
        }
        if (!missing.isEmpty()) {
            Map<String, Object> response = result(MISSING_FIELDS);
            response.put('missing', String.join(missing, ', '));
            return response;
        }

        // 5. Duplicates
        String existing = duplicateClaimNumber(contractId, callId);
        if (existing != null) {
            Map<String, Object> response = result(DUPLICATE);
            response.put('claim_number', existing);
            return response;
        }

        // 6. Create
        Datetime calledAt = toDatetime(call.get('start_timestamp'));
        Savepoint sp = Database.setSavepoint();
        try {
            String claimNumber = RetellClaimRequestHandler.createClaim(contract, callId, calledAt, intake);
            Map<String, Object> response = result(CREATED);
            response.put('claim_number', claimNumber);
            return response;
        } catch (Exception e) {
            Database.rollback(sp);
            QDX_Log.error('MIB-179 Retell call ' + callId + ': claim not created on ' + contractId + ': '
                + e.getMessage() + ' | ' + e.getStackTraceString());
            RetellClaimRequestHandler.saveFailedNote(contractId, callId, calledAt, intake, e.getMessage());
            QDX_Log.publish();
            return result(ERROR);
        }
    }

    // ---------------------------------------------------------------------------------
    // Checks
    // ---------------------------------------------------------------------------------

    /** Any given name (or any part of one) equals the holder's last name or one of its parts. */
    @TestVisible
    private static Boolean lastNameMatches(String holderLastName, List<String> given) {
        Set<String> holderForms = nameForms(holderLastName);
        if (holderForms.isEmpty()) {
            return false;
        }
        for (String name : given) {
            for (String form : nameForms(name)) {
                if (holderForms.contains(form)) {
                    return true;
                }
            }
        }
        return false;
    }

    // "Smith-Jones" -> {smithjones, smith, jones}; "O'Brien" -> {obrien}
    private static Set<String> nameForms(String name) {
        Set<String> forms = new Set<String>();
        if (String.isBlank(name)) {
            return forms;
        }
        addForm(forms, name);
        for (String part : name.split('[\\s\\-]+')) {
            addForm(forms, part);
        }
        return forms;
    }

    private static void addForm(Set<String> forms, String value) {
        String letters = value.toLowerCase().replaceAll('[^a-z]', '');
        if (String.isNotBlank(letters)) {
            forms.add(letters);
        }
    }

    /** Home: required and must match. Auto: must match when the caller gave one. */
    @TestVisible
    private static Boolean zipMatches(String onFile, String given, Boolean required) {
        String givenZip = zip5(given);
        if (givenZip == null) {
            return !required;
        }
        return givenZip == zip5(onFile);
    }

    private static String zip5(String value) {
        String digits = value == null ? '' : value.replaceAll('[^0-9]', '');
        return digits.length() >= 5 ? digits.left(5) : null;
    }

    private static String duplicateClaimNumber(Id contractId, String callId) {
        for (Claim claim : [
            SELECT Name FROM Claim
            WHERE SourceSystem = :RetellClaimRequestHandler.SOURCE_SYSTEM AND SourceSystemIdentifier = :callId LIMIT 1
        ]) {
            return claim.Name;
        }
        Datetime dayStart = startOfTodayEastern();
        for (Claim claim : [
            SELECT Name FROM Claim
            WHERE PolicyNumberId = :contractId AND Status = 'Open' AND CreatedDate >= :dayStart
            ORDER BY CreatedDate DESC LIMIT 1
        ]) {
            return claim.Name;
        }
        return null;
    }

    /** Midnight today in Eastern time, as a Datetime. */
    @TestVisible
    private static Datetime startOfTodayEastern() {
        Datetime now = nowOverride == null ? Datetime.now() : nowOverride;
        Date today = Date.valueOf(now.format('yyyy-MM-dd', TIME_ZONE));
        Datetime midnightGmt = Datetime.newInstanceGmt(today, Time.newInstance(0, 0, 0, 0));
        Integer offsetMs = TimeZone.getTimeZone(TIME_ZONE).getOffset(midnightGmt);
        return midnightGmt.addSeconds(-offsetMs / 1000);
    }

    // ---------------------------------------------------------------------------------
    // Parsing
    // ---------------------------------------------------------------------------------

    /** Known argument names only, trimmed and capped; caller_type normalized ("Repair shop" -> repair_shop). */
    @TestVisible
    private static Map<String, String> intake(Map<String, Object> args) {
        Map<String, String> values = new Map<String, String>();
        for (String key : INTAKE_KEYS) {
            String value = text(args.get(key));
            if (String.isNotBlank(value)) {
                values.put(key, value.left(MAX_VALUE_LENGTH));
            }
        }
        if (values.containsKey('caller_type')) {
            values.put('caller_type', values.get('caller_type').toLowerCase().replaceAll('[\\s\\-]+', '_'));
        }
        return values;
    }

    // Collected (extracted during the call) variables win over the ones the call started with
    private static Map<String, Object> variables(Map<String, Object> call) {
        Map<String, Object> vars = new Map<String, Object>();
        for (String key : new List<String>{ 'retell_llm_dynamic_variables', 'collected_dynamic_variables' }) {
            Map<String, Object> found = asMap(call.get(key));
            if (found != null) {
                vars.putAll(found);
            }
        }
        return vars;
    }

    private static Id toContractId(String value) {
        if (String.isBlank(value)) {
            return null;
        }
        try {
            Id candidate = Id.valueOf(value);
            return candidate.getSobjectType() == InsurancePolicy.SObjectType ? candidate : null;
        } catch (Exception e) {
            return null;
        }
    }

    private static Map<String, Object> result(String status) {
        return new Map<String, Object>{ 'status' => status };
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

}