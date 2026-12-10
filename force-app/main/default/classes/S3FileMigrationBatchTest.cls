/*******************************************************************************************
* @File Name          : S3FileMigrationBatchTest.cls
* @Author             : Abhishek Jain
* @Description        : Test Class used to test or cover S3FileMigrationBatch class.
* Change History:
*
* DATE         AUTHOR                      Change Description
* ----------   --------------------        ---------------------------------------------
* 05/09/2025   Abhishek Jain               MRT-628 Test Class used to test or cover
*                                           S3FileMigrationBatch class.
* 11/04/2026   (developer)                 MRT3-46 Test that Document Tags and Description
*                                           are copied to the V2_AWS3__File__c record.
* 12/07/2026   (developer)                 MIB-108 Notes skipped, one file per batch, large
*                                           files left in Salesforce, unique keys,
*                                           Content-Type by extension, file linked to two
*                                           records, failed upload recorded.
* 12/09/2026   (developer)                 MIB-108 Run limited to given records; base URL
*                                           read once; S3 names follow the original pattern
*                                           with a number when taken; one copy per record;
*                                           Too Many Records.
******************************************************************************************/
@isTest
private class S3FileMigrationBatchTest {

    // =========================================================
    // MOCK S3: uploads (PUT) get the settable status code and are kept in
    // "requests"; HEAD answers 200 for names already uploaded or listed in
    // "alreadyInS3", 404 otherwise
    // =========================================================
    class MockS3 implements HttpCalloutMock {
        Integer statusCode;
        MockS3(Integer statusCode) {
            this.statusCode = statusCode;
        }
        public HTTPResponse respond(HTTPRequest req) {
            HttpResponse res = new HttpResponse();
            String key = req.getEndpoint().substringAfter('callout:AmazonS3FileMigration/');
            if (req.getMethod() == 'HEAD') {
                res.setStatusCode(uploadedKeys.contains(key) || alreadyInS3.contains(key) ? 200 : 404);
                return res;
            }
            requests.add(req);
            if (statusCode == 200) {
                uploadedKeys.add(key);
            }
            res.setBody(statusCode == 200 ? '' : 'AccessDenied');
            res.setStatusCode(statusCode);
            return res;
        }
    }

    static List<HttpRequest> requests = new List<HttpRequest>();
    static Set<String> uploadedKeys = new Set<String>();
    static Set<String> alreadyInS3 = new Set<String>();  // URL-encoded S3 names

    // =========================================================
    // TEST SETUP
    // All DML is done here, so nothing is pending when the batch
    // makes its S3 callout.
    // =========================================================
    @testSetup
    static void setData() {
        Account testRecord = TestDataFactory.createAccount(false);
        // WUS keeps this test out of the Sold Contract required-fields validation
        testRecord.AccountNumber = 'WUS';
        testRecord.FirstName = 'S3';
        testRecord.LastName = 'Migration Test';
        testRecord.BillingStreet = '100 Test Street';
        testRecord.BillingCity = 'Chicago';
        testRecord.BillingState = 'IL';
        testRecord.BillingPostalCode = '60601';
        testRecord.Phone = '3125550100';
        insert testRecord;

        InsurancePolicy policyA = newPolicy(testRecord.Id, 'S3TEST-A');
        InsurancePolicy policyB = newPolicy(testRecord.Id, 'S3TEST-B');
        insert new List<InsurancePolicy>{ policyA, policyB };

        List<ContentVersion> versions = new List<ContentVersion>{
            newVersion('Estimate Final.v2.pdf', 'Estimate Final.v2.pdf', policyA.Id),
            newVersion('Photo', 'Photo.jpg', policyA.Id),
            newVersion('Photo', 'Photo.jpg', policyA.Id),
            newVersion('Shared Doc', 'Shared Doc.pdf', policyA.Id)
        };
        insert versions;

        // MRT3-46: tag the first file
        ContentVersion tagged = versions[0];
        tagged.Document_Tags__c = 'Estimate;CarFax';
        tagged.Description = 'MRT3-46 test description';
        update tagged;

        // Link the shared file to the second contract too
        Id sharedDocId = [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :versions[3].Id].ContentDocumentId;
        insert new ContentDocumentLink(ContentDocumentId = sharedDocId, LinkedEntityId = policyB.Id, ShareType = 'V');

        // A Note on the first contract (must never be moved)
        ContentNote note = new ContentNote(Title = 'Call note', Content = Blob.valueOf('Customer called'));
        insert note;
        insert new ContentDocumentLink(ContentDocumentId = note.Id, LinkedEntityId = policyA.Id, ShareType = 'V');
    }

