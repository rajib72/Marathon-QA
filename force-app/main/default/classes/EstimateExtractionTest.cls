/*******************************************************************************************
* @File Name          : EstimateExtractionTest.cls
* @Description        : Tests for EstimateExtractionService, EstimateExtractionJob and
*                       EstimateExtractionController. The Claude API is mocked; no callout
*                       leaves the org.
* Change History:
* DATE         AUTHOR                      Change Description
* ----------   --------------------        ---------------------------------------------
* 2026-11-23   (developer)                 MIB-93 Estimate line-item reading, initial version
* 2026-12-09   (developer)                 MIB-94 Claim Item check no longer depends on picklist order
******************************************************************************************/
@isTest
private class EstimateExtractionTest {

    private static final String CATEGORY = 'Transmission/Transaxle';

    // =========================================================
    // TEST SETUP
    // Claim set-up follows ClaimDocumentControllerTest so Claim validation rules pass.
    // =========================================================
    @testSetup
    static void setData() {
        Account testAccount = TestDataFactory.createAccount(false);
        testAccount.AccountNumber = 'WUS';
        testAccount.FirstName = 'Estimate';
        testAccount.LastName = 'Read Test';
        testAccount.BillingStreet = '100 Test Street';
        testAccount.BillingCity = 'Chicago';
        testAccount.BillingState = 'IL';
        testAccount.BillingPostalCode = '60601';
        testAccount.Phone = '3125550100';
        insert testAccount;

        InsurancePolicy policy = TestDataFactory.createInsurancePolicy(false, testAccount.Id);
        policy.Client__c = testAccount.Id;
        policy.NameInsuredId = testAccount.Id;
        Date todayDate = Date.today();
        policy.SaleDate = Datetime.newInstance(todayDate.addDays(-60), Time.newInstance(12, 0, 0, 0));
        putIfCreateable(policy, 'Sale_Date__c', todayDate.addDays(-60));
        putIfCreateable(policy, 'Effective_Date__c', todayDate.addDays(-30));
        putIfCreateable(policy, 'Expiration_Date__c', todayDate.addDays(365));
        putIfCreateable(policy, 'Vehicle_Mileage_at_Contract_Inception__c', 1000);
        putIfCreateable(policy, 'Effective_Mileage__c', 1000);
        putIfCreateable(policy, 'Expiration_Mileage__c', 100000);
        insert policy;

        Claim testClaim = TestDataFactory.createClaim(false, policy.Id);
        testClaim.Mileage__c = 5000;
        putIfCreateable(testClaim, 'Driven_or_Towed_In__c', firstActivePicklistValue('Driven_or_Towed_In__c'));
        putIfCreateable(testClaim, 'Parts_Warranty__c', firstActivePicklistValue('Parts_Warranty__c'));
        insert testClaim;

        // Coverage on the contract's coverage level: ECU not covered, Transmission covered
        Loss_Category__c category = new Loss_Category__c(Name = CATEGORY, Claim_Loss_Type__c = 'Repair',
                                                         Target_Type__c = 'Residential');
        insert category;
        Loss_Component__c ecu = new Loss_Component__c(Name = 'Engine Control Unit', Loss_Category__c = category.Id, Type__c = 'Part');
        Loss_Component__c trans = new Loss_Component__c(Name = 'Transmission', Loss_Category__c = category.Id, Type__c = 'Part');
        insert new List<Loss_Component__c>{ ecu, trans };
        Id levelId = [SELECT Coverage_Level__c FROM InsurancePolicy WHERE Id = :policy.Id].Coverage_Level__c;
        insert new List<Coverage_Level_Detail__c>{
            new Coverage_Level_Detail__c(Name = 'ECU', Coverage_Level__c = levelId, Loss_Component__c = ecu.Id,
                                         Is_Covered__c = false, Limit_Application__c = 'Aggregate'),
            new Coverage_Level_Detail__c(Name = 'Transmission', Coverage_Level__c = levelId, Loss_Component__c = trans.Id,
                                         Is_Covered__c = true, Max_Component_Coverage_Amt__c = 5000,
                                         Limit_Application__c = 'Per Occurrence')
        };

        // Estimate PDF on the Claim (FirstPublishLocationId links it)
        insert new ContentVersion(Title = 'Shop Estimate', PathOnClient = 'Shop Estimate.pdf',
                                  VersionData = Blob.valueOf('%PDF-1.4 test'), FirstPublishLocationId = testClaim.Id);
        // A file type that can't be read
        insert new ContentVersion(Title = 'Notes', PathOnClient = 'Notes.docx',
                                  VersionData = Blob.valueOf('docx'), FirstPublishLocationId = testClaim.Id);
    }

