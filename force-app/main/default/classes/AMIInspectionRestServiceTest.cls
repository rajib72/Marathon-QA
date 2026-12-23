@IsTest
private class AMIInspectionRestServiceTest {

    private static final String CLAIM_SINGLE = 'CL-AMI-SINGLE';
    private static final String CLAIM_NO_ITEM = 'CL-AMI-NO-ITEM';
    private static final String CLAIM_MULTI = 'CL-AMI-MULTI';
    private static final String CLAIM_NO_PAYEE = 'CL-AMI-NO-PAYEE';
    private static final String CLAIM_PAID = 'CL-AMI-PAID';
    private static final String INSPECTION_COMPANY = 'AMI';
    private static final String EXISTING_PAID_INVOICE = 'INV-EXISTING-PAID';
    private static final Decimal EXISTING_PAID_RATE = 150.00;

    // ============================================================
    // TEST SETUP (SELF-CONTAINED, NO SeeAllData)
    // ============================================================

    @TestSetup
    static void setupTestData() {

        // 1. Customer Person Account (WUS satisfies Sold_Contract_Validation
        //    and avoids Sold_Contract_SecureOne_Validation)
        Id personAccRtId = Schema.SObjectType.Account
            .getRecordTypeInfosByName()
            .get('Person Account')
            .getRecordTypeId();

        Account customer = new Account(
            FirstName = 'AMI',
            LastName = 'Customer',
            AccountNumber = 'WUS',
            Type = 'Site',
            RecordTypeId = personAccRtId,
            BillingStreet = '100 Main St',
            BillingCity = 'Austin',
            BillingPostalCode = '78701',
            Phone = '3125550101'
        );
        setStateAndCountry(customer);
        insert customer;

        // 2. Repair Shop Account (Dealer RT with State for lookup filter)
        Id dealerRtId = Schema.SObjectType.Account
            .getRecordTypeInfosByDeveloperName()
            .get('Dealer')
            .getRecordTypeId();

        Account repairShop = new Account(
            Name = 'AMI Test Repair Shop',
            Type = 'Site',
            RecordTypeId = dealerRtId,
            BillingStreet = '200 Service Rd',
            BillingCity = 'Austin',
            BillingPostalCode = '78702'
        );
        setStateAndCountry(repairShop);
        insert repairShop;

        // 3. Inspection Company Account
        Id inspectionCoRtId = Schema.SObjectType.Account
            .getRecordTypeInfosByDeveloperName()
            .get('Inspection_Company')
            .getRecordTypeId();

        Account inspectionCompanyAcc = new Account(
            Name = INSPECTION_COMPANY,
            AccountNumber = 'WLK',
            Phone = '9999999999',
            Address_2__c = 'Austin, TX',
            Repair_Contact__c = 'AMI Contact',
            Type = 'Analyst',
            RecordTypeId = inspectionCoRtId
        );
        setStateAndCountry(inspectionCompanyAcc);
        insert inspectionCompanyAcc;

        // 4. Coverage Hierarchy + Inspection Coverage Level Detail
        Coverage_Level__c coverageLevel = new Coverage_Level__c(
            Name = 'AMI Test Coverage Level'
        );
        insert coverageLevel;

        Loss_Category__c lossCategory = new Loss_Category__c(
            Name = 'Inspection',
            Claim_Loss_Type__c = 'Benefit',
            Target_Type__c = 'Residential'
        );
        insert lossCategory;

        Loss_Component__c lossComponent = new Loss_Component__c(
            Name = 'Inspection Fee',
            Loss_Category__c = lossCategory.Id,
            Type__c = 'Other'
        );
        insert lossComponent;

        Coverage_Level_Detail__c inspectionDetail = new Coverage_Level_Detail__c(
            Name = 'Inspection -- Inspection Fee',
            Limit_Application__c = 'Aggregate',
            Loss_Component__c = lossComponent.Id,
            Coverage_Level__c = coverageLevel.Id
        );
        insert inspectionDetail;

        // 5. VIN Detail & Eligible InsurancePolicy
        VIN_Detail__c vinDetail = new VIN_Detail__c(
            MDL_YR__c = '2023',
            MAK_NM__c = 'CHEVROLET',
            MDL_DESC__c = 'EXPRESS G1500',
            BDY_STYLE_CD__c = 'PV',
            BODY_STYLE_DESC__c = 'VAN PASSENGER',
            DRV_TYP_CD__c = 'RWD',
            MFG_DESC__c = 'General Motors',
            ENG_FUEL_DESC__c = 'Gas',
            NCI_MAK_ABBR_CD__c = 'CHEV',
            Ethnicity__c = 'American',
            VIN_SIGNI_PATTRN_MASK__c = 'TestVin1*34******'
        );
        insert vinDetail;

        InsurancePolicy policy = new InsurancePolicy(
            Name = 'AMI-TEST-POLICY-001',
            PolicyName = 'AMITestPolicy',
            NameInsuredId = customer.Id,
            Client__c = customer.Id,
            Option_1__c = 'Salvaged',
            Contract_Term_Months__c = 120,
            Coverage_Name__c = 'PowerTrain',
            Vehicle_Mileage_at_Contract_Inception__c = 100000,
            Contract_Term_Mileage__c = 50000,
            Is_Commercial__c = true,
            Vehicle_Make__c = 'ACUR',
            Net_Dealer_Cost__c = 700,
            Product__c = 'SecureOne',
            VIN__c = 'TestVin1A34123456',
            Insurance_Code__c = 'KNB',
            Coverage_Level__c = coverageLevel.Id,
            SaleDate = Date.today(),
            Vehicle_Year__c = '2023',
            Dealer_Program_Id__c = '1',
            Up_To_or_Add__c = 'AddOn',
            Class__c = 'SUV',
            PremiumAmount = 690,
            Down_Payment_Amount__c = 90,
            Deductible__c = 89,
            Fulfillment_Date__c = Date.today(),
            Ins_Carrier__c = 'Technology Insurance Company',
            Rate_Code__c = '1'
        );
        putIfCreateable(policy, 'Sale_Date__c', Date.today());
        insert policy;

        policy = ensureEligiblePolicyWindow(policy.Id);

        Date eligibleDate = getEligibleDate(policy);
        Decimal eligibleMileage = getEligibleMileage(policy);

        // 6. Claims for each test scenario
        Claim singleClaim = buildClaim(CLAIM_SINGLE, policy.Id, repairShop.Id, eligibleDate, eligibleMileage, 'RO-AMI-001');
        Claim noItemClaim = buildClaim(CLAIM_NO_ITEM, policy.Id, repairShop.Id, eligibleDate, eligibleMileage, 'RO-AMI-002');
        Claim multiClaim = buildClaim(CLAIM_MULTI, policy.Id, repairShop.Id, eligibleDate, eligibleMileage, 'RO-AMI-003');
        // Leave Repair_Shop_Account__c null so ClaimItemTriggerHandler does not auto-default Payee_Name__c
        Claim noPayeeClaim = buildClaim(CLAIM_NO_PAYEE, policy.Id, null, eligibleDate, eligibleMileage, 'RO-AMI-004');
        Claim paidClaim = buildClaim(CLAIM_PAID, policy.Id, repairShop.Id, eligibleDate, eligibleMileage, 'RO-AMI-005');

        insert new List<Claim>{ singleClaim, noItemClaim, multiClaim, noPayeeClaim, paidClaim };

        // 7. ClaimItems
        List<ClaimItem> itemsToInsert = new List<ClaimItem>{
            new ClaimItem(
                ClaimId = singleClaim.Id,
                Name = 'Inspection - Vehicle',
                Status__c = 'Requested',
                Coverage_Level_Detail__c = inspectionDetail.Id,
                Payee_Name__c = inspectionCompanyAcc.Id,
                Job_Number__c = '1',
                Quantity__c = 1,
                Rate__c = 100.00,
                Net_Claim_Stamped__c = 100.00
            ),
            new ClaimItem(
                ClaimId = multiClaim.Id,
                Name = 'Inspection - Vehicle',
                Status__c = 'Requested',
                Coverage_Level_Detail__c = inspectionDetail.Id,
                Payee_Name__c = inspectionCompanyAcc.Id,
                Job_Number__c = '1',
                Quantity__c = 1
            ),
            new ClaimItem(
                ClaimId = multiClaim.Id,
                Name = 'Inspection - Vehicle',
                Status__c = 'Requested',
                Coverage_Level_Detail__c = inspectionDetail.Id,
                Payee_Name__c = inspectionCompanyAcc.Id,
                Job_Number__c = '2',
                Quantity__c = 1
            ),
            new ClaimItem(
                ClaimId = noPayeeClaim.Id,
                Name = 'Inspection - Vehicle',
                Status__c = 'Requested',
                Coverage_Level_Detail__c = inspectionDetail.Id,
                Payee_Name__c = null,
                Job_Number__c = '1',
                Quantity__c = 1
            ),
            new ClaimItem(
                ClaimId = paidClaim.Id,
                Name = 'Inspection - Vehicle',
                Status__c = 'Paid',
                Coverage_Level_Detail__c = inspectionDetail.Id,
                Payee_Name__c = inspectionCompanyAcc.Id,
                Job_Number__c = '1',
                Quantity__c = 1,
                Rate__c = EXISTING_PAID_RATE,
                Net_Claim_Stamped__c = EXISTING_PAID_RATE,
                Invoice_Number__c = EXISTING_PAID_INVOICE
            )
        };
        insert itemsToInsert;
    }

