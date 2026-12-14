/*******************************************************************************************
* @File Name          : ClaimDocumentRenameTest.cls
* @Description        : MIB-99 Tests for renaming Claim documents
*                       (ClaimDocumentController.renameDocument) and for S3FileMigrationBatch
*                       copying the original name to the S3 File record.
* Change History:
* DATE         AUTHOR                      Change Description
* ----------   --------------------        ---------------------------------------------
* 2026-12-07   (developer)                 MIB-99 Initial version
* 2026-12-07   (developer)                 MIB-99 No Claim inserts; test-only access switch
* 2026-12-09   (developer)                 MIB-99 Files already in S3 can't be renamed
* 2026-12-09   (developer)                 MIB-99 "Without permission" test runs as a new user
******************************************************************************************/
@isTest
private class ClaimDocumentRenameTest {

    private static final String RENAME_PERMISSION_SET = 'Claims_RenameDocuments';
    private static final String S3_URL = 'https://example.com/Claim/12345/Moved%20Estimate.pdf';

    // The Account stands in for the Claim: since 2026-12-03 a Claim can't be inserted in an
    // Apex test in QA (its notification trigger queues chained jobs). Claim access comes from
    // ClaimDocumentController.testReadAccess/testEditAccess.
    @testSetup
    static void setData() {
        Account parent = TestDataFactory.createAccount(false);
        parent.AccountNumber = 'WUS';
        parent.FirstName = 'Doc';
        parent.LastName = 'Rename Test';
        parent.BillingStreet = '100 Test Street';
        parent.BillingCity = 'Chicago';
        parent.BillingState = 'IL';
        parent.BillingPostalCode = '60601';
        parent.Phone = '3125550100';
        insert parent;

        // Salesforce file on the record: Title 'TSOP1', extension pdf
        TestDataFactory.createContentDocument(true, parent.Id);

        // File already moved to S3 for the same record
        insert new V2_AWS3__File__c(
            V2_AWS3__File_Name__c = 'Moved Estimate.pdf',
            V2_AWS3__File_Type__c = 'pdf',
            V2_AWS3__File_URL__c = S3_URL,
            V2_AWS3__File_Version__c = 0,
            V2_AWS3__Related_To__c = parent.Id,
            V2_AWS3__Package_Type__c = 'AwsS3'
        );
    }

    // =========================================================
    // HELPERS
    // =========================================================
    private static Account getParent() {
        return [SELECT Id FROM Account WHERE LastName = 'Rename Test' LIMIT 1];
    }

    private static void giveAccess(Boolean canRead, Boolean canEdit) {
        ClaimDocumentController.testReadAccess = canRead;
        ClaimDocumentController.testEditAccess = canEdit;
    }

    private static ContentVersion getClaimVersion(Id claimId) {
        Id documentId = [
            SELECT ContentDocumentId FROM ContentDocumentLink
            WHERE LinkedEntityId = :claimId LIMIT 1
        ].ContentDocumentId;
        return [
            SELECT Id, Title, FileExtension, Original_File_Name__c
            FROM ContentVersion
            WHERE ContentDocumentId = :documentId AND IsLatest = true
            LIMIT 1
        ];
    }

    private static V2_AWS3__File__c getS3File() {
        return [SELECT Id, V2_AWS3__File_Name__c, V2_AWS3__File_URL__c, Original_File_Name__c FROM V2_AWS3__File__c LIMIT 1];
    }

    private static void assign(Id userId, String permissionSetName) {
        PermissionSet ps = [SELECT Id FROM PermissionSet WHERE Name = :permissionSetName LIMIT 1];
        if ([SELECT COUNT() FROM PermissionSetAssignment WHERE AssigneeId = :userId AND PermissionSetId = :ps.Id] == 0) {
            System.runAs(new User(Id = UserInfo.getUserId())) {
                insert new PermissionSetAssignment(AssigneeId = userId, PermissionSetId = ps.Id);
            }
        }
    }

