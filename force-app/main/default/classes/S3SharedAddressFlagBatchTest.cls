/**
 * MIB-108: tests for S3SharedAddressFlagBatch.
 */
@isTest
private class S3SharedAddressFlagBatchTest {

    static V2_AWS3__File__c s3File(String url) {
        return new V2_AWS3__File__c(
            V2_AWS3__File_Name__c = 'test.pdf',
            V2_AWS3__File_Type__c = 'pdf',
            V2_AWS3__File_URL__c = url,
            V2_AWS3__File_Version__c = 0,
            V2_AWS3__Related_To__c = '0YT000000000001',
            V2_AWS3__Package_Type__c = 'AwsS3'
        );
    }

    @isTest
    static void flagsOnlyRecordsThatShareAnAddress() {
        insert new List<V2_AWS3__File__c>{
            s3File('https://bucket/Claim/C1/photo.jpg'),
            s3File('https://bucket/Claim/C1/photo.jpg'),
            s3File('https://bucket/Claim/C1/photo.jpg'),
            s3File('https://bucket/Claim/C1/estimate.pdf'),
            s3File('https://bucket/Claim/C2/photo.jpg')
        };

        Test.startTest();
        Database.executeBatch(new S3SharedAddressFlagBatch(), 2000);
        Test.stopTest();

        System.assertEquals(3, [SELECT COUNT() FROM V2_AWS3__File__c WHERE Content_May_Have_Been_Replaced__c = true],
            'The three records on the shared address are flagged');
        System.assertEquals(0, [SELECT COUNT() FROM V2_AWS3__File__c WHERE Content_May_Have_Been_Replaced__c = true
            AND V2_AWS3__File_URL__c != 'https://bucket/Claim/C1/photo.jpg'], 'Records with their own address are not flagged');
    }

    @isTest
    static void flagsAcrossChunkBoundaries() {
        insert new List<V2_AWS3__File__c>{
            s3File('https://bucket/Claim/C9/a.pdf'),
            s3File('https://bucket/Claim/C9/a.pdf')
        };
        List<V2_AWS3__File__c> rows = [
            SELECT Id, V2_AWS3__File_URL__c, Content_May_Have_Been_Replaced__c
            FROM V2_AWS3__File__c ORDER BY V2_AWS3__File_URL__c, CreatedDate
        ];

        S3SharedAddressFlagBatch job = new S3SharedAddressFlagBatch();
        Test.startTest();
        job.execute(null, new List<V2_AWS3__File__c>{ rows[0] });
        job.execute(null, new List<V2_AWS3__File__c>{ rows[1] });
        Test.stopTest();

        System.assertEquals(2, [SELECT COUNT() FROM V2_AWS3__File__c WHERE Content_May_Have_Been_Replaced__c = true],
            'Both records flagged even when they arrive in different chunks');
        System.assertEquals(2, job.flaggedCount);
    }
}