    // ============================================================
    // SETUP HELPERS
    // ============================================================

    private static void setStateAndCountry(Account acc) {
        Map<String, Schema.SObjectField> fields = Schema.SObjectType.Account.fields.getMap();
        if (
            fields.containsKey('BillingCountryCode') &&
            fields.get('BillingCountryCode').getDescribe().isCreateable() &&
            fields.containsKey('BillingStateCode') &&
            fields.get('BillingStateCode').getDescribe().isCreateable()
        ) {
            acc.put('BillingCountryCode', 'US');
            acc.put('BillingStateCode', 'TX');
        } else {
            acc.BillingCountry = 'United States';
            acc.BillingState = 'TX';
        }
    }

    private static void putIfCreateable(SObject record, String fieldApiName, Object value) {
        Map<String, Schema.SObjectField> fieldMap = record.getSObjectType().getDescribe().fields.getMap();
        if (!fieldMap.containsKey(fieldApiName)) {
            return;
        }
        Schema.DescribeFieldResult d = fieldMap.get(fieldApiName).getDescribe();
        if (d.isCreateable() && !d.isCalculated() && !d.isAutoNumber()) {
            record.put(fieldApiName, value);
        }
    }

    private static String getFirstActivePicklistValue(Schema.SObjectType sObjType, String fieldApiName) {
        Map<String, Schema.SObjectField> fieldMap = sObjType.getDescribe().fields.getMap();
        if (!fieldMap.containsKey(fieldApiName)) {
            return null;
        }
        for (Schema.PicklistEntry entry : fieldMap.get(fieldApiName).getDescribe().getPicklistValues()) {
            if (entry.isActive()) {
                return entry.getValue();
            }
        }
        return null;
    }