    /** The running user, with the rename permission set (and Claim access as the record owner). */
    private static User renamer() {
        User me = new User(Id = UserInfo.getUserId());
        assign(me.Id, RENAME_PERMISSION_SET);
        return me;
    }

    private static User standardUser(String alias) {
        Profile standardProfile = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        String unique = UserInfo.getOrganizationId() + String.valueOf(Datetime.now().getTime()) + alias;
        User u = new User(
            ProfileId = standardProfile.Id,
            LastName = 'Rename' + alias,
            Email = alias + unique + '@example.com',
            Username = alias + unique + '@example.com.mib99',
            Alias = alias,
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

    private static String expectError(Id claimId, Id recordId, String newName) {
        try {
            ClaimDocumentController.renameDocument(claimId, recordId, newName);
        } catch (AuraHandledException e) {
            return e.getMessage();
        }
        return null;
    }

    // =========================================================
    // TESTS
    // =========================================================
    @isTest
    static void renamesSalesforceFileAndKeepsOriginalName() {
        Account parent = getParent();
        ContentVersion version = getClaimVersion(parent.Id);
        User me = renamer();
        giveAccess(true, true);

        System.runAs(me) {
            Test.startTest();
            String saved = ClaimDocumentController.renameDocument(parent.Id, version.Id, '  Shop Estimate  ');
            ClaimDocumentController.renameDocument(parent.Id, version.Id, 'Shop Estimate v2.pdf');
            Test.stopTest();
            System.assertEquals('Shop Estimate', saved, 'Name trimmed; Salesforce keeps the extension separately');
        }

        ContentVersion updated = getClaimVersion(parent.Id);
        System.assertEquals('Shop Estimate v2', updated.Title, 'Typed extension is not doubled');
        System.assertEquals('pdf', updated.FileExtension, 'Extension unchanged');
        System.assertEquals('TSOP1.pdf', updated.Original_File_Name__c, 'Original name kept after a second rename');
    }

    @isTest
    static void s3FileCannotBeRenamed() {
        Account parent = getParent();
        V2_AWS3__File__c s3File = getS3File();
        User me = renamer();
        giveAccess(true, true);

        System.runAs(me) {
            System.assertEquals(ClaimDocumentController.ERR_RENAME_S3, expectError(parent.Id, s3File.Id, 'Final Estimate'));
        }

        V2_AWS3__File__c unchanged = getS3File();
        System.assertEquals('Moved Estimate.pdf', unchanged.V2_AWS3__File_Name__c, 'Name in S3 kept');
        System.assertEquals(null, unchanged.Original_File_Name__c);
        System.assertEquals(S3_URL, unchanged.V2_AWS3__File_URL__c);
    }

    @isTest
    static void sameNameChangesNothing() {
        Account parent = getParent();
        ContentVersion version = getClaimVersion(parent.Id);
        User me = renamer();
        giveAccess(true, true);

        System.runAs(me) {
            ClaimDocumentController.renameDocument(parent.Id, version.Id, 'TSOP1.pdf');
        }
        System.assertEquals(null, getClaimVersion(parent.Id).Original_File_Name__c, 'Not counted as a rename');
    }

    @isTest
    static void invalidNamesAreRejected() {
        Account parent = getParent();
        ContentVersion version = getClaimVersion(parent.Id);
        User me = renamer();
        giveAccess(true, true);

        System.runAs(me) {
            System.assertEquals(ClaimDocumentController.ERR_NAME_REQUIRED, expectError(parent.Id, version.Id, '   '));
            System.assertEquals(ClaimDocumentController.ERR_NAME_REQUIRED, expectError(parent.Id, version.Id, '.pdf'));
            for (String bad : new List<String>{ 'a/b', 'a\\b', 'a:b', 'a*b', 'a?b', 'a"b', 'a<b', 'a>b', 'a|b', 'a#b', 'a%b' }) {
                System.assertEquals(ClaimDocumentController.ERR_NAME_BAD_CHARS, expectError(parent.Id, version.Id, bad), bad);
            }
            System.assertEquals(ClaimDocumentController.ERR_NAME_TOO_LONG, expectError(parent.Id, version.Id, 'x'.repeat(252)),
                '252 + ".pdf" is over 255');
            System.assertEquals(null, expectError(parent.Id, version.Id, 'x'.repeat(251)), '251 + ".pdf" fits');
        }
    }

    @isTest
    static void refusedWithoutPermission() {
        Account parent = getParent();
        ContentVersion version = getClaimVersion(parent.Id);
        // A new user without the rename permission set. Not the running (deploy) user: where its
        // permission set group includes Claims Rename Documents (UAT since 2026-12-09), it can rename.
        User other = standardUser('nrn');
        giveAccess(true, true);

        System.runAs(other) {
            Test.startTest();
            System.assertEquals(false, ClaimDocumentController.canRenameDocuments());
            System.assertEquals(ClaimDocumentController.ERR_NO_RENAME, expectError(parent.Id, version.Id, 'New name'));
            Test.stopTest();
        }
        System.assertEquals('TSOP1', getClaimVersion(parent.Id).Title, 'Not renamed');
    }

    @isTest
    static void refusedWithoutClaimEditAccess() {
        Account parent = getParent();
        V2_AWS3__File__c s3File = getS3File();
        User other = standardUser('rnm');
        assign(other.Id, RENAME_PERMISSION_SET);
        giveAccess(true, false);

        System.runAs(other) {
            System.assertEquals(ClaimDocumentController.ERR_NO_CLAIM_ACCESS, expectError(parent.Id, s3File.Id, 'New name'));
        }
        System.assertEquals('Moved Estimate.pdf', getS3File().V2_AWS3__File_Name__c, 'Not renamed');
    }

    @isTest
    static void refusedForFileOnAnotherRecord() {
        Account parent = getParent();
        V2_AWS3__File__c otherFile = new V2_AWS3__File__c(
            V2_AWS3__File_Name__c = 'Other.pdf',
            V2_AWS3__File_Type__c = 'pdf',
            V2_AWS3__Related_To__c = UserInfo.getUserId()
        );
        insert otherFile;
        User me = renamer();
        giveAccess(true, true);

        System.runAs(me) {
            System.assertEquals(ClaimDocumentController.ERR_NOT_ON_CLAIM, expectError(parent.Id, otherFile.Id, 'New name'));
            System.assertEquals(ClaimDocumentController.ERR_NOT_ON_CLAIM, expectError(parent.Id, null, 'New name'));
        }
    }

    @isTest
    static void listShowsRenamePermissionAndOriginalName() {
        Account parent = getParent();
        ContentVersion version = getClaimVersion(parent.Id);
        User me = renamer();
        giveAccess(true, true);

        ClaimDocumentController.DocumentsResult result;
        System.runAs(me) {
            ClaimDocumentController.renameDocument(parent.Id, version.Id, 'Final Estimate');
            Test.startTest();
            result = ClaimDocumentController.getClaimDocuments(parent.Id);
            Test.stopTest();
        }

        System.assert(result.canRename, 'User with the permission set and Claim edit access can rename');
        String original;
        for (ClaimDocumentController.DocumentRow row : result.documents) {
            if (row.source == ClaimDocumentController.SOURCE_SALESFORCE) {
                original = row.originalFileName;
            }
        }
        System.assertEquals('TSOP1.pdf', original, 'Original name returned for the tooltip');
    }

    @isTest
    static void migrationBatchCopiesOriginalName() {
        V2_AWS3__File__c aws = new V2_AWS3__File__c();
        S3FileMigrationBatch.copyDocumentDetails(new ContentVersion(Original_File_Name__c = 'Before rename.pdf'), aws);
        System.assertEquals('Before rename.pdf', aws.Original_File_Name__c, 'Original name carried to the S3 File record');
    }
}