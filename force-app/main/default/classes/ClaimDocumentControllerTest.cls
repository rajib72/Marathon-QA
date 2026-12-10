/*******************************************************************************************
* @File Name          : ClaimDocumentControllerTest.cls
* @Description        : MRT3-46 Tests for ClaimDocumentController.
*                       Since 2026-12-03 a Claim can't be inserted in an Apex test in QA (the
*                       Claim notification trigger queues chained jobs, which tests don't
*                       allow). So the files are linked to an Account, and the Claim access
*                       result comes from ClaimDocumentController.testReadAccess/testEditAccess.
* Change History:
* DATE         AUTHOR                      Change Description
* ----------   --------------------        ---------------------------------------------
* 2026-11-04   (developer)                 MRT3-46 Initial version
* 2026-12-07   (developer)                 MIB-108 No Claim inserts; test-only access switch
******************************************************************************************/
@isTest
private class ClaimDocumentControllerTest {

    private static final String PERMISSION_SET = 'Claims_DocumentTagging';

    // =========================================================
    // TEST SETUP
    // The Account stands in for the Claim: files link to it the same way.
    // =========================================================
    @testSetup
    static void setData() {
        Account parent = TestDataFactory.createAccount(false);
        parent.AccountNumber = 'WUS';
        parent.FirstName = 'Doc';
        parent.LastName = 'Tag Test';
        parent.BillingStreet = '100 Test Street';
        parent.BillingCity = 'Chicago';
        parent.BillingState = 'IL';
        parent.BillingPostalCode = '60601';
        parent.Phone = '3125550100';
        insert parent;

        // Salesforce file on the record (not yet moved to S3)
        TestDataFactory.createContentDocument(true, parent.Id);

        // File already moved to S3 for the same record
        insert new V2_AWS3__File__c(
            V2_AWS3__File_Name__c = 'Moved Estimate.pdf',
            V2_AWS3__File_Type__c = 'pdf',
            V2_AWS3__File_URL__c = 'https://example.com/Claim/12345/Moved%20Estimate.pdf',
            V2_AWS3__File_Version__c = 0,
            V2_AWS3__Related_To__c = parent.Id,
            V2_AWS3__Package_Type__c = 'AwsS3'
        );
    }

    // =========================================================
    // HELPERS
    // =========================================================

    private static Id parentId() {
        return [SELECT Id FROM Account WHERE LastName = 'Tag Test' LIMIT 1].Id;
    }

    private static void giveAccess(Boolean canRead, Boolean canEdit) {
        ClaimDocumentController.testReadAccess = canRead;
        ClaimDocumentController.testEditAccess = canEdit;
    }

    private static ContentVersion getVersion(Id recordId) {
        Id documentId = [
            SELECT ContentDocumentId FROM ContentDocumentLink
            WHERE LinkedEntityId = :recordId LIMIT 1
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

    /** A user with no permission set. */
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
        Id recordId = parentId();
        ContentVersion version = getVersion(recordId);
        User me = runningUserWithPermission();
        giveAccess(true, true);

        Integer saved;
        System.runAs(me) {
            Test.startTest();
            saved = ClaimDocumentController.saveUploadedFileTags(
                recordId,
                new List<Id>{ version.ContentDocumentId },
                new List<String>{ 'Estimate', 'CarFax', 'Estimate' },
                '  Shop estimate  '
            );
            Test.stopTest();
        }

        ContentVersion updated = getVersion(recordId);
        Assert.areEqual(1, saved, 'One file should be tagged');
        Assert.isTrue(updated.Document_Tags__c.contains('Estimate'), 'Estimate tag saved');
        Assert.isTrue(updated.Document_Tags__c.contains('CarFax'), 'CarFax tag saved');
        Assert.areEqual('Shop estimate', updated.Description, 'Description trimmed and saved');
    }

    @isTest
    static void saveUploadedFileTagsIgnoresFilesNotOnClaim() {
        Id recordId = parentId();
        ContentVersion stray = new ContentVersion(
            Title = 'Not on claim',
            PathOnClient = 'NotOnClaim.pdf',
            VersionData = Blob.valueOf('x')
        );
        insert stray;
        stray = [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :stray.Id];
        User me = runningUserWithPermission();
        giveAccess(true, true);

        Integer saved;
        System.runAs(me) {
            saved = ClaimDocumentController.saveUploadedFileTags(
                recordId, new List<Id>{ stray.ContentDocumentId },
                new List<String>{ 'Estimate' }, null);
        }
        Assert.areEqual(0, saved, 'Files not linked to the Claim are not tagged');
    }

    @isTest
    static void saveUploadedFileTagsRequiresTags() {
        Id recordId = parentId();
        ContentVersion version = getVersion(recordId);
        User me = runningUserWithPermission();
        giveAccess(true, true);

        System.runAs(me) {
            try {
                ClaimDocumentController.saveUploadedFileTags(
                    recordId, new List<Id>{ version.ContentDocumentId },
                    new List<String>(), null);
                Assert.fail('Expected an error when no tags are chosen');
            } catch (AuraHandledException e) {
                Assert.areEqual(ClaimDocumentController.ERR_NO_TAGS, e.getMessage());
            }
        }
    }

    @isTest
    static void saveUploadedFileTagsRejectsUnknownTag() {
        Id recordId = parentId();
        ContentVersion version = getVersion(recordId);
        User me = runningUserWithPermission();
        giveAccess(true, true);

        System.runAs(me) {
            try {
                ClaimDocumentController.saveUploadedFileTags(
                    recordId, new List<Id>{ version.ContentDocumentId },
                    new List<String>{ 'Not A Real Tag' }, null);
                Assert.fail('Expected an error for a tag not in the value set');
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().startsWith(ClaimDocumentController.ERR_BAD_TAG));
            }
        }
    }

