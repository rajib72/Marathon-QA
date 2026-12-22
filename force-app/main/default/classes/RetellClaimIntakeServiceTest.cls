/**
 * MIB-179: tests for the Retell create_claim endpoint RetellClaimIntakeService (/RetellClaim/,
 * run as the Retell user in real use), with signed requests like Retell's. The guest-to-Retell-user
 * hop is in RetellClaimForwarderTest; claim building details in RetellClaimRequestHandlerTest.
 */
@isTest
private class RetellClaimIntakeServiceTest {

    private static final String KEY = 'test-webhook-key';
    private static final String URI = '/RetellClaim/';
    private static final Long CALL_START_MS = 1797359400000L; // 2026-12-15 1:30 PM Eastern

    @TestSetup
    static void setup() {
        insert new Retell_Setting__c(SetupOwnerId = UserInfo.getOrganizationId(), Webhook_Key__c = KEY);
        Account autoHolder = holder('Smith-Jones', '30001-1234');
        Account homeHolder = holder('Rivera', '30002');
        insert new List<Account>{ autoHolder, homeHolder };
        insert new List<InsurancePolicy>{
            contract(autoHolder.Id, 'Auto Warranty', 'Active', 'RTLAUTO0001', null),
            contract(homeHolder.Id, 'Home Warranty', 'Active', 'RTLHOME0001', '30301'),
            contract(autoHolder.Id, 'Auto Warranty', 'Active', 'RTLAUTO0002', null)
        };
        // ContractTriggerHandler sets Status from the dates on insert, so the inactive one is set afterwards
        update new InsurancePolicy(Id = contractId('RTLAUTO0002'), Status = 'Expired');
    }

    @isTest
    static void repairShopOnActiveAutoContractCreatesOneClaim() {
        Id contractId = contractId('RTLAUTO0001');
        String body = request('call_auto1', vars(contractId, 'JONES', null), repairShopArgs());

        Test.startTest();
        Map<String, Object> result = post(URI, body, signed(body));
        Test.stopTest(); // delivers the event

        System.assertEquals(200, result.get('httpStatus'), 'Answered with 200 so the bot can read it');
        System.assertEquals('created', result.get('status'), 'Created');

        assertClaimCreated(contractId);
        Claim claim = [
            SELECT Name, Status, CreatedById, PolicyNumberId, AccountId, ClaimType, RecordType.DeveloperName, SourceSystem,
                SourceSystemIdentifier, Complaints__c, Cause__c, Correction__c, ReportNumber, ReportDate, Mileage__c,
                Driven_or_Towed_In__c, Labor_Rate__c, RepairShop, RepairShopLocation, Service_Contact__c,
                Service_Phone_Number__c, Repair_Email__c, Summary, Claim_Autonumber__c
            FROM Claim WHERE PolicyNumberId = :contractId
        ];
        InsurancePolicy contract = [SELECT NameInsuredId FROM InsurancePolicy WHERE Id = :contractId];
        System.assertEquals('CL-2612.' + claim.Claim_Autonumber__c, claim.Name, 'Claim number like the Create Claim flow');
        System.assertEquals(claim.Name, result.get('claim_number'), 'Claim number given back to the bot');
        System.assertEquals('Open', claim.Status, 'Default status');
        System.assertEquals(contract.NameInsuredId, claim.AccountId, 'Contract holder');
        System.assertEquals('Auto', claim.ClaimType, 'Auto contract');
        Schema.RecordTypeInfo regular = Schema.SObjectType.Claim.getRecordTypeInfosByDeveloperName().get('Regular');
        if (regular != null && regular.isAvailable() && claim.CreatedById == UserInfo.getUserId()) {
            System.assertEquals('Regular', claim.RecordType.DeveloperName, 'Record type Regular');
        }
        System.assertEquals('Retell AI', claim.SourceSystem, 'Source');
        System.assertEquals('call_auto1', claim.SourceSystemIdentifier, 'Call ID');
        System.assertEquals('Grinding noise when turning', claim.Complaints__c, 'Complaint');
        System.assertEquals('Front wheel bearing failed', claim.Cause__c, 'Cause');
        System.assertEquals('Replace front wheel bearing', claim.Correction__c, 'Correction');
        System.assertEquals('RO-5521', claim.ReportNumber, 'Repair order number');
        System.assert(claim.Mileage__c == 45210, 'Odometer');
        System.assertEquals('Towed', claim.Driven_or_Towed_In__c, 'Towed in');
        System.assert(claim.Labor_Rate__c == 125, 'Labor rate');
        System.assertEquals('Test Auto Repair', claim.RepairShop, 'Shop');
        System.assertEquals('Austin, TX', claim.RepairShopLocation, 'Shop location');
        System.assertEquals('Advisor One', claim.Service_Contact__c, 'Service advisor');
        System.assertEquals('(555) 555-0100', claim.Service_Phone_Number__c, 'Callback number');
        System.assertEquals('shop@example.com', claim.Repair_Email__c, 'Email');
        System.assertEquals(null, claim.ReportDate, 'Auto: Parts Warranty is never collected, so Repair Date waits for the adjuster');
        System.assert(claim.Summary.contains('Date vehicle came in: 2026-12-14'), 'Date in kept in Summary');
        System.assert(claim.Summary.contains('Estimate - total: $1,450'), 'Estimate in Summary');
        System.assert(claim.Summary.contains('Caller type: repair_shop'), 'Caller type in Summary');
        System.assert(claim.Summary.contains('Call ID: call_auto1'), 'Call ID in Summary');
    }