    private static InsurancePolicy ensureEligiblePolicyWindow(Id policyId) {
        InsurancePolicy policy = [
            SELECT
                Id,
                Sale_Date__c,
                Effective_Date__c,
                Expiration_Date__c,
                Vehicle_Mileage_at_Contract_Inception__c,
                Effective_Mileage__c,
                Expiration_Mileage__c,
                Contract_Term_Months__c,
                Contract_Term_Mileage__c,
                RecordTypeId,
                RecordType.Name
            FROM InsurancePolicy
            WHERE Id = :policyId
            LIMIT 1
        ];

        Decimal lowerMileage = 0;
        if (policy.Vehicle_Mileage_at_Contract_Inception__c != null && policy.Vehicle_Mileage_at_Contract_Inception__c > lowerMileage) {
            lowerMileage = policy.Vehicle_Mileage_at_Contract_Inception__c;
        }
        if (policy.Effective_Mileage__c != null && policy.Effective_Mileage__c > lowerMileage) {
            lowerMileage = policy.Effective_Mileage__c;
        }

        Boolean needsMileageRepair =
            policy.RecordType != null &&
            policy.RecordType.Name == 'Auto Warranty' &&
            policy.Expiration_Mileage__c != null &&
            lowerMileage >= policy.Expiration_Mileage__c;

        Boolean needsDateRepair =
            policy.Expiration_Date__c != null &&
            (
                (policy.Effective_Date__c != null && policy.Expiration_Date__c <= policy.Effective_Date__c) ||
                (policy.Sale_Date__c != null && policy.Expiration_Date__c <= policy.Sale_Date__c)
            );

        if (needsMileageRepair || needsDateRepair) {
            InsurancePolicy repair = new InsurancePolicy(Id = policy.Id);
            if (needsDateRepair) {
                repair.Contract_Term_Months__c = 120;
            }
            if (needsMileageRepair) {
                repair.Contract_Term_Mileage__c = lowerMileage + 500000;
            }
            Database.update(repair, false);

            policy = [
                SELECT
                    Id,
                    Sale_Date__c,
                    Effective_Date__c,
                    Expiration_Date__c,
                    Vehicle_Mileage_at_Contract_Inception__c,
                    Effective_Mileage__c,
                    Expiration_Mileage__c,
                    RecordTypeId,
                    RecordType.Name
                FROM InsurancePolicy
                WHERE Id = :policyId
                LIMIT 1
            ];
        }

        return policy;
    }