    static InsurancePolicy newPolicy(Id accountId, String name) {
        InsurancePolicy policy = TestDataFactory.createInsurancePolicy(false, accountId);
        policy.Name = name;
        policy.Client__c = accountId;
        policy.NameInsuredId = accountId;
        policy.SaleDate = System.now();
        policy.Sale_Date__c = Date.today();
        return policy;
    }

    static ContentVersion newVersion(String title, String path, Id recordId) {
        return new ContentVersion(
            Title = title,
            PathOnClient = path,
            VersionData = Blob.valueOf('Test content for ' + title),
            FirstPublishLocationId = recordId
        );
    }

    // Contract links of the files with this title (the owner's own link is left out)
    static List<ContentDocumentLink> linksFor(String title) {
        Set<Id> docIds = new Set<Id>();
        for (ContentVersion v : [SELECT ContentDocumentId FROM ContentVersion WHERE Title = :title AND IsLatest = true]) {
            docIds.add(v.ContentDocumentId);
        }
        return [
            SELECT ContentDocumentId, LinkedEntityId, LinkedEntity.Type, LinkedEntity.Name
            FROM ContentDocumentLink
            WHERE ContentDocumentId IN :docIds AND LinkedEntity.Type = 'InsurancePolicy'
        ];
    }

    static void run(List<ContentDocumentLink> scope) {
        new S3FileMigrationBatch().execute((Database.BatchableContext) null, scope);
    }

    // =========================================================
    // SCHEDULER: still schedules; batch size is 1
    // =========================================================
    static testMethod void testScheduler() {
        Test.setMock(HttpCalloutMock.class, new MockS3(200));
        Test.startTest();
        System.schedule('Test S3 Scheduler', '0 0 12 * * ?', new S3FileMigrationBatch());
        Test.stopTest();

        CronTrigger ct = [SELECT Id, CronJobDetail.Name FROM CronTrigger WHERE CronJobDetail.Name = 'Test S3 Scheduler' LIMIT 1];
        System.assertEquals('Test S3 Scheduler', ct.CronJobDetail.Name);
        System.assertEquals(1, S3FileMigrationBatch.BATCH_SIZE, 'One file per batch (heap fix)');
    }

    // =========================================================
    // LIMITED RUN (MIB-108): only the files on the given records
    // =========================================================
    static testMethod void testOnlyGivenRecords() {
        InsurancePolicy policyB = [SELECT Id FROM InsurancePolicy WHERE Name = 'S3TEST-B' LIMIT 1];

        Database.QueryLocator limited = new S3FileMigrationBatch(new Set<Id>{ policyB.Id }).start(null);
        Integer limitedCount = 0;
        Database.QueryLocatorIterator it = limited.iterator();
        while (it.hasNext()) {
            ContentDocumentLink link = (ContentDocumentLink) it.next();
            System.assertEquals(policyB.Id, link.LinkedEntityId, 'Only links to the given record');
            limitedCount++;
        }
        System.assertEquals(1, limitedCount, 'Contract B has only the shared file');

        Integer allCount = 0;
        Database.QueryLocatorIterator allIt = new S3FileMigrationBatch(new Set<Id>()).start(null).iterator();
        while (allIt.hasNext()) {
            allIt.next();
            allCount++;
        }
        System.assertEquals(5, allCount, 'An empty list means every file (4 on contract A, 1 on B; the Note is left out)');
    }

    // =========================================================
    // BASE URL: looked up once per transaction (MIB-108)
    // =========================================================
    static testMethod void testBaseUrlReadOnce() {
        S3FileMigrationBatch.baseUrl();
        Integer afterFirst = Limits.getQueries();
        for (Integer i = 0; i < 5; i++) {
            S3FileMigrationBatch.baseUrl();
        }
        System.assertEquals(afterFirst, Limits.getQueries(), 'No query after the first lookup');
    }

