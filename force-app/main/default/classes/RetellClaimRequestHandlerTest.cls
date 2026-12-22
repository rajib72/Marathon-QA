/**
 * MIB-179: tests for RetellClaimRequestHandler (builds the claim for create_claim) and the
 * fallback note. The checks are in RetellClaimIntakeServiceTest.
 */
@isTest
private class RetellClaimRequestHandlerTest {

    private static final Long CALL_START_MS = 1797359400000L; // 2026-12-15 1:30 PM Eastern

    @TestSetup
    static void setup() {
        Account acc = TestDataFactory.createAccount(false);
        acc.Phone = '5555550100';
        insert acc;
        InsurancePolicy policy = TestDataFactory.createInsurancePolicy(false, acc.Id);
        policy.RecordTypeId = Schema.SObjectType.InsurancePolicy.getRecordTypeInfosByName().get('Auto Warranty').getRecordTypeId();
        policy.Status = 'Active';
        policy.Sale_Date__c = Date.today();
        insert policy;
    }

    @isTest
    static void failedClaimLeavesTheIntakeAsANote() {
        InsurancePolicy contract = [SELECT Id, Name, NameInsured.LastName FROM InsurancePolicy LIMIT 1];
        RetellClaimRequestHandler.forceFailure = true;
        String body = JSON.serialize(new Map<String, Object>{
            'name' => 'create_claim',
            'call' => new Map<String, Object>{
                'call_id' => 'call_f1',
                'start_timestamp' => CALL_START_MS,
                'collected_dynamic_variables' => new Map<String, Object>{
                    'verified_contract_id' => contract.Id, 'last_name' => contract.NameInsured.LastName }
            },
            'args' => new Map<String, Object>{
                'caller_type' => 'repair_shop', 'complaint' => 'Engine <knock> & smoke', 'callback_number' => '5555550100' }
        });

        Test.startTest();
        Map<String, Object> result = RetellClaimIntakeService.handle(body);
        Test.stopTest();

        System.assertEquals('error', result.get('status'), 'Bot is told it failed');
        System.assertEquals(0, [SELECT COUNT() FROM Claim], 'Claim rolled back');
        List<ContentDocumentLink> links = [
            SELECT ContentDocumentId, ShareType FROM ContentDocumentLink
            WHERE LinkedEntityId = :contract.Id AND ContentDocument.FileType = 'SNOTE'
        ];
        System.assertEquals(1, links.size(), 'One intake note on the contract');
        System.assertEquals('I', links[0].ShareType, 'Access follows the contract');
        ContentNote note = [SELECT Title, Content FROM ContentNote WHERE Id = :links[0].ContentDocumentId];
        System.assertEquals('AI Claim Intake - Not Created - 2026-12-15 1:30 PM ET', note.Title, 'Title');
        String content = note.Content.toString();
        System.assert(content.contains('Complaint: Engine &lt;knock&gt; &amp; smoke'), 'Intake saved, escaped: ' + content);
        System.assert(content.contains('Retell call ID: call_f1'), 'Call ID saved');
        System.assert(content.contains('Forced failure (test)'), 'Reason for an admin');
        System.assertEquals(0, [SELECT COUNT() FROM ContentVersion WHERE Retell_Call_Id__c = 'call_f1'],
            'Not marked as a call note, so the MIB-177 post-call note is still saved');
    }

    @isTest
    static void createClaimReturnsTheClaimNumber() {
        InsurancePolicy contract = [SELECT Id, NameInsuredId, RecordType.Name FROM InsurancePolicy LIMIT 1];

        Test.startTest();
        String claimNumber = RetellClaimRequestHandler.createClaim(contract, 'call_c1', Datetime.newInstance(CALL_START_MS),
            new Map<String, String>{ 'caller_type' => 'repair_shop', 'complaint' => 'Noise' });
        Test.stopTest();

        Claim claim = [SELECT Name, Claim_Autonumber__c, SourceSystem, SourceSystemIdentifier, Complaints__c, AccountId FROM Claim];
        System.assertEquals('CL-2612.' + claim.Claim_Autonumber__c, claimNumber, 'Number returned');
        System.assertEquals(claimNumber, claim.Name, 'Saved on the claim');
        System.assertEquals('Retell AI', claim.SourceSystem, 'Source');
        System.assertEquals('call_c1', claim.SourceSystemIdentifier, 'Call ID');
        System.assertEquals('Noise', claim.Complaints__c, 'Complaint');
        System.assertEquals(contract.NameInsuredId, claim.AccountId, 'Holder');
    }