    private static Date getEligibleDate(InsurancePolicy policy) {
        Date eligibleDate = Date.today();
        if (policy.Sale_Date__c != null && eligibleDate < policy.Sale_Date__c) {
            eligibleDate = policy.Sale_Date__c;
        }
        if (policy.Effective_Date__c != null && eligibleDate < policy.Effective_Date__c) {
            eligibleDate = policy.Effective_Date__c;
        }
        if (policy.Expiration_Date__c != null && eligibleDate >= policy.Expiration_Date__c) {
            eligibleDate = policy.Expiration_Date__c.addDays(-1);
        }
        return eligibleDate;
    }

    private static Decimal getEligibleMileage(InsurancePolicy policy) {
        Decimal eligibleMileage = 0;
        if (policy.Vehicle_Mileage_at_Contract_Inception__c != null && policy.Vehicle_Mileage_at_Contract_Inception__c > eligibleMileage) {
            eligibleMileage = policy.Vehicle_Mileage_at_Contract_Inception__c;
        }
        if (policy.Effective_Mileage__c != null && policy.Effective_Mileage__c > eligibleMileage) {
            eligibleMileage = policy.Effective_Mileage__c;
        }
        if (
            policy.RecordType != null &&
            policy.RecordType.Name == 'Auto Warranty' &&
            policy.Expiration_Mileage__c != null &&
            eligibleMileage >= policy.Expiration_Mileage__c
        ) {
            Decimal lastValid = policy.Expiration_Mileage__c - 1;
            eligibleMileage = lastValid > 0 ? lastValid : 1;
        }
        return eligibleMileage;
    }

    private static Claim buildClaim(
        String claimName,
        Id policyId,
        Id repairShopId,
        Date eligibleDate,
        Decimal eligibleMileage,
        String reportNumber
    ) {
        Claim c = new Claim(
            Name = claimName,
            PolicyNumberId = policyId,
            Status = 'Open',
            ReportDate = DateTime.newInstance(eligibleDate, Time.newInstance(12, 0, 0, 0)),
            ReportNumber = reportNumber,
            Labor_Rate__c = 100,
            Mileage__c = eligibleMileage,
            Repair_Shop_Account__c = repairShopId
        );

        String drivenOrTowed = getFirstActivePicklistValue(Claim.SObjectType, 'Driven_or_Towed_In__c');
        if (drivenOrTowed != null) {
            c.Driven_or_Towed_In__c = drivenOrTowed;
        }

        String partsWarranty = getFirstActivePicklistValue(Claim.SObjectType, 'Parts_Warranty__c');
        if (partsWarranty != null) {
            c.Parts_Warranty__c = partsWarranty;
        }

        return c;
    }

    // ============================================================
    // REST EXECUTION & QUERY HELPERS
    // ============================================================

    private static RestResponse executeApi(String requestBody) {
        RestRequest req = new RestRequest();
        req.httpMethod = 'POST';
        req.requestUri = '/services/apexrest/ami/inspection/';
        if (requestBody != null) {
            req.requestBody = Blob.valueOf(requestBody);
        }

        RestResponse res = new RestResponse();
        RestContext.request = req;
        RestContext.response = res;

        Test.startTest();
        AMIInspectionRestService.receiveInspection();
        Test.stopTest();

        return res;
    }

    private static Map<String, Object> parseResponse(RestResponse res) {
        Assert.isNotNull(res.responseBody, 'Response body should not be null.');
        return (Map<String, Object>) JSON.deserializeUntyped(res.responseBody.toString());
    }

    private static Claim getClaimByName(String claimName) {
        return [
            SELECT Id, Name
            FROM Claim
            WHERE Name = :claimName
            LIMIT 1
        ];
    }

    private static ClaimItem getSingleClaimItem(Id claimId) {
        return [
            SELECT Id, Rate__c, Invoice_Number__c, Status__c, Payee_Name__c
            FROM ClaimItem
            WHERE ClaimId = :claimId
            LIMIT 1
        ];
    }

    // ============================================================
    // SUCCESS SCENARIOS
    // ============================================================