    @isTest
    static void userWithoutPermissionCannotTag() {
        Id recordId = parentId();
        ContentVersion version = getVersion(recordId);
        User noAccess = userWithoutPermission();
        giveAccess(false, false);

        System.runAs(noAccess) {
            Assert.isFalse(ClaimDocumentController.canEditTags(), 'No custom permission');
            try {
                ClaimDocumentController.saveUploadedFileTags(
                    recordId, new List<Id>{ version.ContentDocumentId },
                    new List<String>{ 'Estimate' }, null);
                Assert.fail('Expected a permission error');
            } catch (AuraHandledException e) {
                Assert.areEqual(ClaimDocumentController.ERR_NO_PERMISSION, e.getMessage());
            }
            try {
                ClaimDocumentController.getClaimDocuments(recordId);
                Assert.fail('Expected a Claim access error');
            } catch (AuraHandledException e) {
                Assert.areEqual(ClaimDocumentController.ERR_NO_CLAIM_ACCESS, e.getMessage());
            }
        }
    }

    @isTest
    static void permissionWithoutClaimEditAccessCannotTag() {
        Id recordId = parentId();
        ContentVersion version = getVersion(recordId);
        User me = runningUserWithPermission();
        giveAccess(true, false);

        System.runAs(me) {
            try {
                ClaimDocumentController.saveUploadedFileTags(
                    recordId, new List<Id>{ version.ContentDocumentId },
                    new List<String>{ 'Estimate' }, null);
                Assert.fail('Expected a Claim access error');
            } catch (AuraHandledException e) {
                Assert.areEqual(ClaimDocumentController.ERR_NO_CLAIM_ACCESS, e.getMessage());
            }
            Assert.isFalse(ClaimDocumentController.getClaimDocuments(recordId).canEdit, 'Read-only on the Claim');
        }
    }

    @isTest
    static void getClaimDocumentsReturnsSalesforceAndS3Files() {
        Id recordId = parentId();
        User me = runningUserWithPermission();
        giveAccess(true, true);

        ClaimDocumentController.DocumentsResult result;
        System.runAs(me) {
            Test.startTest();
            result = ClaimDocumentController.getClaimDocuments(recordId);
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
        Id recordId = parentId();
        ContentVersion version = getVersion(recordId);
        User me = runningUserWithPermission();
        giveAccess(true, true);

        System.runAs(me) {
            Test.startTest();
            ClaimDocumentController.updateDocumentTags(
                recordId, version.Id, new List<String>{ 'Final Invoice' }, 'Paid invoice');
            Test.stopTest();
        }

        ContentVersion updated = getVersion(recordId);
        Assert.areEqual('Final Invoice', updated.Document_Tags__c);
        Assert.areEqual('Paid invoice', updated.Description);
    }

    @isTest
    static void updateDocumentTagsOnS3File() {
        Id recordId = parentId();
        V2_AWS3__File__c s3File = [SELECT Id FROM V2_AWS3__File__c LIMIT 1];
        User me = runningUserWithPermission();
        giveAccess(true, true);

        System.runAs(me) {
            Test.startTest();
            ClaimDocumentController.updateDocumentTags(
                recordId, s3File.Id,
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
        Id recordId = parentId();
        V2_AWS3__File__c otherFile = new V2_AWS3__File__c(
            V2_AWS3__File_Name__c = 'Other.pdf',
            V2_AWS3__Related_To__c = UserInfo.getUserId() // not this record
        );
        insert otherFile;
        User me = runningUserWithPermission();
        giveAccess(true, true);

        System.runAs(me) {
            try {
                ClaimDocumentController.updateDocumentTags(
                    recordId, otherFile.Id, new List<String>{ 'Estimate' }, null);
                Assert.fail('Expected an error for a file on another record');
            } catch (AuraHandledException e) {
                Assert.areEqual(ClaimDocumentController.ERR_NOT_ON_CLAIM, e.getMessage());
            }
            try {
                ClaimDocumentController.updateDocumentTags(
                    recordId, recordId, new List<String>{ 'Estimate' }, null);
                Assert.fail('Expected an error for an unsupported record type');
            } catch (AuraHandledException e) {
                Assert.areEqual(ClaimDocumentController.ERR_NOT_ON_CLAIM, e.getMessage());
            }
        }
    }

    @isTest
    static void realAccessCheckOnlyAcceptsClaims() {
        // No test switch: the real check runs, and anything that isn't a Claim is refused
        Assert.isFalse(ClaimDocumentController.hasAccess(parentId(), false), 'Not a Claim');
        Assert.isFalse(ClaimDocumentController.hasAccess(null, false), 'No record');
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