    // =========================================================
    // HELPERS
    // =========================================================

    private static void putIfCreateable(SObject record, String fieldName, Object value) {
        if (value == null) {
            return;
        }
        Schema.SObjectField field = record.getSObjectType().getDescribe().fields.getMap().get(fieldName);
        if (field == null) {
            return;
        }
        Schema.DescribeFieldResult describe = field.getDescribe();
        if (describe.isCreateable() && !describe.isCalculated() && !describe.isAutoNumber()) {
            record.put(fieldName, value);
        }
    }

    private static String firstActivePicklistValue(String fieldName) {
        Schema.SObjectField field = Schema.SObjectType.Claim.fields.getMap().get(fieldName);
        if (field == null) {
            return null;
        }
        for (Schema.PicklistEntry entry : field.getDescribe().getPicklistValues()) {
            if (entry.isActive()) {
                return entry.getValue();
            }
        }
        return null;
    }

    private static Claim getClaim() {
        return [SELECT Id FROM Claim LIMIT 1];
    }

    private static Id documentId(String extension) {
        return [SELECT ContentDocumentId FROM ContentVersion WHERE FileExtension = :extension LIMIT 1].ContentDocumentId;
    }

    private static void enable() {
        EstimateExtractionService.Settings s = new EstimateExtractionService.Settings();
        s.enabled = true;
        s.model = 'claude-test-model';
        EstimateExtractionService.cachedSettings = s;
    }

    /** Claude's answer: 3 lines on two jobs; index 1 = Transmission, 0 = ECU (sorted by name). */
    private static String claudeResponse() {
        Map<String, Object> input = new Map<String, Object>{
            'document_kind' => 'estimate',
            'shop_name' => 'Test Transmission Shop',
            'estimate_number' => '4023',
            'estimate_date' => '2026-11-20',
            'mileage' => 119463,
            'vin_last8' => 'F5642903',
            'jobs' => new List<Object>{
                new Map<String, Object>{ 'title' => 'Transmission', 'lines' => new List<Object>{
                    new Map<String, Object>{ 'line_type' => 'Part', 'description' => 'Automatic transmission',
                        'part_number' => '24279064', 'quantity' => 1, 'unit_price' => 4401.56, 'line_total' => 4401.56,
                        'component_index' => 1, 'match_confidence' => 'high' },
                    new Map<String, Object>{ 'line_type' => 'Labor', 'description' => 'R&R transmission',
                        'quantity' => 7.2, 'unit_price' => 150, 'line_total' => 1080,
                        'component_index' => 1, 'match_confidence' => 'high' }
                }},
                new Map<String, Object>{ 'title' => 'Shop supplies', 'lines' => new List<Object>{
                    new Map<String, Object>{ 'line_type' => 'Other', 'description' => 'Shop supplies',
                        'quantity' => 1, 'unit_price' => 40, 'line_total' => 40,
                        'component_index' => null, 'match_confidence' => 'none', 'notes' => 'Fee' }
                }}
            },
            'parts_total' => 4401.56,
            'labor_total' => 1080,
            'tax_total' => 10,
            'grand_total' => 5531.56,
            'ignored_content' => new List<Object>{ 'Older oil change invoice' },
            'warnings' => new List<Object>()
        };
        return JSON.serialize(new Map<String, Object>{
            'id' => 'msg_test',
            'type' => 'message',
            'stop_reason' => 'tool_use',
            'content' => new List<Object>{
                new Map<String, Object>{ 'type' => 'tool_use', 'id' => 'tu_1', 'name' => 'record_estimate', 'input' => input }
            },
            'usage' => new Map<String, Object>{ 'input_tokens' => 12000, 'output_tokens' => 900 }
        });
    }