    @IsTest
    static void testSuccessfulInspectionWithoutDocument() {
        Claim claimRecord = getClaimByName(CLAIM_SINGLE);
        ClaimItem itemBefore = getSingleClaimItem(claimRecord.Id);

        String payload = JSON.serialize(new Map<String, Object>{
            'claimNumber' => claimRecord.Name,
            'inspectionPrice' => 125.00,
            'invoiceNumber' => 'TEST-INV-001',
            'inspectionCompany' => INSPECTION_COMPANY,
            'documents' => new List<Object>()
        });

        RestResponse res = executeApi(payload);
        Map<String, Object> body = parseResponse(res);

        Assert.areEqual(200, res.statusCode, 'Expected HTTP 200.');
        Assert.areEqual(true, (Boolean) body.get('success'), 'Expected success=true.');
        Assert.areEqual('Inspection processed successfully.', (String) body.get('message'));
        Assert.areEqual(String.valueOf(itemBefore.Id), (String) body.get('claimItemId'));
        Assert.areEqual(0, (Integer) body.get('documentsAttached'));

        ClaimItem itemAfter = getSingleClaimItem(claimRecord.Id);
        Assert.areEqual(125.00, itemAfter.Rate__c, 'Rate__c should be updated.');
        Assert.areEqual('TEST-INV-001', itemAfter.Invoice_Number__c, 'Invoice_Number__c should be updated.');
        Assert.areEqual('Paid', itemAfter.Status__c, 'Status__c should be updated to Paid.');
    }

    @IsTest
    static void testSuccessfulInspectionWithDocument() {
        Claim claimRecord = getClaimByName(CLAIM_SINGLE);
        String base64Data = EncodingUtil.base64Encode(Blob.valueOf('AMI Inspection PDF Report'));

        String payload = JSON.serialize(new Map<String, Object>{
            'claimNumber' => claimRecord.Name,
            'inspectionPrice' => 175.00,
            'invoiceNumber' => 'INV-DOC-TEST-001',
            'inspectionCompany' => INSPECTION_COMPANY,
            'documents' => new List<Object>{
                new Map<String, Object>{
                    'fileName' => 'AMI-Inspection-Report.pdf',
                    'contentType' => 'application/pdf',
                    'base64Data' => base64Data
                }
            }
        });

        RestResponse res = executeApi(payload);
        Map<String, Object> body = parseResponse(res);

        Assert.areEqual(200, res.statusCode, 'Expected HTTP 200.');
        Assert.areEqual(true, (Boolean) body.get('success'));
        Assert.areEqual(1, (Integer) body.get('documentsAttached'));

        List<ContentDocumentLink> links = [
            SELECT ContentDocumentId, ShareType, Visibility
            FROM ContentDocumentLink
            WHERE LinkedEntityId = :claimRecord.Id
        ];
        Assert.areEqual(1, links.size(), 'One file should be linked to the Claim.');
        Assert.areEqual('V', links[0].ShareType);
        Assert.areEqual('AllUsers', links[0].Visibility);

        ContentVersion cv = [
            SELECT Title, PathOnClient
            FROM ContentVersion
            WHERE ContentDocumentId = :links[0].ContentDocumentId
            LIMIT 1
        ];
        Assert.areEqual('AMI-Inspection-Report', cv.Title, 'Extension should be stripped from Title.');
        Assert.areEqual('AMI-Inspection-Report.pdf', cv.PathOnClient);
    }

    @IsTest
    static void testMultipleDocuments() {
        Claim claimRecord = getClaimByName(CLAIM_SINGLE);
        String base64One = EncodingUtil.base64Encode(Blob.valueOf('First AMI document'));
        String base64Two = EncodingUtil.base64Encode(Blob.valueOf('Second AMI document'));

        String payload = JSON.serialize(new Map<String, Object>{
            'claimNumber' => claimRecord.Name,
            'inspectionPrice' => 210.00,
            'invoiceNumber' => 'INV-MULTI-DOC',
            'inspectionCompany' => INSPECTION_COMPANY,
            'documents' => new List<Object>{
                new Map<String, Object>{
                    'fileName' => 'AMI-Document-One.txt',
                    'base64Data' => base64One
                },
                new Map<String, Object>{
                    'fileName' => 'AMI-Document-Two.txt',
                    'base64Data' => base64Two
                }
            }
        });

        RestResponse res = executeApi(payload);
        Map<String, Object> body = parseResponse(res);

        Assert.areEqual(200, res.statusCode);
        Assert.areEqual(true, (Boolean) body.get('success'));
        Assert.areEqual(2, (Integer) body.get('documentsAttached'));

        Integer linkCount = [
            SELECT COUNT()
            FROM ContentDocumentLink
            WHERE LinkedEntityId = :claimRecord.Id
        ];
        Assert.areEqual(2, linkCount, 'Two files should be linked to the Claim.');
    }