    // =========================================================
    // MOVE A FILE: tags copied, readable name kept, unique key,
    // Content-Type from the extension, Salesforce file deleted
    // =========================================================
    static testMethod void testMovesFileAndCopiesDocumentTags() {
        Test.setMock(HttpCalloutMock.class, new MockS3(200));
        List<ContentDocumentLink> scope = linksFor('Estimate Final.v2.pdf');
        Id docId = scope[0].ContentDocumentId;

        Test.startTest();
        run(scope);
        Test.stopTest();

        System.assertEquals(1, requests.size(), 'One upload');
        System.assertEquals('application/pdf', requests[0].getHeader('Content-Type'), 'Content-Type from the extension');
        System.assert(requests[0].getEndpoint().endsWith('/InsurancePolicy/S3TEST-A/Estimate%20Finalv2.pdf'),
            'Original name pattern in the contract folder: ' + requests[0].getEndpoint());

        List<V2_AWS3__File__c> s3Files = [
            SELECT V2_AWS3__File_Name__c, V2_AWS3__File_URL__c, V2_AWS3__File_Type__c, Document_Tags__c, Document_Description__c
            FROM V2_AWS3__File__c
        ];
        System.assertEquals(1, s3Files.size(), 'One S3 file record');
        System.assertEquals('Estimate Finalv2.pdf', s3Files[0].V2_AWS3__File_Name__c, 'File Name = name in S3');
        System.assert(s3Files[0].V2_AWS3__File_URL__c.endsWith('/InsurancePolicy/S3TEST-A/Estimate Finalv2.pdf'),
            'URL ends with the folder and File Name: ' + s3Files[0].V2_AWS3__File_URL__c);
        System.assertEquals('pdf', s3Files[0].V2_AWS3__File_Type__c);
        System.assert(s3Files[0].Document_Tags__c.contains('Estimate'), 'Estimate tag copied');
        System.assert(s3Files[0].Document_Tags__c.contains('CarFax'), 'CarFax tag copied');
        System.assertEquals('MRT3-46 test description', s3Files[0].Document_Description__c, 'Description copied');
        System.assertEquals(0, [SELECT COUNT() FROM ContentDocument WHERE Id = :docId], 'Salesforce file deleted after the move');
    }

    // =========================================================
    // SAME-NAME FILES: second one gets "(2)", no overwrite
    // =========================================================
    static testMethod void testSameNameFilesGetUniqueKeys() {
        Test.setMock(HttpCalloutMock.class, new MockS3(200));
        List<ContentDocumentLink> scope = linksFor('Photo');
        System.assertEquals(2, scope.size(), 'Two files named Photo');

        Test.startTest();
        run(scope);
        Test.stopTest();

        System.assertEquals(2, requests.size(), 'Two uploads');
        System.assertNotEquals(requests[0].getEndpoint(), requests[1].getEndpoint(), 'Same-name files get different keys');
        System.assertEquals('image/jpeg', requests[0].getHeader('Content-Type'));
        Set<String> names = new Set<String>();
        for (V2_AWS3__File__c f : [SELECT V2_AWS3__File_Name__c FROM V2_AWS3__File__c]) {
            names.add(f.V2_AWS3__File_Name__c);
        }
        System.assertEquals(new Set<String>{ 'Photo.jpg', 'Photo (2).jpg' }, names, 'Number added to the second one');
    }

    // =========================================================
    // NAME ALREADY IN S3 (for example from an earlier move): next number
    // =========================================================
    static testMethod void testNameAlreadyInS3GetsNextNumber() {
        Test.setMock(HttpCalloutMock.class, new MockS3(200));
        alreadyInS3.add('InsurancePolicy/S3TEST-A/Photo.jpg');
        alreadyInS3.add('InsurancePolicy/S3TEST-A/Photo%20%282%29.jpg');
        List<ContentDocumentLink> scope = linksFor('Photo');

        Test.startTest();
        run(scope);
        Test.stopTest();

        Set<String> names = new Set<String>();
        for (V2_AWS3__File__c f : [SELECT V2_AWS3__File_Name__c FROM V2_AWS3__File__c]) {
            names.add(f.V2_AWS3__File_Name__c);
        }
        System.assertEquals(new Set<String>{ 'Photo (3).jpg', 'Photo (4).jpg' }, names, 'Names in S3 are never overwritten');
    }

