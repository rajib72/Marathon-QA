@IsTest
private class AccountGeocodeQueueableTest {

    private class GeocodeHttpMock implements HttpCalloutMock {
        private Integer statusCode;
        private String body;

        GeocodeHttpMock(Integer statusCode, String body) {
            this.statusCode = statusCode;
            this.body = body;
        }

        public HttpResponse respond(HttpRequest request) {
            HttpResponse res = new HttpResponse();
            res.setStatusCode(statusCode);
            res.setStatus(statusCode == 200 ? 'OK' : 'Server Error');
            res.setHeader('Content-Type', 'application/json');
            res.setBody(body);
            return res;
        }
    }

    @TestSetup
    static void setupLogSettings() {
        QDX_LogSetting__c settings = new QDX_LogSetting__c(
            SetupOwnerId = UserInfo.getOrganizationId(),
            Logging_Level__c = 'ERROR',
            Storage_Level__c = 'ERROR'
        );
        insert settings;
    }

    private static Id getRecordTypeId(String developerName) {
        return Schema.SObjectType.Account
            .getRecordTypeInfosByDeveloperName()
            .get(developerName)
            .getRecordTypeId();
    }

    private static String successGeocodeBody(Decimal lat, Decimal lng) {
        return '{' +
            '"status":"OK",' +
            '"results":[{' +
                '"formatted_address":"100 Main St, Austin, TX 78701, USA",' +
                '"geometry":{"location":{"lat":' + lat + ',"lng":' + lng + '}}' +
            '}]' +
        '}';
    }

    @IsTest
    static void testServiceCenterAndDealerGeocodedAfterInsert() {
        Test.setMock(HttpCalloutMock.class, new GeocodeHttpMock(200, successGeocodeBody(30.2672, -97.7431)));

        Account serviceCenter = new Account(
            Name = 'Test SC Geocode',
            RecordTypeId = getRecordTypeId('Service_Center'),
            BillingStreet = '100 Main St',
            BillingCity = 'Austin',
            BillingState = 'TX',
            BillingPostalCode = '78701'
        );

        Account dealer = new Account(
            Name = 'Test Dealer Geocode',
            RecordTypeId = getRecordTypeId('Dealer'),
            BillingStreet = '200 Congress Ave',
            BillingCity = 'Austin',
            BillingState = 'TX',
            BillingPostalCode = '78701',
            BillingCountry = 'US'
        );

        Test.startTest();
        insert new List<Account>{ serviceCenter, dealer };
        Test.stopTest();

        Map<Id, Account> updated = new Map<Id, Account>([
            SELECT Id, BillingLatitude, BillingLongitude
            FROM Account
            WHERE Id IN :new List<Id>{ serviceCenter.Id, dealer.Id }
        ]);

        System.assertEquals(30.2672, updated.get(serviceCenter.Id).BillingLatitude, 'Service Center latitude should be populated.');
        System.assertEquals(-97.7431, updated.get(serviceCenter.Id).BillingLongitude, 'Service Center longitude should be populated.');
        System.assertEquals(30.2672, updated.get(dealer.Id).BillingLatitude, 'Dealer latitude should be populated.');
        System.assertEquals(-97.7431, updated.get(dealer.Id).BillingLongitude, 'Dealer longitude should be populated.');
    }

    @IsTest
    static void testExistingCoordinatesAndIncompleteAddressSkipped() {
        Test.setMock(HttpCalloutMock.class, new GeocodeHttpMock(500, '{"error":"Should not be called"}'));

        Account alreadyGeocoded = new Account(
            Name = 'Pre-Geocoded SC',
            RecordTypeId = getRecordTypeId('Service_Center'),
            BillingStreet = '500 Elm St',
            BillingCity = 'Dallas',
            BillingState = 'TX',
            BillingPostalCode = '75201',
            BillingLatitude = 32.7767,
            BillingLongitude = -96.7970
        );

        Account incompleteAddress = new Account(
            Name = 'Incomplete Dealer',
            RecordTypeId = getRecordTypeId('Dealer'),
            BillingStreet = '501 Elm St',
            BillingCity = 'Dallas',
            BillingState = 'TX'
        );

        Account otherRecordType = new Account(
            Name = 'Carrier Account',
            RecordTypeId = getRecordTypeId('Insurance_Carrier'),
            BillingStreet = '502 Elm St',
            BillingCity = 'Dallas',
            BillingState = 'TX',
            BillingPostalCode = '75201'
        );

        Test.startTest();
        insert new List<Account>{ alreadyGeocoded, incompleteAddress, otherRecordType };
        AccountTriggerHandler.handleAfterInsert(null);
        AccountTriggerHandler.handleAfterInsert(new List<Account>());
        Test.stopTest();

        Account reloadedPreGeocoded = [
            SELECT BillingLatitude, BillingLongitude
            FROM Account
            WHERE Id = :alreadyGeocoded.Id
        ];
        System.assertEquals(32.7767, reloadedPreGeocoded.BillingLatitude);
        System.assertEquals(-96.7970, reloadedPreGeocoded.BillingLongitude);

        Account reloadedIncomplete = [
            SELECT BillingLatitude, BillingLongitude
            FROM Account
            WHERE Id = :incompleteAddress.Id
        ];
        System.assertEquals(null, reloadedIncomplete.BillingLatitude);
    }