    @IsTest
    static void testDocumentWithoutExtension() {
        Claim claimRecord = getClaimByName(CLAIM_SINGLE);
        String base64Data = EncodingUtil.base64Encode(Blob.valueOf('AMI Test File'));

        String payload = JSON.serialize(new Map<String, Object>{
            'claimNumber' => claimRecord.Name,
            'inspectionPrice' => 180.00,
            'invoiceNumber' => 'INV-NO-EXTENSION',
            'documents' => new List<Object>{
                new Map<String, Object>{
                    'fileName' => 'AMITestFile',
                    'base64Data' => base64Data
                }
            }
        });

        RestResponse res = executeApi(payload);
        Map<String, Object> body = parseResponse(res);

        Assert.areEqual(200, res.statusCode);
        Assert.areEqual(1, (Integer) body.get('documentsAttached'));

        ContentDocumentLink link = [
            SELECT ContentDocumentId
            FROM ContentDocumentLink
            WHERE LinkedEntityId = :claimRecord.Id
            LIMIT 1
        ];
        ContentVersion cv = [
            SELECT Title
            FROM ContentVersion
            WHERE ContentDocumentId = :link.ContentDocumentId
            LIMIT 1
        ];
        Assert.areEqual('AMITestFile', cv.Title);
    }

    @IsTest
    static void testInvalidDocumentEntriesAreSkipped() {
        Claim claimRecord = getClaimByName(CLAIM_SINGLE);
        String validBase64 = EncodingUtil.base64Encode(Blob.valueOf('Valid content'));

        String payload = JSON.serialize(new Map<String, Object>{
            'claimNumber' => claimRecord.Name,
            'inspectionPrice' => 125.00,
            'invoiceNumber' => 'INV-INVALID-DOC',
            'inspectionCompany' => INSPECTION_COMPANY,
            'documents' => new List<Object>{
                new Map<String, Object>{
                    'fileName' => '',
                    'base64Data' => validBase64
                },
                new Map<String, Object>{
                    'fileName' => 'MissingData.txt',
                    'base64Data' => ''
                }
            }
        });

        RestResponse res = executeApi(payload);
        Map<String, Object> body = parseResponse(res);

        Assert.areEqual(200, res.statusCode);
        Assert.areEqual(true, (Boolean) body.get('success'));
        Assert.areEqual(0, (Integer) body.get('documentsAttached'));

        ClaimItem itemAfter = getSingleClaimItem(claimRecord.Id);
        Assert.areEqual('Paid', itemAfter.Status__c);
    }

    @IsTest
    static void testDocumentsNullAndBlankInspectionCompany() {
        Claim claimRecord = getClaimByName(CLAIM_SINGLE);

        String payload = JSON.serialize(new Map<String, Object>{
            'claimNumber' => claimRecord.Name,
            'inspectionPrice' => 240.00,
            'invoiceNumber' => 'INV-NULL-DOC',
            'inspectionCompany' => '',
            'documents' => null
        });

        RestResponse res = executeApi(payload);
        Map<String, Object> body = parseResponse(res);

        Assert.areEqual(200, res.statusCode);
        Assert.areEqual(true, (Boolean) body.get('success'));
        Assert.areEqual(0, (Integer) body.get('documentsAttached'));
    }

    // ============================================================
    // BUSINESS RULE & CONFLICT SCENARIOS
    // ============================================================

    @IsTest
    static void testAlreadyPaidInspectionReturnsConflict() {
        Claim claimRecord = getClaimByName(CLAIM_PAID);
        ClaimItem itemBefore = getSingleClaimItem(claimRecord.Id);
        Assert.areEqual('Paid', itemBefore.Status__c, 'Precondition: ClaimItem must already be Paid.');

        String payload = JSON.serialize(new Map<String, Object>{
            'claimNumber' => claimRecord.Name,
            'inspectionPrice' => 999.00,
            'invoiceNumber' => 'INV-DUPLICATE-999',
            'inspectionCompany' => INSPECTION_COMPANY,
            'documents' => new List<Object>()
        });

        RestResponse res = executeApi(payload);
        Map<String, Object> body = parseResponse(res);

        Assert.areEqual(409, res.statusCode, 'Duplicate submission for Paid item must return 409.');
        Assert.areEqual(false, (Boolean) body.get('success'));
        Assert.areEqual(
            'The inspection has already been paid. Duplicate inspection report submissions are not allowed.',
            (String) body.get('message')
        );
        Assert.areEqual(String.valueOf(itemBefore.Id), (String) body.get('claimItemId'));
        Assert.areEqual(0, (Integer) body.get('documentsAttached'));

        ClaimItem itemAfter = getSingleClaimItem(claimRecord.Id);
        Assert.areEqual(EXISTING_PAID_RATE, itemAfter.Rate__c, 'Rate__c must not change on duplicate call.');
        Assert.areEqual(EXISTING_PAID_INVOICE, itemAfter.Invoice_Number__c, 'Invoice_Number__c must not change on duplicate call.');
    }