    @isTest
    static void homeownerOnHomeContractCreatesClaim() {
        Id contractId = contractId('RTLHOME0001');
        Map<String, Object> args = new Map<String, Object>{
            'caller_type' => 'Homeowner', 'complaint' => 'Water heater not heating', 'item' => 'Water heater',
            'gas_or_electric' => 'Gas', 'date_first_noticed' => '2026-12-13', 'callback_number' => '555-555-0101',
            'location_in_home' => 'Garage'
        };
        String body = request('call_home1', vars(contractId, 'rivera', '30301'), args);

        Test.startTest();
        Map<String, Object> result = post(URI, body, signed(body));
        Test.stopTest();

        System.assertEquals('created', result.get('status'), 'Created');
        assertClaimCreated(contractId);
        Claim claim = [SELECT ClaimType, ReportDate, Complaints__c, Summary FROM Claim WHERE PolicyNumberId = :contractId];
        System.assertEquals('Home', claim.ClaimType, 'Home contract');
        System.assertEquals(Date.newInstance(2026, 12, 13), Date.valueOf(claim.ReportDate.format('yyyy-MM-dd', 'America/New_York')),
            'Homeowner: Repair Date = date first noticed');
        System.assert(claim.Summary.contains('Gas or electric: Gas'), 'Home details in Summary');
    }

    @isTest
    static void contractorOnHomeContractCreatesClaim() {
        Id contractId = contractId('RTLHOME0001');
        Map<String, Object> args = new Map<String, Object>{
            'caller_type' => 'contractor', 'complaint' => 'AC not cooling', 'visit_date' => '12/15/2026',
            'callback_number' => '15555550102', 'shop_name' => 'Cool Air LLC'
        };
        String body = request('call_home2', vars(contractId, 'Rivera', '30301-0000'), args);

        Test.startTest();
        Map<String, Object> result = post(URI, body, signed(body));
        Test.stopTest();

        System.assertEquals('created', result.get('status'), 'Created');
        assertClaimCreated(contractId);
        Claim claim = [SELECT ReportDate, RepairShop, Service_Phone_Number__c FROM Claim WHERE PolicyNumberId = :contractId];
        System.assertEquals(Date.newInstance(2026, 12, 15), Date.valueOf(claim.ReportDate.format('yyyy-MM-dd', 'America/New_York')),
            'Contractor: Repair Date = visit date');
        System.assertEquals('Cool Air LLC', claim.RepairShop, 'Company');
        System.assertEquals('(555) 555-0102', claim.Service_Phone_Number__c, 'Leading 1 dropped');
    }

    @isTest
    static void inactiveContractIsRefused() {
        Id contractId = contractId('RTLAUTO0002');
        System.assertEquals('Expired', [SELECT Status FROM InsurancePolicy WHERE Id = :contractId].Status, 'Precondition');
        String body = request('call_inactive', vars(contractId, 'Jones', null), repairShopArgs());

        Test.startTest();
        Map<String, Object> result = post(URI, body, signed(body));
        Test.stopTest();

        System.assertEquals('contract_not_active', result.get('status'), 'Expired is not Active');
        System.assertEquals(0, [SELECT COUNT() FROM Claim], 'No claim');
    }