    private class ClaudeMock implements HttpCalloutMock {
        Integer status;
        String body;
        ClaudeMock(Integer status, String body) {
            this.status = status;
            this.body = body;
        }
        public HttpResponse respond(HttpRequest req) {
            Assert.isTrue(req.getEndpoint().startsWith('callout:Anthropic_API'), 'Uses the Named Credential');
            Assert.areEqual('2023-06-01', req.getHeader('anthropic-version'));
            Map<String, Object> sent = (Map<String, Object>) JSON.deserializeUntyped(req.getBody());
            Assert.areEqual('claude-test-model', sent.get('model'));
            HttpResponse res = new HttpResponse();
            res.setStatusCode(status);
            res.setBody(body);
            return res;
        }
    }

    /** Queues and runs reading of the Claim's PDF with the given mock. */
    private static Estimate_Extraction__c runExtraction(HttpCalloutMock mock) {
        enable();
        Claim c = getClaim();
        Test.setMock(HttpCalloutMock.class, mock);
        Test.startTest();
        EstimateExtractionController.StartResult started =
            EstimateExtractionController.startExtraction(c.Id, new List<Id>{ documentId('pdf'), documentId('docx') });
        Test.stopTest();
        Assert.areEqual(1, started.queued, 'Only the PDF is queued; the .docx is skipped');
        Assert.isTrue(started.tooLarge.isEmpty());
        return [SELECT Id, Status__c, Result__c, Error_Message__c, Input_Tokens__c, Model__c, Heap_Used_MB__c
                FROM Estimate_Extraction__c LIMIT 1];
    }

    // =========================================================
    // TESTS
    // =========================================================

    @isTest
    static void readsEstimateAndChecksCoverage() {
        Estimate_Extraction__c ex = runExtraction(new ClaudeMock(200, claudeResponse()));

        Assert.areEqual(EstimateExtractionService.STATUS_READY, ex.Status__c, 'Read failed: ' + ex.Error_Message__c);
        Assert.areEqual((Decimal) 12000, ex.Input_Tokens__c);
        Assert.areEqual('claude-test-model', ex.Model__c);
        Assert.isNotNull(ex.Heap_Used_MB__c, 'Memory use is recorded');

        EstimateExtractionService.Result r = (EstimateExtractionService.Result)
            JSON.deserialize(ex.Result__c, EstimateExtractionService.Result.class);
        Assert.areEqual(3, r.lines.size());
        Assert.areEqual(EstimateExtractionService.COVERED, r.lines[0].coverageStatus);
        Assert.areEqual((Decimal) 5000, r.lines[0].maxCoverageAmount);
        Assert.areEqual(EstimateExtractionService.NO_MATCH, r.lines[2].coverageStatus);
        Assert.areEqual(1, r.lines[0].jobNumber, 'No Claim Items yet, so jobs start at 1');
        Assert.areEqual(2, r.lines[2].jobNumber);
        Assert.areEqual(5521.56, r.linesTotal);
        Assert.isTrue(r.totalsMatch, 'Lines + tax = total');
        Assert.areEqual(1, r.ignoredContent.size());
        Assert.isNotNull(r.coverageLevelId);
    }