    @IsTest
    static void testInvalidClaimNumber() {
        String payload = JSON.serialize(new Map<String, Object>{
            'claimNumber' => 'CL-9999.INVALID',
            'inspectionPrice' => 125.00,
            'invoiceNumber' => 'INV-INVALID-001',
            'inspectionCompany' => INSPECTION_COMPANY,
            'documents' => new List<Object>()
        });

        RestResponse res = executeApi(payload);
        Map<String, Object> body = parseResponse(res);

        Assert.areEqual(404, res.statusCode);
        Assert.areEqual(false, (Boolean) body.get('success'));
        Assert.areEqual('Claim not found for Claim Number: CL-9999.INVALID', (String) body.get('message'));
    }

    @IsTest
    static void testClaimWithoutInspectionItem() {
        Claim claimRecord = getClaimByName(CLAIM_NO_ITEM);

        String payload = JSON.serialize(new Map<String, Object>{
            'claimNumber' => claimRecord.Name,
            'inspectionPrice' => 125.00,
            'invoiceNumber' => 'INV-NO-ITEM',
            'inspectionCompany' => INSPECTION_COMPANY,
            'documents' => new List<Object>()
        });

        RestResponse res = executeApi(payload);
        Map<String, Object> body = parseResponse(res);

        Assert.areEqual(404, res.statusCode);
        Assert.areEqual(false, (Boolean) body.get('success'));
        Assert.areEqual('No Inspection Claim Item found for Claim: ' + claimRecord.Name, (String) body.get('message'));
    }

    @IsTest
    static void testMultipleInspectionItems() {
        Claim claimRecord = getClaimByName(CLAIM_MULTI);

        String payload = JSON.serialize(new Map<String, Object>{
            'claimNumber' => claimRecord.Name,
            'inspectionPrice' => 200.00,
            'invoiceNumber' => 'INV-MULTIPLE',
            'inspectionCompany' => INSPECTION_COMPANY,
            'documents' => new List<Object>()
        });

        RestResponse res = executeApi(payload);
        Map<String, Object> body = parseResponse(res);

        Assert.areEqual(409, res.statusCode);
        Assert.areEqual(false, (Boolean) body.get('success'));
        Assert.areEqual(
            'Multiple Inspection Claim Items found for Claim: ' + claimRecord.Name +
            '. Unable to determine the correct Claim Item.',
            (String) body.get('message')
        );
    }

    @IsTest
    static void testInspectionCompanyNotPopulatedOnClaimItem() {
        Claim claimRecord = getClaimByName(CLAIM_NO_PAYEE);
        ClaimItem item = getSingleClaimItem(claimRecord.Id);
        Assert.isNull(item.Payee_Name__c, 'Precondition: Payee_Name__c must be null.');

        String payload = JSON.serialize(new Map<String, Object>{
            'claimNumber' => claimRecord.Name,
            'inspectionPrice' => 125.00,
            'invoiceNumber' => 'INV-NO-PAYEE',
            'inspectionCompany' => INSPECTION_COMPANY,
            'documents' => new List<Object>()
        });

        RestResponse res = executeApi(payload);
        Map<String, Object> body = parseResponse(res);

        Assert.areEqual(400, res.statusCode);
        Assert.areEqual(false, (Boolean) body.get('success'));
        Assert.areEqual(
            'Inspection Company is not populated on the Inspection Claim Item.',
            (String) body.get('message')
        );
    }

    @IsTest
    static void testInvalidInspectionCompany() {
        Claim claimRecord = getClaimByName(CLAIM_SINGLE);

        String payload = JSON.serialize(new Map<String, Object>{
            'claimNumber' => claimRecord.Name,
            'inspectionPrice' => 125.00,
            'invoiceNumber' => 'INV-WRONG-COMPANY',
            'inspectionCompany' => 'INVALID COMPANY XYZ',
            'documents' => new List<Object>()
        });

        RestResponse res = executeApi(payload);
        Map<String, Object> body = parseResponse(res);

        Assert.areEqual(409, res.statusCode);
        Assert.areEqual(false, (Boolean) body.get('success'));
        Assert.areEqual(
            'Inspection Company does not match the Inspection Claim Item.',
            (String) body.get('message')
        );
    }

    // ============================================================
    // REQUEST VALIDATION & ERROR HANDLING SCENARIOS
    // ============================================================