    @isTest
    static void unverifiedCallersAreRefused() {
        Id autoId = contractId('RTLAUTO0001');
        Id homeId = contractId('RTLHOME0001');
        Map<String, Object> homeArgs = new Map<String, Object>{
            'caller_type' => 'homeowner', 'complaint' => 'Leak', 'callback_number' => '5555550103' };
        List<String> bodies = new List<String>{
            request('call_v1', vars(autoId, 'Smyth', null), repairShopArgs()),          // wrong last name
            request('call_v2', vars(autoId, 'Jones', '99999'), repairShopArgs()),       // auto: wrong ZIP given
            request('call_v3', vars(homeId, 'Rivera', '99999'), homeArgs),              // home: wrong ZIP
            request('call_v4', vars(homeId, 'Rivera', null), homeArgs),                 // home: no ZIP
            request('call_v5', vars(null, 'Jones', null), repairShopArgs()),            // no verified contract
            request('call_v6', vars([SELECT Id FROM Account LIMIT 1].Id, 'Jones', null), repairShopArgs()) // not a contract Id
        };

        Test.startTest();
        for (String body : bodies) {
            System.assertEquals('not_verified', post(URI, body, signed(body)).get('status'), body);
        }
        Test.stopTest();

        System.assertEquals(0, [SELECT COUNT() FROM Claim], 'No claim');
    }

    @isTest
    static void wrongCallerTypeIsRefused() {
        Map<String, Object> customerArgs = repairShopArgs();
        customerArgs.put('caller_type', 'customer');
        Map<String, Object> shopOnHome = repairShopArgs();
        String auto = request('call_t1', vars(contractId('RTLAUTO0001'), 'Jones', null), customerArgs);
        String home = request('call_t2', vars(contractId('RTLHOME0001'), 'Rivera', '30301'), shopOnHome);

        Test.startTest();
        Map<String, Object> r1 = post(URI, auto, signed(auto));
        Map<String, Object> r2 = post(URI, home, signed(home));
        Test.stopTest();

        System.assertEquals('not_allowed', r1.get('status'), 'Customers never start auto claims');
        System.assertEquals('not_allowed', r2.get('status'), 'Repair shops are for auto contracts');
        System.assertEquals(0, [SELECT COUNT() FROM Claim], 'No claim');
    }

    @isTest
    static void missingAnswersAreListed() {
        Map<String, Object> args = new Map<String, Object>{ 'caller_type' => 'repair_shop', 'complaint' => '  ' };
        String body = request('call_m1', vars(contractId('RTLAUTO0001'), 'Smith', null), args);

        Test.startTest();
        Map<String, Object> result = post(URI, body, signed(body));
        Test.stopTest();

        System.assertEquals('missing_fields', result.get('status'), 'Missing');
        System.assertEquals('complaint, callback_number', result.get('missing'), 'Which ones');
        System.assertEquals(0, [SELECT COUNT() FROM Claim], 'No claim');
    }

    @isTest
    static void sameCallIsADuplicate() {
        Id contractId = contractId('RTLAUTO0001');
        // The first request for this call creates the claim
        String first = request('call_d1', vars(contractId, 'Jones', null), repairShopArgs());
        String existingName = (String) post(URI, first, signed(first)).get('claim_number');
        System.assert(existingName != null && existingName.startsWith('CL-'), 'First request created the claim');
        String body = request('call_d1', vars(contractId, 'Jones', null), repairShopArgs());

        Test.startTest();
        Map<String, Object> result = post(URI, body, signed(body));
        Test.stopTest();

        System.assertEquals('duplicate', result.get('status'), 'Same call');
        System.assertEquals(existingName, result.get('claim_number'), 'Its claim number');
        System.assertEquals(1, [SELECT COUNT() FROM Claim], 'No new claim');
    }

    @isTest
    static void openClaimCreatedTodayIsADuplicate() {
        Id contractId = contractId('RTLAUTO0001');
        insert new Claim(Name = 'CL-TEST.2', PolicyNumberId = contractId, Status = 'Open');
        String body = request('call_d2', vars(contractId, 'Jones', null), repairShopArgs());

        Test.startTest();
        Map<String, Object> result = post(URI, body, signed(body));
        Test.stopTest();

        System.assertEquals('duplicate', result.get('status'), 'Open claim created today');
        System.assertEquals('CL-TEST.2', result.get('claim_number'), 'Its claim number');
        System.assertEquals(1, [SELECT COUNT() FROM Claim], 'No new claim');
    }

