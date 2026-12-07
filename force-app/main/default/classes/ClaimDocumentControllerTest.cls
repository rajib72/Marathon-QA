/*******************************************************************************************
* @File Name          : ClaimDocumentControllerTest.cls
* @Description        : MRT3-46 Tests for ClaimDocumentController.
* Change History:
* DATE         AUTHOR                      Change Description
* ----------   --------------------        ---------------------------------------------
* 2026-11-04   (developer)                 MRT3-46 Initial version
******************************************************************************************/
@isTest
private class ClaimDocumentControllerTest {

    private static final String PERMISSION_SET = 'Claims_DocumentTagging';

    // =========================================================
    // TEST SETUP
    // Account / Policy set-up follows S3FileMigrationBatchTest so the
    // Sold Contract required-field validation is not hit.
    // =========================================================
    @testSetup
    static void setData() {
        Account testAccount = TestDataFactory.createAccount(false);
        testAccount.AccountNumber = 'WUS';
        testAccount.FirstName = 'Doc';
        testAccount.LastName = 'Tag Test';
        testAccount.BillingStreet = '100 Test Street';
        testAccount.BillingCity = 'Chicago';
        testAccount.BillingState = 'IL';
        testAccount.BillingPostalCode = '60601';
        testAccount.Phone = '3125550100';
        insert testAccount;

        InsurancePolicy policy = TestDataFactory.createInsurancePolicy(false, testAccount.Id);
        policy.Client__c = testAccount.Id;
        policy.NameInsuredId = testAccount.Id;

        // Coverage window that always contains today, so the Claim passes the
        // Prevent_Processing_of_Ineligible_Claims validation rule (same approach as
        // PaymentIntegrationHandlerTest): sold 60 days ago, effective 30 days ago,
        // expires in a year; mileage window 1,000 to 100,000.
        Date todayDate = Date.today();
        policy.SaleDate = Datetime.newInstance(todayDate.addDays(-60), Time.newInstance(12, 0, 0, 0));
        putIfCreateable(policy, 'Sale_Date__c', todayDate.addDays(-60));
        putIfCreateable(policy, 'Effective_Date__c', todayDate.addDays(-30));
        putIfCreateable(policy, 'Expiration_Date__c', todayDate.addDays(365));
        putIfCreateable(policy, 'Vehicle_Mileage_at_Contract_Inception__c', 1000);
        putIfCreateable(policy, 'Effective_Mileage__c', 1000);
        putIfCreateable(policy, 'Expiration_Mileage__c', 100000);
        insert policy;

        // Report Date today (from TestDataFactory) and mileage inside the window above.
        // Required auto fields get the first active picklist value, as in
        // PaymentIntegrationHandlerTest.
        Claim testClaim = TestDataFactory.createClaim(false, policy.Id);
        testClaim.Mileage__c = 5000;
        putIfCreateable(testClaim, 'Driven_or_Towed_In__c', firstActivePicklistValue('Driven_or_Towed_In__c'));
        putIfCreateable(testClaim, 'Parts_Warranty__c', firstActivePicklistValue('Parts_Warranty__c'));
        insert testClaim;

        // Salesforce file on the Claim (not yet moved to S3)
        TestDataFactory.createContentDocument(true, testClaim.Id);

        // File already moved to S3 for the same Claim
        insert new V2_AWS3__File__c(
            V2_AWS3__File_Name__c = 'Moved Estimate.pdf',
            V2_AWS3__File_Type__c = 'pdf',
            V2_AWS3__File_URL__c = 'https://example.com/Claim/12345/Moved%20Estimate.pdf',
            V2_AWS3__File_Version__c = 0,
            V2_AWS3__Related_To__c = testClaim.Id,
            V2_AWS3__Package_Type__c = 'AwsS3'
        );
    }

    // =========================================================
    // HELPERS
    // =========================================================

    /** Sets a field only if it exists, is writable and the value isn't null. */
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

    /** First active value of a Claim picklist, or null if the field doesn't exist. */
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

    private static ContentVersion getClaimVersion(Id claimId) {
        Id documentId = [
            SELECT ContentDocumentId FROM ContentDocumentLink
            WHERE LinkedEntityId = :claimId LIMIT 1
        ].ContentDocumentId;
        return [
            SELECT Id, ContentDocumentId, Document_Tags__c, Description
            FROM ContentVersion
            WHERE ContentDocumentId = :documentId AND IsLatest = true
            LIMIT 1
        ];
    }

    /** Gives the running user the permission set (separate runAs avoids mixed DML). */
    private static User runningUserWithPermission() {
        User me = new User(Id = UserInfo.getUserId());
        PermissionSet ps = [SELECT Id FROM PermissionSet WHERE Name = :PERMISSION_SET LIMIT 1];
        Integer existing = [
            SELECT COUNT() FROM PermissionSetAssignment
            WHERE AssigneeId = :me.Id AND PermissionSetId = :ps.Id
        ];
        if (existing == 0) {
            System.runAs(me) {
                insert new PermissionSetAssignment(AssigneeId = me.Id, PermissionSetId = ps.Id);
            }
        }
        return me;
    }

