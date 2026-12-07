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
******************************************************************************************/
@isTest
private class S3FileMigrationBatchTest {
    
    
    // =========================================================
    // MOCK HTTP RESPONSE
    // =========================================================
    class MockHttpResponseGenerator
        implements HttpCalloutMock {
        
        public HTTPResponse respond(
            HTTPRequest req
        ) {
            
            HttpResponse res =
                new HttpResponse();
            
            res.setHeader(
                'Content-Type',
                'application/json'
            );
            
            res.setBody(
                '{"message":"File uploaded"}'
            );
            
            res.setStatusCode(200);
            
            return res;
        }
    }
    
    
    // =========================================================
    // TEST SETUP
    // =========================================================
    @testSetup
    static void SetData() {
        
        
        // =====================================================
        // CUSTOMER / CLIENT ACCOUNT
        //
        // IMPORTANT:
        // Do not allow TestDataFactory to insert immediately.
        // We need to make the Account validation-safe first.
        // =====================================================
        Account testRecord =
            TestDataFactory.createAccount(
                false
            );
        
        
        /*
         * WUS prevents this unrelated S3 migration test from
         * entering the general Sold Contract required-fields
         * validation.
         */
        testRecord.AccountNumber =
            'WUS';
        
        
        testRecord.FirstName =
            'S3';
        
        testRecord.LastName =
            'Migration Test';
        
        
        testRecord.BillingStreet =
            '100 Test Street';
        
        testRecord.BillingCity =
            'Chicago';
        
        testRecord.BillingState =
            'IL';
        
        testRecord.BillingPostalCode =
            '60601';
        
        testRecord.Phone =
            '3125550100';
        
        
        insert testRecord;
        
        
        // =====================================================
        // INSURANCE POLICY
        //
        // IMPORTANT:
        // false prevents createInsurancePolicy() from inserting
        // the incomplete Contract immediately.
        // =====================================================
        InsurancePolicy policy =
            TestDataFactory.createInsurancePolicy(
                false,
                testRecord.Id
            );
        
        
        // =====================================================
        // EXPLICIT ACCOUNT RELATIONSHIPS
        // =====================================================
        policy.Client__c =
            testRecord.Id;
        
        policy.NameInsuredId =
            testRecord.Id;
        
        
        // =====================================================
        // SALE DATE
        // =====================================================
        policy.SaleDate =
            System.now();
        
        policy.Sale_Date__c =
            Date.today();
        
        
        // =====================================================
        // INSERT POLICY
        //
        // The remaining Policy fields come from
        // TestDataFactory.createInsurancePolicy().
        // =====================================================
        insert policy;
        
        
        // =====================================================
        // CONTENT DOCUMENT / CONTENT VERSION
        // =====================================================
        ContentDocumentLink link =
            TestDataFactory.createContentDocument(
                true,
                policy.Id
            );
        
        
        // =====================================================
        // MRT3-46: TAG THE FILE
        // Done in setup (not in the test method) so no DML is
        // pending when the batch makes its S3 callout.
        // =====================================================
        ContentVersion version = [
            SELECT Id
            FROM ContentVersion
            WHERE ContentDocumentId = :link.ContentDocumentId
            AND IsLatest = true
            LIMIT 1
        ];
        
        version.Document_Tags__c =
            'Estimate;CarFax';
        
        version.Description =
            'MRT3-46 test description';
        
        update version;
    }
    
    
    // =========================================================
    // TEST SCHEDULER
    // =========================================================
    static testMethod void testScheduler() {
        
        
        // Mock S3 callout
        Test.setMock(
            HttpCalloutMock.class,
            new MockHttpResponseGenerator()
        );
        
        
        Test.startTest();
        
        
        String cronExp =
            '0 0 12 * * ?';
        
        
        System.schedule(
            'Test S3 Scheduler',
            cronExp,
            new S3FileMigrationBatch()
        );
        
        
        Test.stopTest();
        
        
        // =====================================================
        // VALIDATE SCHEDULED JOB
        // =====================================================
        CronTrigger ct = [
            SELECT
                Id,
                CronJobDetail.Name
            FROM CronTrigger
            WHERE CronJobDetail.Name =
                'Test S3 Scheduler'
            LIMIT 1
        ];
        
        
        System.assertEquals(
            'Test S3 Scheduler',
            ct.CronJobDetail.Name
        );
    }
    
    
    // =========================================================
    // MRT3-46: EXECUTE COPIES TAGS AND DESCRIPTION
    //
    // Calls execute() directly with a scope filtered by
    // LinkedEntityId, so the test does not depend on the running
    // user being able to run the unfiltered start() query.
    // =========================================================
    static testMethod void testExecuteCopiesDocumentTags() {
        
        
        Test.setMock(
            HttpCalloutMock.class,
            new MockHttpResponseGenerator()
        );
        
        
        InsurancePolicy policy = [
            SELECT Id
            FROM InsurancePolicy
            LIMIT 1
        ];
        
        
        List<ContentDocumentLink> scope = [
            SELECT
                ContentDocumentId,
                LinkedEntityId,
                LinkedEntity.Type,
                LinkedEntity.Name
            FROM ContentDocumentLink
            WHERE LinkedEntityId = :policy.Id
        ];
        
        
        Test.startTest();
        
        
        new S3FileMigrationBatch().execute(
            (Database.BatchableContext) null,
            scope
        );
        
        
        Test.stopTest();
        
        
        // =====================================================
        // VALIDATE S3 FILE RECORD
        // =====================================================
        String policyId = String.valueOf(policy.Id);
        List<V2_AWS3__File__c> s3Files = [
            SELECT
                Id,
                Document_Tags__c,
                Document_Description__c
            FROM V2_AWS3__File__c
            WHERE V2_AWS3__Related_To__c = :policyId
        ];
        
        
        System.assertEquals(
            1,
            s3Files.size(),
            'One S3 file record should be created'
        );
        
        System.assert(
            s3Files[0].Document_Tags__c.contains('Estimate'),
            'Estimate tag should be copied'
        );
        
        System.assert(
            s3Files[0].Document_Tags__c.contains('CarFax'),
            'CarFax tag should be copied'
        );
        
        System.assertEquals(
            'MRT3-46 test description',
            s3Files[0].Document_Description__c,
            'Description should be copied'
        );
        
        
        // The Salesforce file is removed once it is in S3
        System.assertEquals(
            0,
            [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :policy.Id],
            'Salesforce file should be deleted after the move'
        );
    }
    
    
    // =========================================================
    // MRT3-46: COPY HELPER IS NULL-SAFE
    // =========================================================
    static testMethod void testCopyDocumentDetailsNullSafe() {
        
        
        V2_AWS3__File__c aws =
            new V2_AWS3__File__c();
        
        
        S3FileMigrationBatch.copyDocumentDetails(
            null,
            aws
        );
        
        S3FileMigrationBatch.copyDocumentDetails(
            new ContentVersion(),
            null
        );
        
        
        System.assertEquals(
            null,
            aws.Document_Tags__c,
            'Nothing copied when there is no ContentVersion'
        );
    }
}