    @isTest
    static void openClaimFromAnEarlierDayDoesNotBlock() {
        Id contractId = contractId('RTLAUTO0001');
        Claim older = new Claim(Name = 'CL-TEST.3', PolicyNumberId = contractId, Status = 'Open');
        insert older;
        Test.setCreatedDate(older.Id, Datetime.now().addDays(-2));
        String body = request('call_e1', vars(contractId, 'Jones', null), repairShopArgs());

        Test.startTest();
        Map<String, Object> result = post(URI, body, signed(body));
        Test.stopTest();

        System.assertEquals('created', result.get('status'), 'Earlier Open claim does not block');
        System.assertEquals(2, [SELECT COUNT() FROM Claim WHERE PolicyNumberId = :contractId], 'New claim created');
    }

    @isTest
    static void badSignatureAndBadRequestsAreRejected() {
        String body = request('call_s1', vars(contractId('RTLAUTO0001'), 'Jones', null), repairShopArgs());
        String noCallId = request(null, vars(contractId('RTLAUTO0001'), 'Jones', null), repairShopArgs());
        String notJson = 'not json';

        Test.startTest();
        Map<String, Object> unsigned = post(URI, body, null);
        Map<String, Object> wrongKey = post(URI, body, signature(body, Datetime.now().getTime(), 'wrong-key'));
        Map<String, Object> r1 = post(URI, noCallId, signed(noCallId));
        Map<String, Object> r2 = post(URI, notJson, signed(notJson));
        Test.stopTest();

        System.assertEquals(401, unsigned.get('httpStatus'), 'No signature');
        System.assertEquals(401, wrongKey.get('httpStatus'), 'Wrong key');
        System.assertEquals('error', r1.get('status'), 'No call ID');
        System.assertEquals('error', r2.get('status'), 'Not JSON');
        System.assertEquals(0, [SELECT COUNT() FROM Claim], 'No claim');
    }

    @isTest
    static void helpers() {
        System.assert(RetellClaimIntakeService.lastNameMatches('Smith-Jones', new List<String>{ 'jones' }), 'Second part');
        System.assert(RetellClaimIntakeService.lastNameMatches('De La Cruz', new List<String>{ null, 'cruz', null }), 'Part of three');
        System.assert(RetellClaimIntakeService.lastNameMatches('O\'Brien', new List<String>{ 'OBRIEN' }), 'Punctuation and case');
        System.assert(!RetellClaimIntakeService.lastNameMatches('Smith', new List<String>{ 'Smit' }), 'Close is not a match');
        System.assert(!RetellClaimIntakeService.lastNameMatches(null, new List<String>{ 'Smith' }), 'No holder name');
        System.assert(RetellClaimIntakeService.zipMatches('30001-1234', '30001', false), 'ZIP+4 on file');
        System.assert(RetellClaimIntakeService.zipMatches('30001', null, false), 'Auto: none given is fine');
        System.assert(!RetellClaimIntakeService.zipMatches('30001', null, true), 'Home: required');

        // 2026-12-16 01:00 UTC is still 2026-12-15 in Eastern time: the day starts 2026-12-15 05:00 UTC
        RetellClaimIntakeService.nowOverride = Datetime.newInstanceGmt(2026, 12, 16, 1, 0, 0);
        System.assertEquals(Datetime.newInstanceGmt(2026, 12, 15, 5, 0, 0), RetellClaimIntakeService.startOfTodayEastern(), 'EST');
        RetellClaimIntakeService.nowOverride = Datetime.newInstanceGmt(2026, 7, 4, 12, 0, 0);
        System.assertEquals(Datetime.newInstanceGmt(2026, 7, 4, 4, 0, 0), RetellClaimIntakeService.startOfTodayEastern(), 'EDT');
    }

    // ---------------------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------------------

    private static Account holder(String lastName, String zip) {
        // Sold_Contract_Validation needs a phone or email on the customer
        Account acc = TestDataFactory.createAccount(false);
        acc.LastName = lastName;
        acc.BillingPostalCode = zip;
        acc.Phone = '5555550100';
        return acc;
    }