    /** A user with no permission set and no Claim access. */
    private static User userWithoutPermission() {
        Profile standardProfile = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        String unique = UserInfo.getOrganizationId() + String.valueOf(Datetime.now().getTime());
        User u = new User(
            ProfileId = standardProfile.Id,
            LastName = 'NoTagAccess',
            Email = 'notag' + unique + '@example.com',
            Username = 'notag' + unique + '@example.com.mrt346',
            Alias = 'notag',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US',
            LocaleSidKey = 'en_US',
            TimeZoneSidKey = 'America/Chicago'
        );
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert u;
        }
        return u;
    }

    // =========================================================
    // TESTS
    // =========================================================
    @isTest
    static void getTagOptionsReturnsValueSet() {
        Test.startTest();
        List<ClaimDocumentController.TagOption> options = ClaimDocumentController.getTagOptions();
        Test.stopTest();

        Assert.areEqual(21, options.size(), 'All 21 Document Tags should be returned');
        Assert.areEqual('Diagnoses', options[0].value, 'Value set order should be kept');
    }

    @isTest
    static void saveUploadedFileTagsSavesTagsAndDescription() {
        Claim testClaim = getClaim();
        ContentVersion version = getClaimVersion(testClaim.Id);
        User me = runningUserWithPermission();

        Integer saved;
        System.runAs(me) {
            Test.startTest();
            saved = ClaimDocumentController.saveUploadedFileTags(
                testClaim.Id,
                new List<Id>{ version.ContentDocumentId },
                new List<String>{ 'Estimate', 'CarFax', 'Estimate' },
                '  Shop estimate  '
            );
            Test.stopTest();
        }

        ContentVersion updated = getClaimVersion(testClaim.Id);
        Assert.areEqual(1, saved, 'One file should be tagged');
        Assert.isTrue(updated.Document_Tags__c.contains('Estimate'), 'Estimate tag saved');
        Assert.isTrue(updated.Document_Tags__c.contains('CarFax'), 'CarFax tag saved');
        Assert.areEqual('Shop estimate', updated.Description, 'Description trimmed and saved');
    }

    @isTest
    static void saveUploadedFileTagsIgnoresFilesNotOnClaim() {
        Claim testClaim = getClaim();
        ContentVersion stray = new ContentVersion(
            Title = 'Not on claim',
            PathOnClient = 'NotOnClaim.pdf',
            VersionData = Blob.valueOf('x')
        );
        insert stray;
        stray = [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :stray.Id];
        User me = runningUserWithPermission();

        Integer saved;
        System.runAs(me) {
            saved = ClaimDocumentController.saveUploadedFileTags(
                testClaim.Id, new List<Id>{ stray.ContentDocumentId },
                new List<String>{ 'Estimate' }, null);
        }
        Assert.areEqual(0, saved, 'Files not linked to the Claim are not tagged');
    }

    @isTest
    static void saveUploadedFileTagsRequiresTags() {
        Claim testClaim = getClaim();
        ContentVersion version = getClaimVersion(testClaim.Id);
        User me = runningUserWithPermission();

        System.runAs(me) {
            try {
                ClaimDocumentController.saveUploadedFileTags(
                    testClaim.Id, new List<Id>{ version.ContentDocumentId },
                    new List<String>(), null);
                Assert.fail('Expected an error when no tags are chosen');
            } catch (AuraHandledException e) {
                Assert.areEqual(ClaimDocumentController.ERR_NO_TAGS, e.getMessage());
            }
        }
    }

    @isTest
    static void saveUploadedFileTagsRejectsUnknownTag() {
        Claim testClaim = getClaim();
        ContentVersion version = getClaimVersion(testClaim.Id);
        User me = runningUserWithPermission();

        System.runAs(me) {
            try {
                ClaimDocumentController.saveUploadedFileTags(
                    testClaim.Id, new List<Id>{ version.ContentDocumentId },
                    new List<String>{ 'Not A Real Tag' }, null);
                Assert.fail('Expected an error for a tag not in the value set');
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().startsWith(ClaimDocumentController.ERR_BAD_TAG));
            }
        }
    }

    @isTest
    static void userWithoutPermissionCannotTag() {
        Claim testClaim = getClaim();
        ContentVersion version = getClaimVersion(testClaim.Id);
        User noAccess = userWithoutPermission();

        System.runAs(noAccess) {
            Assert.isFalse(ClaimDocumentController.canEditTags(), 'No custom permission');
            try {
                ClaimDocumentController.saveUploadedFileTags(
                    testClaim.Id, new List<Id>{ version.ContentDocumentId },
                    new List<String>{ 'Estimate' }, null);
                Assert.fail('Expected a permission error');
            } catch (AuraHandledException e) {
                Assert.areEqual(ClaimDocumentController.ERR_NO_PERMISSION, e.getMessage());
            }
            try {
                ClaimDocumentController.getClaimDocuments(testClaim.Id);
                Assert.fail('Expected a Claim access error');
            } catch (AuraHandledException e) {
                Assert.areEqual(ClaimDocumentController.ERR_NO_CLAIM_ACCESS, e.getMessage());
            }
        }
    }

    @isTest
    static void getClaimDocumentsReturnsSalesforceAndS3Files() {
        Claim testClaim = getClaim();
        User me = runningUserWithPermission();

        ClaimDocumentController.DocumentsResult result;
        System.runAs(me) {
            Test.startTest();
            result = ClaimDocumentController.getClaimDocuments(testClaim.Id);
            Test.stopTest();
        }

        Assert.isTrue(result.canEdit, 'User with permission set and Claim edit access can edit');
        Assert.areEqual(2, result.documents.size(), 'One Salesforce file and one S3 file');
        Set<String> sources = new Set<String>();
        for (ClaimDocumentController.DocumentRow row : result.documents) {
            sources.add(row.source);
        }
        Assert.isTrue(sources.contains(ClaimDocumentController.SOURCE_SALESFORCE));
        Assert.isTrue(sources.contains(ClaimDocumentController.SOURCE_S3));
    }

    @isTest
    static void updateDocumentTagsOnSalesforceFile() {
        Claim testClaim = getClaim();
        ContentVersion version = getClaimVersion(testClaim.Id);
        User me = runningUserWithPermission();

        System.runAs(me) {
            Test.startTest();
            ClaimDocumentController.updateDocumentTags(
                testClaim.Id, version.Id, new List<String>{ 'Final Invoice' }, 'Paid invoice');
            Test.stopTest();
        }

        ContentVersion updated = getClaimVersion(testClaim.Id);
        Assert.areEqual('Final Invoice', updated.Document_Tags__c);
        Assert.areEqual('Paid invoice', updated.Description);
    }

    @isTest
    static void updateDocumentTagsOnS3File() {
        Claim testClaim = getClaim();
        V2_AWS3__File__c s3File = [SELECT Id FROM V2_AWS3__File__c LIMIT 1];
        User me = runningUserWithPermission();

        System.runAs(me) {
            Test.startTest();
            ClaimDocumentController.updateDocumentTags(
                testClaim.Id, s3File.Id,
                new List<String>{ 'Inspection Report', 'Inspection Pictures' }, null);
            Test.stopTest();
        }

        V2_AWS3__File__c updated = [
            SELECT Document_Tags__c, Document_Description__c FROM V2_AWS3__File__c WHERE Id = :s3File.Id
        ];
        Assert.isTrue(updated.Document_Tags__c.contains('Inspection Report'));
        Assert.isTrue(updated.Document_Tags__c.contains('Inspection Pictures'));
        Assert.isNull(updated.Document_Description__c);
    }

    @isTest
    static void updateDocumentTagsRejectsFileFromAnotherRecord() {
        Claim testClaim = getClaim();
        V2_AWS3__File__c otherFile = new V2_AWS3__File__c(
            V2_AWS3__File_Name__c = 'Other.pdf',
            V2_AWS3__Related_To__c = UserInfo.getUserId() // not this Claim
        );
        insert otherFile;
        User me = runningUserWithPermission();

        System.runAs(me) {
            try {
                ClaimDocumentController.updateDocumentTags(
                    testClaim.Id, otherFile.Id, new List<String>{ 'Estimate' }, null);
                Assert.fail('Expected an error for a file on another record');
            } catch (AuraHandledException e) {
                Assert.areEqual(ClaimDocumentController.ERR_NOT_ON_CLAIM, e.getMessage());
            }
            try {
                ClaimDocumentController.updateDocumentTags(
                    testClaim.Id, testClaim.Id, new List<String>{ 'Estimate' }, null);
                Assert.fail('Expected an error for an unsupported record type');
            } catch (AuraHandledException e) {
                Assert.areEqual(ClaimDocumentController.ERR_NOT_ON_CLAIM, e.getMessage());
            }
        }
    }

    @isTest
    static void rowsSortNewestFirst() {
        ClaimDocumentController.DocumentRow older = new ClaimDocumentController.DocumentRow();
        older.addedDate = Datetime.now().addDays(-1);
        ClaimDocumentController.DocumentRow newer = new ClaimDocumentController.DocumentRow();
        newer.addedDate = Datetime.now();
        ClaimDocumentController.DocumentRow undated = new ClaimDocumentController.DocumentRow();

        List<ClaimDocumentController.DocumentRow> rows =
            new List<ClaimDocumentController.DocumentRow>{ undated, older, newer };
        rows.sort();

        Assert.areEqual(newer, rows[0]);
        Assert.areEqual(undated, rows[2]);
    }
}