    @isTest
    static void getExtractionsAndCreateClaimItems() {
        Estimate_Extraction__c ex = runExtraction(new ClaudeMock(200, claudeResponse()));
        Claim c = getClaim();

        List<EstimateExtractionController.ExtractionRow> rows = EstimateExtractionController.getExtractions(c.Id);
        Assert.areEqual(1, rows.size());
        Assert.isNotNull(rows[0].result);

        // Adjuster unticks the shop supplies line and changes the labor hours
        List<EstimateExtractionService.Line> lines = rows[0].result.lines;
        lines[2].include = false;
        lines[1].quantity = 7;
        lines[1].lineTotal = 1050;

        Integer created = EstimateExtractionController.createClaimItems(ex.Id, JSON.serialize(lines));
        Assert.areEqual(2, created);

        List<ClaimItem> items = [
            SELECT Detail_Type__c, Job_Number__c, Coverage_Level_Detail__c, Loss_Description__c, Part_Number__c, Status__c
            FROM ClaimItem WHERE ClaimId = :c.Id
        ];
        Assert.areEqual(2, items.size());
        // Found by type, not by ORDER BY: a picklist sorts in its value order, which differs by org
        Map<String, ClaimItem> byType = new Map<String, ClaimItem>();
        for (ClaimItem item : items) {
            byType.put(item.Detail_Type__c, item);
        }
        ClaimItem labor = byType.get('Labor');
        ClaimItem part = byType.get('Part');
        Assert.isNotNull(labor, 'Labor line created');
        Assert.isNotNull(part, 'Part line created');
        Assert.areEqual('1', labor.Job_Number__c);
        Assert.isNotNull(labor.Coverage_Level_Detail__c);
        Assert.isNotNull(labor.Loss_Description__c);
        Assert.areEqual('24279064', part.Part_Number__c);
        Assert.areEqual('Requested', part.Status__c);

        Estimate_Extraction__c after = [SELECT Status__c, Claim_Items_Created__c FROM Estimate_Extraction__c WHERE Id = :ex.Id];
        Assert.areEqual(EstimateExtractionService.STATUS_CREATED, after.Status__c);
        Assert.areEqual((Decimal) 2, after.Claim_Items_Created__c);

        // Can't create twice
        try {
            EstimateExtractionController.createClaimItems(ex.Id, JSON.serialize(lines));
            Assert.fail('Expected an error on the second create');
        } catch (AuraHandledException e) {
            Assert.areEqual(EstimateExtractionController.ERR_NOT_READY, e.getMessage());
        }
    }