    @IsTest
    static void testMissingClaimNumber() {
        String payload = JSON.serialize(new Map<String, Object>{
            'inspectionPrice' => 125.00,
            'invoiceNumber' => 'INV-MISSING-CLAIM',
            'documents' => new List<Object>()
        });

        RestResponse res = executeApi(payload);
        Map<String, Object> body = parseResponse(res);

        Assert.areEqual(400, res.statusCode);
        Assert.areEqual(false, (Boolean) body.get('success'));
        Assert.areEqual('Claim Number is required.', (String) body.get('message'));
    }

    @IsTest
    static void testMissingInspectionPrice() {
        String payload = JSON.serialize(new Map<String, Object>{
            'claimNumber' => CLAIM_SINGLE,
            'invoiceNumber' => 'INV-MISSING-PRICE',
            'documents' => new List<Object>()
        });

        RestResponse res = executeApi(payload);
        Map<String, Object> body = parseResponse(res);

        Assert.areEqual(400, res.statusCode);
        Assert.areEqual(false, (Boolean) body.get('success'));
        Assert.areEqual('Inspection Price is required.', (String) body.get('message'));
    }

    @IsTest
    static void testMissingInvoiceNumber() {
        String payload = JSON.serialize(new Map<String, Object>{
            'claimNumber' => CLAIM_SINGLE,
            'inspectionPrice' => 125.00,
            'documents' => new List<Object>()
        });

        RestResponse res = executeApi(payload);
        Map<String, Object> body = parseResponse(res);

        Assert.areEqual(400, res.statusCode);
        Assert.areEqual(false, (Boolean) body.get('success'));
        Assert.areEqual('Invoice Number is required.', (String) body.get('message'));
    }

    @IsTest
    static void testEmptyRequestBody() {
        RestResponse res = executeApi('');
        Map<String, Object> body = parseResponse(res);

        Assert.areEqual(400, res.statusCode);
        Assert.areEqual(false, (Boolean) body.get('success'));
        Assert.areEqual('Request body is required.', (String) body.get('message'));
    }

    @IsTest
    static void testNullRequestBody() {
        RestResponse res = executeApi(null);
        Map<String, Object> body = parseResponse(res);

        Assert.areEqual(400, res.statusCode);
        Assert.areEqual(false, (Boolean) body.get('success'));
        Assert.areEqual('Request body is required.', (String) body.get('message'));
    }

    @IsTest
    static void testNullRestRequest() {
        RestContext.request = null;
        RestContext.response = new RestResponse();

        Test.startTest();
        AMIInspectionRestService.receiveInspection();
        Test.stopTest();

        Map<String, Object> body = parseResponse(RestContext.response);
        Assert.areEqual(400, RestContext.response.statusCode);
        Assert.areEqual(false, (Boolean) body.get('success'));
        Assert.areEqual('Request body is required.', (String) body.get('message'));
    }

    @IsTest
    static void testInvalidJson() {
        RestResponse res = executeApi('{ "claimNumber": "CL-123", ');
        Map<String, Object> body = parseResponse(res);

        Assert.areEqual(400, res.statusCode);
        Assert.areEqual(false, (Boolean) body.get('success'));
        Assert.isTrue(
            ((String) body.get('message')).startsWith('Invalid JSON payload:'),
            'Expected invalid JSON message prefix.'
        );
    }

    @IsTest
    static void testNullPayload() {
        RestResponse res = executeApi('null');
        Map<String, Object> body = parseResponse(res);

        Assert.areEqual(400, res.statusCode);
        Assert.areEqual(false, (Boolean) body.get('success'));
        Assert.areEqual('Request payload is required.', (String) body.get('message'));
    }

    @IsTest
    static void testInvalidBase64ReturnsServerError() {
        Claim claimRecord = getClaimByName(CLAIM_SINGLE);

        String payload = JSON.serialize(new Map<String, Object>{
            'claimNumber' => claimRecord.Name,
            'inspectionPrice' => 190.00,
            'invoiceNumber' => 'INV-BAD-BASE64',
            'inspectionCompany' => INSPECTION_COMPANY,
            'documents' => new List<Object>{
                new Map<String, Object>{
                    'fileName' => 'Invalid.txt',
                    'base64Data' => 'INVALID_BASE64_@@@'
                }
            }
        });

        RestResponse res = executeApi(payload);
        Map<String, Object> body = parseResponse(res);

        Assert.areEqual(500, res.statusCode);
        Assert.areEqual(false, (Boolean) body.get('success'));
        Assert.areEqual('Unexpected error while processing inspection.', (String) body.get('message'));
    }
}