    @IsTest
    static void testBulkDealerLoadChunking() {
        Test.setMock(HttpCalloutMock.class, new GeocodeHttpMock(200, successGeocodeBody(41.8781, -87.6298)));

        Id dealerRtId = getRecordTypeId('Dealer');
        List<Account> dealers = new List<Account>();
        for (Integer i = 0; i < 60; i++) {
            dealers.add(new Account(
                Name = 'Bulk Dealer ' + i,
                RecordTypeId = dealerRtId,
                BillingStreet = (100 + i) + ' State St',
                BillingCity = 'Chicago',
                BillingState = 'IL',
                BillingPostalCode = '60601'
            ));
        }
        insert dealers;

        List<Id> dealerIds = new List<Id>();
        for (Account acc : dealers) {
            dealerIds.add(acc.Id);
        }

        Test.startTest();
        System.enqueueJob(new AccountGeocodeQueueable(dealerIds));
        Test.stopTest();

        Integer geocodedAfterFirstChunk = [
            SELECT COUNT()
            FROM Account
            WHERE Id IN :dealerIds
            AND BillingLatitude != null
            AND BillingLongitude != null
        ];
        System.assertEquals(
            AccountGeocodeQueueable.MAX_ACCOUNTS_PER_RUN,
            geocodedAfterFirstChunk,
            'First queueable execution should geocode MAX_ACCOUNTS_PER_RUN records.'
        );
    }

    @IsTest
    static void testGeocodeFailureDoesNotBlockSaveAndLogsError() {
        Test.setMock(HttpCalloutMock.class, new GeocodeHttpMock(500, '{"error":"API down"}'));

        Account dealer = new Account(
            Name = 'Failed Geocode Dealer',
            RecordTypeId = getRecordTypeId('Dealer'),
            BillingStreet = '999 Broken Rd',
            BillingCity = 'Austin',
            BillingState = 'TX',
            BillingPostalCode = '78701'
        );

        Test.startTest();
        insert dealer;
        Test.stopTest();
        Test.getEventBus().deliver();

        Account reloaded = [
            SELECT Id, BillingLatitude, BillingLongitude
            FROM Account
            WHERE Id = :dealer.Id
        ];
        System.assertEquals(null, reloaded.BillingLatitude, 'Failed geocode should leave latitude null for retry.');
        System.assertEquals(null, reloaded.BillingLongitude, 'Failed geocode should leave longitude null for retry.');

        List<QDX_Log__c> logs = [
            SELECT Id, QDX_Message__c, QDX_Context__c
            FROM QDX_Log__c
            WHERE QDX_Context__c = :String.valueOf(dealer.Id)
        ];
        System.assert(!logs.isEmpty(), 'Failure should be logged in QDX_Log__c for later retry.');
    }

    @IsTest
    static void testMissingApiKeyAndEdgeCases() {
        Account dealer = new Account(
            Name = 'Missing Key Dealer',
            RecordTypeId = getRecordTypeId('Dealer'),
            BillingStreet = '123 Keyless Way',
            BillingCity = 'Austin',
            BillingState = 'TX',
            BillingPostalCode = '78701'
        );
        insert dealer;

        Test.startTest();
        AccountGeocodeQueueable.testApiKeyOverride = '';
        AccountGeocodeQueueable.processBatch(new List<Id>{ dealer.Id });
        AccountGeocodeQueueable.testApiKeyOverride = null;

        AccountGeocodeQueueable emptyQ = new AccountGeocodeQueueable(null);
        emptyQ.execute(null);
        AccountGeocodeQueueable.processBatch(null);
        Test.stopTest();
        Test.getEventBus().deliver();

        List<QDX_Log__c> logs = [
            SELECT Id, QDX_Message__c
            FROM QDX_Log__c
            WHERE QDX_Context__c = :String.valueOf(dealer.Id)
        ];
        System.assert(!logs.isEmpty(), 'Missing API key should log failure to QDX_Log__c.');
    }
}