    // =========================================================
    // FILE ON TWO RECORDS: a copy in each record's folder
    // =========================================================
    static testMethod void testFileLinkedToTwoRecords() {
        Test.setMock(HttpCalloutMock.class, new MockS3(200));
        List<ContentDocumentLink> scope = linksFor('Shared Doc');
        System.assertEquals(2, scope.size(), 'Shared file is on two contracts');
        Id docId = scope[0].ContentDocumentId;

        Test.startTest();
        run(scope);
        Test.stopTest();

        System.assertEquals(2, requests.size(), 'One upload per contract folder');
        Set<String> relatedTo = new Set<String>();
        Set<String> folders = new Set<String>();
        for (V2_AWS3__File__c f : [SELECT V2_AWS3__Related_To__c, V2_AWS3__File_URL__c FROM V2_AWS3__File__c]) {
            relatedTo.add(f.V2_AWS3__Related_To__c);
            folders.add(f.V2_AWS3__File_URL__c.substringBeforeLast('/').substringAfterLast('/'));
        }
        System.assertEquals(2, relatedTo.size(), 'One S3 file record per linked contract');
        System.assertEquals(new Set<String>{ 'S3TEST-A', 'S3TEST-B' }, folders, 'Each record points at its own folder');
        System.assertEquals(0, [SELECT COUNT() FROM ContentDocument WHERE Id = :docId], 'Deleted after both records saved');
    }

    // =========================================================
    // TOO LARGE: not loaded, not sent, marked, left in Salesforce
    // =========================================================
    static testMethod void testTooLargeFileStaysInSalesforce() {
        Test.setMock(HttpCalloutMock.class, new MockS3(200));
        S3FileMigrationBatch.maxFileSizeMbOverride = 0.000001;
        List<ContentDocumentLink> scope = linksFor('Estimate Final.v2.pdf');
        Id docId = scope[0].ContentDocumentId;

        Test.startTest();
        run(scope);
        Test.stopTest();

        System.assertEquals(0, requests.size(), 'Nothing sent');
        ContentVersion v = [SELECT S3_Migration_Status__c, S3_Migration_Error__c FROM ContentVersion WHERE ContentDocumentId = :docId AND IsLatest = true];
        System.assertEquals(S3FileMigrationBatch.STATUS_TOO_LARGE, v.S3_Migration_Status__c);
        System.assert(v.S3_Migration_Error__c.contains('InsurancePolicy'), 'Records what the file is linked to');
        System.assertEquals(1, [SELECT COUNT() FROM ContentDocument WHERE Id = :docId], 'File kept');
        System.assertEquals(0, [SELECT COUNT() FROM V2_AWS3__File__c], 'No S3 file record');
    }

    // =========================================================
    // TOO MANY RECORDS: not sent, marked, left in Salesforce
    // =========================================================
    static testMethod void testFileOnTooManyRecordsStaysInSalesforce() {
        Test.setMock(HttpCalloutMock.class, new MockS3(200));
        S3FileMigrationBatch.maxRecordsPerFile = 1;
        List<ContentDocumentLink> scope = linksFor('Shared Doc');
        Id docId = scope[0].ContentDocumentId;

        Test.startTest();
        run(scope);
        Test.stopTest();

        System.assertEquals(0, requests.size(), 'Nothing sent');
        ContentVersion v = [SELECT S3_Migration_Status__c, S3_Migration_Error__c FROM ContentVersion WHERE ContentDocumentId = :docId AND IsLatest = true];
        System.assertEquals(S3FileMigrationBatch.STATUS_TOO_MANY_RECORDS, v.S3_Migration_Status__c);
        System.assertEquals(1, [SELECT COUNT() FROM ContentDocument WHERE Id = :docId], 'File kept');
        System.assertEquals(0, [SELECT COUNT() FROM V2_AWS3__File__c], 'No S3 file record');
    }

    // =========================================================
    // FAILED UPLOAD: recorded on the file, file kept
    // =========================================================
    static testMethod void testFailedUploadIsRecorded() {
        Test.setMock(HttpCalloutMock.class, new MockS3(500));
        List<ContentDocumentLink> scope = linksFor('Estimate Final.v2.pdf');
        Id docId = scope[0].ContentDocumentId;

        Test.startTest();
        run(scope);
        Test.stopTest();

        ContentVersion v = [SELECT S3_Migration_Status__c, S3_Migration_Error__c FROM ContentVersion WHERE ContentDocumentId = :docId AND IsLatest = true];
        System.assertEquals(S3FileMigrationBatch.STATUS_FAILED, v.S3_Migration_Status__c);
        System.assert(v.S3_Migration_Error__c.contains('500'), 'Error recorded: ' + v.S3_Migration_Error__c);
        System.assertEquals(1, [SELECT COUNT() FROM ContentDocument WHERE Id = :docId], 'File kept');
        System.assertEquals(0, [SELECT COUNT() FROM V2_AWS3__File__c], 'No S3 file record');
    }