    @isTest
    static void createRejectsBadInput() {
        Estimate_Extraction__c ex = runExtraction(new ClaudeMock(200, claudeResponse()));
        Claim c = getClaim();
        List<EstimateExtractionService.Line> lines = EstimateExtractionController.getExtractions(c.Id)[0].result.lines;

        for (EstimateExtractionService.Line l : lines) { l.include = false; }
        try {
            EstimateExtractionController.createClaimItems(ex.Id, JSON.serialize(lines));
            Assert.fail('Expected an error with nothing selected');
        } catch (AuraHandledException e) {
            Assert.areEqual(EstimateExtractionController.ERR_NO_LINES, e.getMessage());
        }

        lines[0].include = true;
        lines[0].jobNumber = 11;
        try {
            EstimateExtractionController.createClaimItems(ex.Id, JSON.serialize(lines));
            Assert.fail('Expected an error for job 11');
        } catch (AuraHandledException e) {
            Assert.areEqual(EstimateExtractionController.ERR_BAD_JOB, e.getMessage());
        }

        lines[0].jobNumber = 1;
        lines[0].detailType = 'Made Up';
        try {
            EstimateExtractionController.createClaimItems(ex.Id, JSON.serialize(lines));
            Assert.fail('Expected an error for an unknown type');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().startsWith(EstimateExtractionController.ERR_BAD_TYPE));
        }
    }

    @isTest
    static void apiErrorMarksFailed() {
        Estimate_Extraction__c ex = runExtraction(new ClaudeMock(401,
            '{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}'));
        Assert.areEqual(EstimateExtractionService.STATUS_FAILED, ex.Status__c);
        Assert.isTrue(ex.Error_Message__c.contains('401'));
        Assert.isTrue(ex.Error_Message__c.contains('API key'));
    }

    @isTest
    static void missingToolAnswerMarksFailed() {
        Estimate_Extraction__c ex = runExtraction(new ClaudeMock(200,
            '{"content":[{"type":"text","text":"hi"}],"stop_reason":"max_tokens"}'));
        Assert.areEqual(EstimateExtractionService.STATUS_FAILED, ex.Status__c);
        Assert.isTrue(ex.Error_Message__c.contains('max_tokens'));
    }

    @isTest
    static void coverageOptionAndDismiss() {
        Estimate_Extraction__c ex = runExtraction(new ClaudeMock(200, claudeResponse()));
        Claim c = getClaim();
        // A Coverage Level Detail flow renames details on save, so find it by its component
        Coverage_Level_Detail__c ecu = [
            SELECT Id FROM Coverage_Level_Detail__c WHERE Loss_Component__r.Name = 'Engine Control Unit' LIMIT 1
        ];

        EstimateExtractionService.Line coverage = EstimateExtractionController.getCoverageOption(c.Id, ecu.Id);
        Assert.areEqual(EstimateExtractionService.NOT_COVERED, coverage.coverageStatus);
        Assert.isTrue(coverage.componentLabel.contains('Engine Control Unit'));
        Assert.areEqual(EstimateExtractionService.NO_MATCH,
            EstimateExtractionController.getCoverageOption(c.Id, null).coverageStatus);

        EstimateExtractionController.dismissExtraction(ex.Id);
        Assert.areEqual(0, EstimateExtractionController.getExtractions(c.Id).size(), 'Dismissed ones are hidden');
    }

    @isTest
    static void disabledAndEmptyCalls() {
        Claim c = getClaim();
        EstimateExtractionService.Settings off = new EstimateExtractionService.Settings();
        off.enabled = false;
        EstimateExtractionService.cachedSettings = off;
        Assert.isFalse(EstimateExtractionController.isEnabled());
        Assert.areEqual('Estimate', EstimateExtractionController.getTriggerTag());
        try {
            EstimateExtractionController.startExtraction(c.Id, new List<Id>{ documentId('pdf') });
            Assert.fail('Expected an error when turned off');
        } catch (AuraHandledException e) {
            Assert.areEqual(EstimateExtractionController.ERR_DISABLED, e.getMessage());
        }

        enable();
        Assert.areEqual(0, EstimateExtractionController.startExtraction(c.Id, new List<Id>()).queued);
        Assert.areEqual(0, EstimateExtractionController.startExtraction(c.Id, new List<Id>{ documentId('docx') }).queued);
    }

    @isTest
    static void userWithoutClaimAccessIsBlocked() {
        Claim c = getClaim();
        Profile standardProfile = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        String unique = UserInfo.getOrganizationId() + String.valueOf(Datetime.now().getTime());
        User u = new User(ProfileId = standardProfile.Id, LastName = 'NoClaimAccess',
            Email = 'noclaim' + unique + '@example.com', Username = 'noclaim' + unique + '@example.com.estx',
            Alias = 'noclm', EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US',
            LocaleSidKey = 'en_US', TimeZoneSidKey = 'America/Chicago');
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert u;
        }
        Id pdfId = documentId('pdf'); // before runAs: the no-access user can't see the file
        enable();
        System.runAs(u) {
            try {
                EstimateExtractionController.getExtractions(c.Id);
                Assert.fail('Expected a Claim access error');
            } catch (AuraHandledException e) {
                Assert.areEqual(EstimateExtractionController.ERR_NO_CLAIM_ACCESS, e.getMessage());
            }
            try {
                EstimateExtractionController.startExtraction(c.Id, new List<Id>{ pdfId });
                Assert.fail('Expected a Claim access error');
            } catch (AuraHandledException e) {
                Assert.areEqual(EstimateExtractionController.ERR_NO_CLAIM_ACCESS, e.getMessage());
            }
        }
    }

    @isTest
    static void resultBuildingEdgeCases() {
        // More than 10 jobs, totals that don't add up, numbers as text
        List<Object> jobs = new List<Object>();
        for (Integer i = 0; i < 11; i++) {
            jobs.add(new Map<String, Object>{ 'title' => 'Job ' + i, 'lines' => new List<Object>{
                new Map<String, Object>{ 'line_type' => 'Weird', 'description' => 'Line ' + i,
                    'quantity' => '2', 'unit_price' => '$10.50', 'line_total' => null,
                    'component_index' => null, 'match_confidence' => 'none' } } });
        }
        Map<String, Object> input = new Map<String, Object>{
            'document_kind' => 'final_invoice', 'jobs' => jobs, 'grand_total' => 999, 'warnings' => new List<Object>{ 'Paid invoice' }
        };
        EstimateExtractionService.Result r = EstimateExtractionService.toResult(
            input, new List<EstimateExtractionService.CoverageOption>(), 1);
        Assert.areEqual(11, r.lines.size());
        Assert.areEqual(10, r.lines[10].jobNumber, 'Capped at job 10');
        Assert.areEqual('Other', r.lines[0].detailType, 'Unknown types become Other');
        Assert.areEqual(21.00, r.lines[0].lineTotal, 'Total worked out from qty x price');
        Assert.isFalse(r.totalsMatch);
        Assert.areEqual(3, r.warnings.size(), 'Claude warning + too many jobs + totals mismatch');

        Assert.isNull(EstimateExtractionService.toDecimal(null));
        Assert.areEqual((Decimal) 5, EstimateExtractionService.toDecimal(5L));
        Assert.areEqual(1.5, EstimateExtractionService.toDecimal(1.5d));

        // Request body carries the file, the component list and the forced tool
        enable();
        EstimateExtractionService.CoverageOption o = new EstimateExtractionService.CoverageOption();
        o.index = 0; o.category = CATEGORY; o.component = 'Transmission';
        String body = EstimateExtractionService.buildRequestBody(EstimateExtractionService.getSettings(),
            'aW1n', 'image/png', new List<EstimateExtractionService.CoverageOption>{ o });
        Assert.isTrue(body.contains('"type":"image"'));
        Assert.isTrue(body.contains('"data":"aW1n"'), 'File placed into the request');
        Assert.isFalse(body.contains(EstimateExtractionService.FILE_PLACEHOLDER));
        Map<String, Object> parsedBody = (Map<String, Object>) JSON.deserializeUntyped(body);
        Assert.isNotNull(parsedBody.get('messages'), 'Request is valid JSON');
        Assert.isTrue(body.contains('0|' + CATEGORY + '|Transmission'));
        Assert.isTrue(body.contains('"name":"record_estimate"'));

        Assert.areEqual(1, EstimateExtractionService.nextJobNumber(getClaim().Id));
    }

    @isTest
    static void oversizedFileGetsWarningNotRead() {
        Claim c = getClaim();
        EstimateExtractionService.Settings s = new EstimateExtractionService.Settings();
        s.enabled = true;
        s.maxFileSizeMb = 0.000001;
        EstimateExtractionService.cachedSettings = s;

        EstimateExtractionController.StartResult started =
            EstimateExtractionController.startExtraction(c.Id, new List<Id>{ documentId('pdf') });
        Assert.areEqual(0, started.queued);
        Assert.areEqual(1, started.tooLarge.size());
        Estimate_Extraction__c ex = [SELECT Status__c, Error_Message__c FROM Estimate_Extraction__c LIMIT 1];
        Assert.areEqual(EstimateExtractionService.STATUS_FAILED, ex.Status__c);
        Assert.isTrue(ex.Error_Message__c.contains('limit'));
    }

    @isTest
    static void finalizerMarksStoppedRunFailed() {
        Claim c = getClaim();
        Estimate_Extraction__c ex = new Estimate_Extraction__c(Claim__c = c.Id,
            Status__c = EstimateExtractionService.STATUS_QUEUED, File_Name__c = 'Big.pdf');
        insert ex;
        new EstimateExtractionFinalizer(ex.Id, null).markStopped('Apex heap size too large');
        Estimate_Extraction__c after = [SELECT Status__c, Error_Message__c FROM Estimate_Extraction__c WHERE Id = :ex.Id];
        Assert.areEqual(EstimateExtractionService.STATUS_FAILED, after.Status__c);
        Assert.isTrue(after.Error_Message__c.startsWith(EstimateExtractionFinalizer.STOPPED_MESSAGE));
    }

    @isTest
    static void oversizedFileIsRejected() {
        EstimateExtractionService.Settings s = new EstimateExtractionService.Settings();
        s.maxFileSizeMb = 0.000001;
        try {
            EstimateExtractionService.loadFile(documentId('pdf'), s);
            Assert.fail('Expected a size error');
        } catch (EstimateExtractionService.ExtractionException e) {
            Assert.isTrue(e.getMessage().contains('MB'));
        }
    }
}