    private static InsurancePolicy contract(Id accountId, String recordTypeName, String status, String name, String postalCode) {
        InsurancePolicy policy = TestDataFactory.createInsurancePolicy(false, accountId);
        policy.Name = name;
        policy.RecordTypeId = Schema.SObjectType.InsurancePolicy.getRecordTypeInfosByName().get(recordTypeName).getRecordTypeId();
        policy.Status = status;
        policy.Sale_Date__c = Date.today();
        policy.Postal_Code__c = postalCode;
        if (recordTypeName == 'Home Warranty') {
            policy.Option_1__c = null; // TestDataFactory's 'Salvaged' is an auto-only option
            // Sold_Contract_Validation: the covered home's details are required on home contracts
            policy.Address_1__c = '1 Test St';
            policy.City__c = 'Austin';
            policy.State__c = 'TX';
            policy.Residential_Type__c = 'Single Family';
            policy.Square_Foot__c = 1500;
            policy.Number_of_Units__c = 1;
        }
        return policy;
    }

    // If the handler couldn't create the claim, its fallback note on the contract says why
    private static void assertClaimCreated(Id contractId) {
        if ([SELECT COUNT() FROM Claim WHERE PolicyNumberId = :contractId] > 0) {
            return;
        }
        List<String> notes = new List<String>();
        for (ContentDocumentLink link : [
            SELECT ContentDocumentId FROM ContentDocumentLink
            WHERE LinkedEntityId = :contractId AND ContentDocument.FileType = 'SNOTE'
        ]) {
            String content = [SELECT Content FROM ContentNote WHERE Id = :link.ContentDocumentId].Content.toString();
            notes.add(content.contains('Why it failed') ? content.substringAfter('Why it failed') : content.left(200));
        }
        System.assert(false, 'No claim created: ' + String.join(notes, ' | '));
    }

    private static Id contractId(String name) {
        return [SELECT Id FROM InsurancePolicy WHERE Name = :name LIMIT 1].Id;
    }

    private static Map<String, Object> repairShopArgs() {
        return new Map<String, Object>{
            'caller_type' => 'Repair shop', 'complaint' => 'Grinding noise when turning',
            'cause' => 'Front wheel bearing failed', 'recommended_repair' => 'Replace front wheel bearing',
            'repair_order_number' => 'RO-5521', 'date_in' => '2026-12-14', 'odometer' => '45,210 miles',
            'driven_or_towed' => 'It was towed in', 'labor_rate' => '$125 per hour', 'estimate_parts' => '$600',
            'estimate_labor_hours' => '3.5', 'estimate_total' => '$1,450', 'shop_name' => 'Test Auto Repair',
            'shop_city' => 'Austin', 'shop_state' => 'TX', 'contact_name' => 'Advisor One',
            'callback_number' => '(555) 555-0100', 'email' => 'shop@example.com', 'unexpected_arg' => 'dropped'
        };
    }

    private static Map<String, Object> vars(Object contractId, String lastName, String zip) {
        Map<String, Object> vars = new Map<String, Object>{ 'verified_contract_id' => contractId, 'last_name' => lastName };
        if (zip != null) {
            vars.put('zip_code', zip);
        }
        return vars;
    }

    // Shape of Retell's custom function request: name, call (with dynamic variables), args
    private static String request(String callId, Map<String, Object> collected, Map<String, Object> args) {
        return JSON.serialize(new Map<String, Object>{
            'name' => 'create_claim',
            'call' => new Map<String, Object>{
                'call_id' => callId,
                'start_timestamp' => CALL_START_MS,
                'retell_llm_dynamic_variables' => new Map<String, Object>{ 'brand_name' => 'Test' },
                'collected_dynamic_variables' => collected
            },
            'args' => args
        });
    }

    private static String signed(String body) {
        return signature(body, Datetime.now().getTime(), KEY);
    }

    private static String signature(String body, Long sentAt, String key) {
        String digest = EncodingUtil.convertToHex(
            Crypto.generateMac('hmacSHA256', Blob.valueOf(body + String.valueOf(sentAt)), Blob.valueOf(key)));
        return 'v=' + sentAt + ',d=' + digest;
    }

    private static Map<String, Object> post(String uri, String body, String signature) {
        RestRequest req = new RestRequest();
        req.requestURI = uri;
        req.httpMethod = 'POST';
        req.requestBody = Blob.valueOf(body);
        if (signature != null) {
            req.addHeader('X-Retell-Signature', signature);
        }
        RestContext.request = req;
        RestContext.response = new RestResponse();
        RetellClaimIntakeService.receive();
        Map<String, Object> result = (Map<String, Object>) JSON.deserializeUntyped(
            RestContext.response.responseBody.toString());
        result.put('httpStatus', RestContext.response.statusCode);
        return result;
    }
}