    // =========================================================
    // NOTES: never moved
    // =========================================================
    static testMethod void testNotesAreSkipped() {
        Test.setMock(HttpCalloutMock.class, new MockS3(200));
        ContentNote note = [SELECT Id FROM ContentNote WHERE Title = 'Call note' LIMIT 1];
        List<ContentDocumentLink> scope = [
            SELECT ContentDocumentId, LinkedEntityId, LinkedEntity.Type, LinkedEntity.Name
            FROM ContentDocumentLink
            WHERE ContentDocumentId = :note.Id AND LinkedEntity.Type = 'InsurancePolicy'
        ];

        Test.startTest();
        run(scope);
        Test.stopTest();

        System.assertEquals(0, requests.size(), 'Notes are not uploaded');
        System.assertEquals(1, [SELECT COUNT() FROM ContentDocument WHERE Id = :note.Id], 'Note kept');
    }

    // =========================================================
    // NAMES AND TYPES
    // =========================================================
    static testMethod void testCleanFileNames() {
        System.assertEquals('Estimate Finalv2', S3FileMigrationBatch.cleanFileName('Estimate Final.v2.pdf', 'pdf'), 'Extension and dots removed, as before');
        System.assertEquals('Claim 1234 - Photo (1)', S3FileMigrationBatch.cleanFileName('Claim #1234 / Photo (1)', 'jpg'), '# removed, / becomes -');
        System.assertEquals('file', S3FileMigrationBatch.cleanFileName('###', 'pdf'), 'Nothing usable left');
        System.assertEquals('file', S3FileMigrationBatch.cleanFileName(null, null));
        System.assertEquals('reportPDF copy', S3FileMigrationBatch.cleanFileName('report.PDF copy.pdf', 'pdf'));
    }

    static testMethod void testContentTypes() {
        System.assertEquals('application/pdf', S3FileMigrationBatch.contentTypeFor('PDF'));
        System.assertEquals('image/jpeg', S3FileMigrationBatch.contentTypeFor('jpeg'));
        System.assertEquals('image/png', S3FileMigrationBatch.contentTypeFor('png'));
        System.assertEquals('image/bmp', S3FileMigrationBatch.contentTypeFor('bmp'));
        System.assertEquals('video/mp4', S3FileMigrationBatch.contentTypeFor('mp4'));
        System.assertEquals('video/quicktime', S3FileMigrationBatch.contentTypeFor('mov'));
        System.assertEquals('application/zip', S3FileMigrationBatch.contentTypeFor('zip'));
        System.assertEquals('application/vnd.ms-outlook', S3FileMigrationBatch.contentTypeFor('msg'));
        System.assertEquals('application/octet-stream', S3FileMigrationBatch.contentTypeFor('xyz'));
        System.assertEquals('application/octet-stream', S3FileMigrationBatch.contentTypeFor(null));
    }

    static testMethod void testKeyFitsTheS3FileRecord() {
        String base = 'https://example-bucket.s3.amazonaws.com';
        String key = S3FileMigrationBatch.buildS3Key('Claim/CLM-0001', 'x'.repeat(400), 'pdf', '(2)', base);
        String url = base + '/' + key;
        System.assert(url.length() <= 255, 'URL fits the 255-character field: ' + url.length());
        System.assert(key.startsWith('Claim/CLM-0001/x'), key);
        System.assert(key.endsWith('x (2).pdf'), 'Number and extension kept after shortening: ' + key);

        System.assertEquals('InsurancePolicy/MB 100/a.jpg',
            S3FileMigrationBatch.buildS3Key('InsurancePolicy/MB 100', 'a', 'jpg', null, base));
        System.assertEquals('InsurancePolicy/MB%20100/a%20%282%29.jpg',
            S3FileMigrationBatch.encodeKey('InsurancePolicy/MB 100/a (2).jpg'), 'Each part encoded, space as %20');
        System.assertEquals('a (2).jpg', S3FileMigrationBatch.fileNameOf('InsurancePolicy/MB 100/a (2).jpg'));
    }

    // =========================================================
    // MRT3-46: COPY HELPER IS NULL-SAFE
    // =========================================================
    static testMethod void testCopyDocumentDetailsNullSafe() {
        V2_AWS3__File__c aws = new V2_AWS3__File__c();
        S3FileMigrationBatch.copyDocumentDetails(null, aws);
        S3FileMigrationBatch.copyDocumentDetails(new ContentVersion(), null);
        System.assertEquals(null, aws.Document_Tags__c, 'Nothing copied when there is no ContentVersion');
    }
}