    @isTest
    static void valuesThatDoNotFitGoToSummary() {
        Claim claim = new Claim();
        Map<String, String> intake = new Map<String, String>{
            'caller_type' => 'repair_shop', 'complaint' => 'x'.repeat(2100), 'odometer' => 'about forty thousand',
            'labor_rate' => 'depends', 'driven_or_towed' => 'not sure', 'callback_number' => '555-0100',
            'email' => 'not an email', 'date_in' => 'last Tuesday'
        };

        RetellClaimRequestHandler.applyIntake(claim, intake, true, Datetime.newInstance(CALL_START_MS), 'call_s1');

        System.assertEquals(2000, claim.Complaints__c.length(), 'Complaint cut to the field length');
        System.assertEquals(null, claim.Mileage__c, 'Odometer not a number');
        System.assertEquals(null, claim.Labor_Rate__c, 'Rate not a number');
        System.assertEquals(null, claim.Driven_or_Towed_In__c, 'Unknown');
        System.assertEquals(null, claim.Service_Phone_Number__c, 'Too short');
        System.assertEquals(null, claim.Repair_Email__c, 'Not an email');
        System.assertEquals(null, claim.ReportDate, 'Auto with missing fields: no Repair Date');
        for (String expected : new List<String>{ 'Complaint: xxx', 'Odometer: about forty thousand', 'Shop labor rate: depends',
                'Driven or towed: not sure', 'Callback number: 555-0100', 'Email: not an email',
                'Date vehicle came in: last Tuesday', 'Call ID: call_s1' }) {
            System.assert(claim.Summary.contains(expected), 'Summary has ' + expected);
        }
    }

    @isTest
    static void autoClaimWithEveryRequiredFieldGetsRepairDate() {
        Claim claim = new Claim(Parts_Warranty__c = 'Pending');
        Map<String, String> intake = new Map<String, String>{
            'caller_type' => 'repair_shop', 'odometer' => '45000', 'labor_rate' => '120', 'repair_order_number' => 'RO-1',
            'driven_or_towed' => 'Driven', 'date_in' => '2026-12-14'
        };

        RetellClaimRequestHandler.applyIntake(claim, intake, true, Datetime.newInstance(CALL_START_MS), 'call_s2');

        System.assertEquals(Datetime.newInstanceGmt(2026, 12, 14, 17, 0, 0), claim.ReportDate, 'Date in, noon Eastern');
        System.assert(!claim.Summary.contains('Date vehicle came in'), 'Not repeated in Summary');
    }

    @isTest
    static void homeClaimWithoutADateUsesTheCallDate() {
        Claim claim = new Claim();
        RetellClaimRequestHandler.applyIntake(claim, new Map<String, String>{ 'caller_type' => 'homeowner' },
            false, Datetime.newInstance(CALL_START_MS), 'call_s3');
        System.assertEquals(Datetime.newInstanceGmt(2026, 12, 15, 17, 0, 0), claim.ReportDate, 'Call date');
    }

    @isTest
    static void valueHelpers() {
        System.assert(RetellClaimRequestHandler.toNumber('$1,450.50') == 1450.50, 'Money');
        System.assert(RetellClaimRequestHandler.toNumber('45,210 miles') == 45210, 'Miles');
        System.assert(RetellClaimRequestHandler.toNumber('125 per hour') == 125, 'Rate');
        System.assertEquals(null, RetellClaimRequestHandler.toNumber('1.2.3'), 'Not a number');
        System.assertEquals(null, RetellClaimRequestHandler.toNumber(null), 'Blank');
        System.assertEquals(Date.newInstance(2026, 12, 14), RetellClaimRequestHandler.toDate('2026-12-14'), 'ISO');
        System.assertEquals(Date.newInstance(2026, 12, 14), RetellClaimRequestHandler.toDate('12/14/2026'), 'US');
        System.assertEquals(null, RetellClaimRequestHandler.toDate('2026-13-45'), 'Invalid');
        System.assertEquals(null, RetellClaimRequestHandler.toDate('yesterday'), 'Words');
        System.assertEquals('Towed', RetellClaimRequestHandler.toDrivenOrTowed('TOWED'), 'Towed');
        System.assertEquals('Driven', RetellClaimRequestHandler.toDrivenOrTowed('they drove it in'), 'Driven');
        System.assertEquals('(555) 555-0100', RetellClaimRequestHandler.toPhone('1 (555) 555-0100'), 'Phone');
        System.assertEquals(null, RetellClaimRequestHandler.toPhone('12345'), 'Too short');
        System.assert(RetellClaimRequestHandler.failedNoteTitle(null).startsWith('AI Claim Intake - Not Created - '), 'Now');
    }

    // ---------------------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------------------

    private static Id contractId() {
        return [SELECT Id FROM InsurancePolicy LIMIT 1].Id;
    }

}