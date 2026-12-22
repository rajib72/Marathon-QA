/**
 * @description
 * Unit tests for GoogleMapsController.
 *
 * Covers:
 * - Successful Google Geocode callout
 * - Failed Google Geocode callout
 * - Successful Nearby Places callout
 * - Failed Nearby Places callout
 * - Successful Service Center Account creation
 * - Claim Repair Shop update
 * - Empty Service Center payload
 * - Invalid payload / exception handling
 *
 * Design Note:
 * These tests intentionally do NOT create an InsurancePolicy for
 * insertAccount() tests because GoogleMapsController does not require one.
 *
 * This prevents unrelated Claim eligibility validation rules from making
 * the unit test environment-dependent during CI/CD deployments.
 */
@IsTest
public class GoogleMapsControllerTest {

    /* =========================================================
       TEST DATA HELPER
       ========================================================= */

    /**
     * Creates the minimum Claim required by GoogleMapsController.
     *
     * No InsurancePolicy is deliberately assigned because the controller
     * under test does not depend on one.
     */
    private static Claim createTestClaim() {

        Claim claimRec = new Claim();

        claimRec.Name =
            'Google Maps Test Claim';

        claimRec.ReportDate =
            System.now();

        insert claimRec;

        return claimRec;
    }


    /* =========================================================
       GENERIC HTTP MOCK
       ========================================================= */

    private class GoogleMapsMock
        implements HttpCalloutMock {

        private Integer statusCode;
        private String responseBody;
        private String statusText;


        GoogleMapsMock(
            Integer statusCode,
            String responseBody
        ) {

            this.statusCode =
                statusCode;

            this.responseBody =
                responseBody;

            this.statusText =
                statusCode == 200
                ? 'OK'
                : 'Internal Server Error';
        }


        public HttpResponse respond(
            HttpRequest request
        ) {

            HttpResponse response =
                new HttpResponse();

            response.setHeader(
                'Content-Type',
                'application/json'
            );

            response.setStatusCode(
                statusCode
            );

            response.setStatus(
                statusText
            );

            response.setBody(
                responseBody
            );

            return response;
        }
    }


    /* =========================================================
       GEOCODE - SUCCESS
       ========================================================= */

    @IsTest
    static void testGetGeocodeDataSuccess() {

        String mockResponse =
            '{' +
                '"results":[' +
                    '{' +
                        '"formatted_address":"Melbourne, Australia",' +
                        '"geometry":{' +
                            '"location":{' +
                                '"lat":-37.8136,' +
                                '"lng":144.9631' +
                            '}' +
                        '}' +
                    '}' +
                '],' +
                '"status":"OK"' +
            '}';


        Test.setMock(
            HttpCalloutMock.class,
            new GoogleMapsMock(
                200,
                mockResponse
            )
        );


        Test.startTest();

        String result =
            GoogleMapsController.getGeocodeData(
                'Melbourne'
            );

        Test.stopTest();


        System.assertNotEquals(
            null,
            result,
            'Geocode response should not be null.'
        );

        System.assert(
            result.contains('"lat"'),
            'Response should contain latitude.'
        );

        System.assert(
            result.contains('"lng"'),
            'Response should contain longitude.'
        );
    }


    /* =========================================================
       GEOCODE - FAILURE
       ========================================================= */

    @IsTest
    static void testGetGeocodeDataFailure() {

        Test.setMock(
            HttpCalloutMock.class,
            new GoogleMapsMock(
                500,
                '{"error":"Google API failure"}'
            )
        );


        Boolean exceptionThrown =
            false;


        Test.startTest();

        try {

            GoogleMapsController.getGeocodeData(
                'Invalid Address'
            );

        } catch (AuraHandledException ex) {

            exceptionThrown =
                true;
        }

        Test.stopTest();


        System.assertEquals(
            true,
            exceptionThrown,
            'AuraHandledException should be thrown for a failed Geocode response.'
        );
    }


    /* =========================================================
       NEARBY PLACES - SUCCESS
       ========================================================= */

    @IsTest
    static void testGetNearbyServiceStationsSuccess() {

        String mockResponse =
            '{' +
                '"places":[' +
                    '{' +
                        '"id":"TEST_PLACE_001",' +
                        '"nationalPhoneNumber":"0478 777 777",' +
                        '"formattedAddress":"777 Test Street, Melbourne",' +
                        '"location":{' +
                            '"latitude":-37.8044,' +
                            '"longitude":144.9631' +
                        '},' +
                        '"websiteUri":"https://testdata.example",' +
                        '"displayName":{' +
                            '"text":"Test Service Center",' +
                            '"languageCode":"en"' +
                        '}' +
                    '}' +
                ']' +
            '}';


        Test.setMock(
            HttpCalloutMock.class,
            new GoogleMapsMock(
                200,
                mockResponse
            )
        );


        Test.startTest();

        String result =
            GoogleMapsController.getNearbyServiceStations(
                Double.valueOf('-37.8044'),
                Double.valueOf('144.9631'),
                'car_repair'
            );

        Test.stopTest();


        System.assertNotEquals(
            null,
            result,
            'Nearby Places response should not be null.'
        );

        System.assert(
            result.contains(
                'formattedAddress'
            ),
            'Nearby result should contain a formatted address.'
        );
    }


    /* =========================================================
       NEARBY PLACES - FAILURE
       ========================================================= */

    @IsTest
    static void testGetNearbyServiceStationsFailure() {

        Test.setMock(
            HttpCalloutMock.class,
            new GoogleMapsMock(
                500,
                '{"error":"Places API failure"}'
            )
        );


        Boolean exceptionThrown =
            false;


        Test.startTest();

        try {

            GoogleMapsController.getNearbyServiceStations(
                Double.valueOf('-37.8044'),
                Double.valueOf('144.9631'),
                'car_repair'
            );

        } catch (AuraHandledException ex) {

            exceptionThrown =
                true;
        }

        Test.stopTest();


        System.assertEquals(
            true,
            exceptionThrown,
            'AuraHandledException should be thrown when Nearby Places API fails.'
        );
    }


    /* =========================================================
       INSERT SERVICE CENTER - SUCCESS
       ========================================================= */

    @IsTest
    static void testInsertAccount() {

        /*
         * IMPORTANT:
         *
         * GoogleMapsController does NOT need an InsurancePolicy.
         *
         * Therefore do not introduce unrelated Policy eligibility
         * validation into this unit test.
         */
        Claim claimRec =
            createTestClaim();


        String serviceCenterLocation =
            '[' +
                '{' +
                    '"location":{' +
                        '"Street":"583-585 Elizabeth St",' +
                        '"City":"Melbourne",' +
                        '"State":"Victoria",' +
                        '"PostalCode":"3000",' +
                        '"Country":"Australia",' +
                        '"Latitude":-37.8046904,' +
                        '"Longitude":144.9582857' +
                    '},' +
                    '"value":"ChIJq8IXiSZd1moRnXWAMb-NywU",' +
                    '"title":"EBIKE Quick Aces Drive",' +
                    '"description":"583-585 Elizabeth St, Melbourne",' +
                    '"id":"ChIJq8IXiSZd1moRnXWAMb-NywU",' +
                    '"address":"583-585 Elizabeth St, Melbourne VIC 3000, Australia",' +
                    '"phone":"0478 781 090",' +
                    '"website":"https://lithiumbicycle.com.au/"' +
                '}' +
            ']';


        Test.startTest();

        String result =
            GoogleMapsController.insertAccount(
                serviceCenterLocation,
                claimRec.Id
            );

        Test.stopTest();


        System.assertEquals(
            System.Label.Google_Maps_Controller_Account_Success,
            result,
            'Service Center Account should be created successfully.'
        );


        /* -----------------------------------------------------
           Verify Claim
           ----------------------------------------------------- */

        Claim updatedClaim = [
            SELECT
                Id,
                Repair_Shop_Account__c,
                Service_Phone_Number__c
            FROM Claim
            WHERE Id = :claimRec.Id
            LIMIT 1
        ];


        System.assertNotEquals(
            null,
            updatedClaim.Repair_Shop_Account__c,
            'New Service Center should be assigned to the Claim.'
        );


        System.assertEquals(
            '0478 781 090',
            updatedClaim.Service_Phone_Number__c,
            'Service phone number should be copied to the Claim.'
        );


        /* -----------------------------------------------------
           Verify newly-created Service Center Account
           ----------------------------------------------------- */

        Account serviceCenter = [
            SELECT
                Id,
                Name,
                RecordType.DeveloperName,
                BillingStreet,
                BillingCity,
                BillingState,
                BillingPostalCode,
                BillingCountry,
                BillingLatitude,
                BillingLongitude,
                Google_Place_Id__c,
                Phone,
                Website
            FROM Account
            WHERE Id =
                :updatedClaim.Repair_Shop_Account__c
            LIMIT 1
        ];


        System.assertEquals(
            'Service_Center',
            serviceCenter.RecordType.DeveloperName,
            'The Account should use the Service Center record type.'
        );


        System.assertEquals(
            'EBIKE Quick Aces Drive',
            serviceCenter.Name
        );


        System.assertEquals(
            '583-585 Elizabeth St',
            serviceCenter.BillingStreet
        );


        System.assertEquals(
            'Melbourne',
            serviceCenter.BillingCity
        );


        System.assertEquals(
            'Victoria',
            serviceCenter.BillingState
        );


        System.assertEquals(
            '3000',
            serviceCenter.BillingPostalCode
        );


        System.assertEquals(
            'Australia',
            serviceCenter.BillingCountry
        );

        System.assertEquals(
            -37.8046904,
            serviceCenter.BillingLatitude
        );

        System.assertEquals(
            144.9582857,
            serviceCenter.BillingLongitude
        );

        System.assertEquals(
            'ChIJq8IXiSZd1moRnXWAMb-NywU',
            serviceCenter.Google_Place_Id__c
        );


        System.assertEquals(
            '0478 781 090',
            serviceCenter.Phone
        );


        System.assertEquals(
            'https://lithiumbicycle.com.au/',
            serviceCenter.Website
        );
    }


    /* =========================================================
       INSERT SERVICE CENTER - EMPTY PAYLOAD
       ========================================================= */

    @IsTest
    static void testInsertAccountEmptyLocations() {

        /*
         * Same isolation principle:
         *
         * No Account -> InsurancePolicy -> Claim hierarchy is
         * necessary just to test an empty Google Maps payload.
         */
        Claim claimRec =
            createTestClaim();

        Boolean exceptionThrown = false;

        Test.startTest();

        try {
            GoogleMapsController.insertAccount(
                '[]',
                claimRec.Id
            );
        } catch (AuraHandledException ex) {
            exceptionThrown = true;
        }

        Test.stopTest();


        System.assertEquals(
            true,
            exceptionThrown,
            'Empty location payload should throw AuraHandledException.'
        );


        Claim unchangedClaim = [
            SELECT
                Id,
                Repair_Shop_Account__c
            FROM Claim
            WHERE Id = :claimRec.Id
            LIMIT 1
        ];


        System.assertEquals(
            null,
            unchangedClaim.Repair_Shop_Account__c,
            'No Service Center should be assigned for an empty payload.'
        );
    }


    /* =========================================================
       INSERT SERVICE CENTER - INVALID JSON
       ========================================================= */

    @IsTest
    static void testInsertAccountInvalidPayload() {

        Boolean exceptionThrown =
            false;


        Test.startTest();

        try {

            GoogleMapsController.insertAccount(
                'INVALID_JSON',
                null
            );

        } catch (AuraHandledException ex) {

            exceptionThrown =
                true;
        }

        Test.stopTest();


        System.assertEquals(
            true,
            exceptionThrown,
            'Invalid JSON should be surfaced as an AuraHandledException.'
        );
    }


    /* =========================================================
       INSERT SERVICE CENTER - INVALID CLAIM
       ========================================================= */

    @IsTest
    static void testInsertAccountInvalidClaimId() {

        String serviceCenterLocation =
            '[' +
                '{' +
                    '"location":{' +
                        '"Street":"100 Test Street",' +
                        '"City":"Austin",' +
                        '"State":"TX",' +
                        '"PostalCode":"78701",' +
                        '"Country":"United States"' +
                    '},' +
                    '"title":"Invalid Claim Service Center",' +
                    '"phone":"5555555555",' +
                    '"website":"https://example.com"' +
                '}' +
            ']';


        Boolean exceptionThrown =
            false;


        /*
         * Generate a syntactically valid Claim Id that does
         * not exist in the database.
         */
        Claim temporaryClaim =
            createTestClaim();

        Id invalidClaimId =
            temporaryClaim.Id;

        delete temporaryClaim;


        Test.startTest();

        try {

            GoogleMapsController.insertAccount(
                serviceCenterLocation,
                String.valueOf(
                    invalidClaimId
                )
            );

        } catch (AuraHandledException ex) {

            exceptionThrown =
                true;
        }

        Test.stopTest();


        System.assertEquals(
            true,
            exceptionThrown,
            'Missing Claim should be handled through the controller exception path.'
        );
    }

    @IsTest
    static void testInsertAccountDeduplicatesExistingServiceCenters() {
        Test.setMock(HttpCalloutMock.class, new GoogleMapsMock(200, '{"status":"ZERO_RESULTS","results":[]}'));

        Id scRtId = Schema.SObjectType.Account
            .getRecordTypeInfosByDeveloperName()
            .get('Service_Center')
            .getRecordTypeId();

        Account existingByPlaceId = new Account(
            Name = 'Place Match Shop',
            RecordTypeId = scRtId,
            BillingStreet = '101 First Ave',
            BillingCity = 'Austin',
            BillingState = 'TX',
            BillingPostalCode = '78701',
            Phone = '5125551111',
            Google_Place_Id__c = 'PLACE_MATCH_001'
        );
        Account existingByPhone = new Account(
            Name = 'Different Name Shop',
            RecordTypeId = scRtId,
            BillingStreet = '202 Second Ave',
            BillingCity = 'Austin',
            BillingState = 'TX',
            BillingPostalCode = '78702',
            Phone = '(512) 555-2222'
        );
        Account existingByNameAddress = new Account(
            Name = 'Exact Name Auto',
            RecordTypeId = scRtId,
            BillingStreet = '303 Third Ave',
            BillingCity = 'Austin',
            BillingState = 'TX',
            BillingPostalCode = '78703',
            Phone = '5125553333'
        );
        insert new List<Account>{ existingByPlaceId, existingByPhone, existingByNameAddress };

        Claim claim1 = createTestClaim();
        Claim claim2 = createTestClaim();
        Claim claim3 = createTestClaim();

        String payload1 = JSON.serialize(new List<Map<String, Object>>{
            new Map<String, Object>{
                'id' => 'PLACE_MATCH_001',
                'value' => 'PLACE_MATCH_001',
                'title' => 'Place Match Shop Google',
                'phone' => '999-999-9999',
                'location' => new Map<String, Object>{
                    'Street' => '101 First Ave',
                    'City' => 'Austin',
                    'State' => 'TX',
                    'PostalCode' => '78701',
                    'Latitude' => 30.2672,
                    'Longitude' => -97.7431
                }
            }
        });

        String payload2 = JSON.serialize(new List<Map<String, Object>>{
            new Map<String, Object>{
                'id' => 'PLACE_PHONE_002',
                'value' => 'PLACE_PHONE_002',
                'title' => 'Phone Match Google Title',
                'phone' => '512-555-2222',
                'location' => new Map<String, Object>{
                    'Street' => '202 Second Ave',
                    'City' => 'Austin',
                    'State' => 'TX',
                    'PostalCode' => '78702',
                    'Latitude' => 30.2700,
                    'Longitude' => -97.7400
                }
            }
        });

        String payload3 = JSON.serialize(new List<Map<String, Object>>{
            new Map<String, Object>{
                'id' => 'PLACE_ADDR_003',
                'value' => 'PLACE_ADDR_003',
                'title' => 'Exact Name Auto',
                'phone' => '512-555-9999',
                'location' => new Map<String, Object>{
                    'Street' => '303 Third Ave',
                    'City' => 'Austin',
                    'State' => 'TX',
                    'PostalCode' => '78703',
                    'Latitude' => 30.2750,
                    'Longitude' => -97.7450
                }
            }
        });

        Test.startTest();
        GoogleMapsController.insertAccount(payload1, claim1.Id);
        GoogleMapsController.insertAccount(payload2, claim2.Id);
        GoogleMapsController.insertAccount(payload3, claim3.Id);
        Test.stopTest();

        Map<Id, Claim> claimsMap = new Map<Id, Claim>([
            SELECT Id, Repair_Shop_Account__c
            FROM Claim
            WHERE Id IN :new List<Id>{ claim1.Id, claim2.Id, claim3.Id }
        ]);

        System.assertEquals(existingByPlaceId.Id, claimsMap.get(claim1.Id).Repair_Shop_Account__c);
        System.assertEquals(existingByPhone.Id, claimsMap.get(claim2.Id).Repair_Shop_Account__c);
        System.assertEquals(existingByNameAddress.Id, claimsMap.get(claim3.Id).Repair_Shop_Account__c);

        Integer scCount = [SELECT COUNT() FROM Account WHERE RecordTypeId = :scRtId];
        System.assertEquals(3, scCount, 'No duplicate Service Center Accounts should be inserted.');

        Account enrichedPhoneAcc = [
            SELECT Google_Place_Id__c, BillingLatitude
            FROM Account
            WHERE Id = :existingByPhone.Id
        ];
        System.assertEquals('PLACE_PHONE_002', enrichedPhoneAcc.Google_Place_Id__c);
        System.assertEquals(30.2700, enrichedPhoneAcc.BillingLatitude);
    }

    @IsTest
    static void testSearchServiceCenterByPhoneSuccessAndFailure() {
        String mockResponse = '{"places":[{"id":"PH_001","nationalPhoneNumber":"(512) 555-1234","formattedAddress":"100 Main St, Austin, TX 78701, USA"}]}';
        Test.setMock(HttpCalloutMock.class, new GoogleMapsMock(200, mockResponse));

        Test.startTest();
        String okRes = GoogleMapsController.searchServiceCenterByPhone('5125551234');
        System.assert(okRes.contains('PH_001'));

        Test.setMock(HttpCalloutMock.class, new GoogleMapsMock(500, '{"error":"fail"}'));
        Boolean threw = false;
        try {
            GoogleMapsController.searchServiceCenterByPhone('5125551234');
        } catch (AuraHandledException ex) {
            threw = true;
        }
        Test.stopTest();

        System.assertEquals(true, threw);
    }

    @IsTest
    static void testGetServiceCentersByLocationSortedByLowestLaborRate() {
        Id scRtId = Schema.SObjectType.Account
            .getRecordTypeInfosByDeveloperName()
            .get('Service_Center')
            .getRecordTypeId();

        Account priceyShop = new Account(
            Name = 'Pricey Shop',
            RecordTypeId = scRtId,
            BillingStreet = '100 Main St',
            BillingCity = 'Austin',
            BillingState = 'TX',
            BillingPostalCode = '78701',
            BillingLatitude = 30.2680,
            BillingLongitude = -97.7420,
            Labor_Rate__c = 150,
            Preferred__c = true,
            Repair_Fax__c = '5125550001',
            Email__c = 'pricey@example.com',
            Rating = '4 Star'
        );
        Account cheapShop = new Account(
            Name = 'Cheap Shop',
            RecordTypeId = scRtId,
            BillingStreet = '102 Main St',
            BillingCity = 'Austin',
            BillingState = 'TX',
            BillingPostalCode = '78701',
            BillingLatitude = 30.2690,
            BillingLongitude = -97.7410,
            Labor_Rate__c = 85,
            Rating = '5 Star'
        );
        Account unratedNullRateFallback = new Account(
            Name = 'Fallback Ungeocoded Shop',
            RecordTypeId = scRtId,
            BillingStreet = '104 Main St',
            BillingCity = 'Austin',
            BillingState = 'TX',
            BillingPostalCode = '78701'
        );
        Account farShop = new Account(
            Name = 'Far Away Shop',
            RecordTypeId = scRtId,
            BillingStreet = '100 Broadway',
            BillingCity = 'New York',
            BillingState = 'NY',
            BillingPostalCode = '10001',
            BillingLatitude = 40.7128,
            BillingLongitude = -74.0060,
            Labor_Rate__c = 50
        );
        insert new List<Account>{ priceyShop, cheapShop, unratedNullRateFallback, farShop };

        String geocodeFallbackBody = '{"status":"OK","results":[{"geometry":{"location":{"lat":30.2675,"lng":-97.7430}}}]}';
        Test.setMock(HttpCalloutMock.class, new GoogleMapsMock(200, geocodeFallbackBody));
        User repairShopAdmin = createRepairShopAdminUser();

        List<GoogleMapsController.ServiceCenterMapWrapper> results;
        Test.startTest();
        System.runAs(repairShopAdmin) {
            results = GoogleMapsController.getServiceCentersByLocation(30.2672, -97.7431, 'Austin', 'TX', '78701');
        }
        Test.stopTest();

        System.assertEquals(3, results.size(), 'Only shops within 30 miles should be returned.');
        System.assertEquals(cheapShop.Id, results[0].Id, 'Lowest Labor Rate shop should sort first.');
        System.assertEquals(priceyShop.Id, results[1].Id, 'Second lowest Labor Rate shop should sort second.');
        System.assertEquals(unratedNullRateFallback.Id, results[2].Id, 'Null Labor Rate shop should sort last.');
        System.assertEquals('5 Star', results[0].rating);
        System.assertEquals('5125550001', results[1].repairFax);
        System.assertEquals('pricey@example.com', results[1].email);
    }

    @IsTest
    static void testLeadingZeroAndMetroZipFallback() {
        Id scRtId = Schema.SObjectType.Account
            .getRecordTypeInfosByDeveloperName()
            .get('Service_Center')
            .getRecordTypeId();

        String ctGeocodeBody = '{"status":"OK","results":[{"geometry":{"location":{"lat":41.8600,"lng":-72.4600}}}]}';
        Test.setMock(HttpCalloutMock.class, new GoogleMapsMock(200, ctGeocodeBody));

        Account ctExactUnpadded = new Account(
            Name = 'CT Rockville Unpadded Shop',
            RecordTypeId = scRtId,
            BillingStreet = '100 Windsor Ave',
            BillingCity = 'ROCKVILLE',
            BillingState = 'CT',
            BillingPostalCode = '6066',
            Labor_Rate__c = 90
        );
        Account ctNearbyMetro = new Account(
            Name = 'CT Hartford Metro Shop',
            RecordTypeId = scRtId,
            BillingStreet = '111 Weston St',
            BillingCity = 'HARTFORD',
            BillingState = 'CT',
            BillingPostalCode = '6120',
            Labor_Rate__c = 110
        );
        insert new List<Account>{ ctExactUnpadded, ctNearbyMetro };
        User repairShopAdmin = createRepairShopAdminUser();

        List<GoogleMapsController.ServiceCenterMapWrapper> ctResults;
        Test.startTest();
        System.runAs(repairShopAdmin) {
            ctResults = GoogleMapsController.getServiceCentersByLocation(41.8662, -72.4501, 'Vernon Rockville', 'CT', '06066');
        }
        Test.stopTest();

        System.assertEquals(2, ctResults.size(), 'Both unpadded ZIP and nearby CT metro shops within 30 miles should match.');
        System.assertEquals(ctExactUnpadded.Id, ctResults[0].Id, 'Lowest Labor Rate CT shop should sort first.');
    }

    @IsTest
    static void testFindServiceCentersByPhoneAndRatingUpdate() {
        Id scRtId = Schema.SObjectType.Account
            .getRecordTypeInfosByDeveloperName()
            .get('Service_Center')
            .getRecordTypeId();

        Account shop = new Account(
            Name = 'Phone & Rating Shop',
            RecordTypeId = scRtId,
            BillingStreet = '400 Oak St',
            BillingCity = 'Austin',
            BillingState = 'TX',
            BillingPostalCode = '78704',
            BillingLatitude = 30.2500,
            BillingLongitude = -97.7500,
            Phone = '(512) 555-8899',
            Labor_Rate__c = 95
        );
        insert shop;
        User repairShopAdmin = createRepairShopAdminUser();

        List<GoogleMapsController.ServiceCenterMapWrapper> phoneMatches;
        List<GoogleMapsController.PicklistOption> options;
        String updateMsg;
        Test.startTest();
        System.runAs(repairShopAdmin) {
            phoneMatches = GoogleMapsController.findServiceCentersByPhone('5125558899');
            options = GoogleMapsController.getRatingOptions();
            updateMsg = GoogleMapsController.updateServiceCenterRating(shop.Id, '5 Star');
        }
        Test.stopTest();

        System.assertEquals(1, phoneMatches.size());
        System.assertEquals(shop.Id, phoneMatches[0].Id);
        System.assertEquals(5, options.size(), 'Five Star rating picklist options should be returned.');
        System.assertEquals('1 Star', options[0].value);
        System.assertEquals('5 Star', options[4].value);
        System.assertEquals('Rating updated successfully.', updateMsg);

        Account reloaded = [SELECT Rating FROM Account WHERE Id = :shop.Id];
        System.assertEquals('5 Star', reloaded.Rating);
    }

    @IsTest
    static void testLegacyMethodsAndErrorBranches() {
        Id scRtId = Schema.SObjectType.Account
            .getRecordTypeInfosByDeveloperName()
            .get('Service_Center')
            .getRecordTypeId();

        Test.setMock(
            HttpCalloutMock.class,
            new GoogleMapsMock(200, '{"status":"OK","results":[{"geometry":{"location":{"lat":30.29,"lng":-97.74}}}],"places":[]}')
        );

        Account fallbackPhoneShop = new Account(
            Name = 'Ungeocoded Phone Shop',
            RecordTypeId = scRtId,
            BillingStreet = '500 Pine St',
            BillingCity = 'Austin',
            BillingState = 'TX',
            BillingPostalCode = '78705',
            Phone = '5125557777',
            Labor_Rate__c = 70
        );
        insert fallbackPhoneShop;
        User repairShopAdmin = createRepairShopAdminUser();

        Integer caughtCount = 0;
        Test.startTest();
        System.runAs(repairShopAdmin) {
            // Legacy wrappers
            List<Account> scAccounts = GoogleMapsController.getServiceCenterAccounts();
            System.assert(!scAccounts.isEmpty());
            List<GoogleMapsController.ServiceCenterMapWrapper> mapWrappers =
                GoogleMapsController.getServiceCenterMapAccounts();
            System.assert(!mapWrappers.isEmpty());

            // Phone search geocoding fallback + short input
            List<GoogleMapsController.ServiceCenterMapWrapper> fallbackPhoneRes =
                GoogleMapsController.findServiceCentersByPhone('5125557777');
            System.assertEquals(1, fallbackPhoneRes.size());
            System.assertNotEquals(null, fallbackPhoneRes[0].BillingLatitude);
            System.assertEquals(0, GoogleMapsController.findServiceCentersByPhone('12').size());

            // Home warranty & null keyword parsing
            GoogleMapsController.getNearbyServiceStations(Double.valueOf('30.26'), Double.valueOf('-97.74'), 'plumber","electrician');
            GoogleMapsController.getNearbyServiceStations(Double.valueOf('30.26'), Double.valueOf('-97.74'), null);

            // Clear rating
            GoogleMapsController.updateServiceCenterRating(fallbackPhoneShop.Id, '');
            Account cleared = [SELECT Rating FROM Account WHERE Id = :fallbackPhoneShop.Id];
            System.assertEquals(null, cleared.Rating);

            // Error branches
            try {
                GoogleMapsController.getGeocodeData('');
            } catch (AuraHandledException ex) {
                caughtCount++;
            }
            try {
                GoogleMapsController.insertAccount('', null);
            } catch (AuraHandledException ex) {
                caughtCount++;
            }
            try {
                GoogleMapsController.insertAccount('[{"accountId":"001000000000000AAA"}]', null);
            } catch (AuraHandledException ex) {
                caughtCount++;
            }
            try {
                GoogleMapsController.updateServiceCenterRating(null, '5 Star');
            } catch (AuraHandledException ex) {
                caughtCount++;
            }
            try {
                GoogleMapsController.updateServiceCenterRating(fallbackPhoneShop.Id, 'InvalidRating');
            } catch (AuraHandledException ex) {
                caughtCount++;
            }
        }
        Test.stopTest();

        System.assertEquals(5, caughtCount, 'All expected error branches should throw AuraHandledException.');
    }

    private static User createRepairShopAdminUser() {
        User adminUser;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            adminUser = createTestUserWithPermSet(
                'System Administrator',
                'Repair_Shop_Access',
                'rsa'
            );
        }
        return adminUser;
    }

    private static User createTestUserWithPermSet(
        String profileName,
        String permSetName,
        String aliasPrefix
    ) {
        Profile prof = [
            SELECT Id
            FROM Profile
            WHERE Name = :profileName
            LIMIT 1
        ];
        String uniqueToken = String.valueOf(Crypto.getRandomInteger()).replace('-', '');
        User usr = new User(
            ProfileId = prof.Id,
            LastName = 'RepairShopTest',
            Alias = aliasPrefix,
            Email = aliasPrefix + uniqueToken + '@example.invalid',
            Username = aliasPrefix + uniqueToken + '@example.invalid',
            TimeZoneSidKey = 'America/Chicago',
            LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US'
        );
        insert usr;

        if (String.isNotBlank(permSetName)) {
            List<PermissionSet> psList = [
                SELECT Id
                FROM PermissionSet
                WHERE Name = :permSetName
                LIMIT 1
            ];
            if (!psList.isEmpty()) {
                insert new PermissionSetAssignment(
                    AssigneeId = usr.Id,
                    PermissionSetId = psList[0].Id
                );
            }
        }
        return usr;
    }

    @IsTest
    static void testRepairShopValidationRuleRestrictionAndBypass() {
        Id scRtId = Schema.SObjectType.Account
            .getRecordTypeInfosByDeveloperName()
            .get('Service_Center')
            .getRecordTypeId();

        Account shop = new Account(
            Name = 'Validation Rule Shop',
            RecordTypeId = scRtId,
            BillingStreet = '100 Main St',
            BillingCity = 'Austin',
            BillingState = 'TX',
            BillingPostalCode = '78701',
            BillingCountry = 'US',
            BillingLatitude = 30.2672,
            BillingLongitude = -97.7431,
            Phone = '5125550101'
        );
        insert shop;

        User adjuster;
        User managerUser;
        User dataUploaderUser;
        User sysAdminUser;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            adjuster = createTestUserWithPermSet(
                'Claims Adjuster / Customer Service Reps',
                'Claims_Adjuster_Customer_Service_Reps',
                'adj'
            );
            managerUser = createTestUserWithPermSet(
                'Adjuster and CSR Management',
                'Adjuster_and_CSR_Management',
                'mgr'
            );
            dataUploaderUser = createTestUserWithPermSet(
                'Data Uploader (Super Users)',
                'Data_Uploaders_Super_Users',
                'dup'
            );
            sysAdminUser = createTestUserWithPermSet(
                'System Administrator',
                null,
                'adm'
            );
        }

        Test.startTest();
        System.runAs(adjuster) {
            Claim directInsertClaim = new Claim(
                Name = 'Claim-Direct-Insert-Blocked',
                ReportDate = System.now(),
                Repair_Shop_Account__c = shop.Id
            );
            Boolean insertBlocked = false;
            try {
                insert directInsertClaim;
            } catch (DmlException ex) {
                insertBlocked = ex.getMessage().contains('Add Repair Shop process');
            }
            System.assertEquals(true, insertBlocked, 'Adjuster must be blocked from setting Repair_Shop_Account__c on insert.');

            Claim adjusterClaim = new Claim(
                Name = 'Claim-Adjuster-Owned',
                ReportDate = System.now()
            );
            insert adjusterClaim;

            adjusterClaim.Repair_Shop_Account__c = shop.Id;
            Boolean updateBlocked = false;
            try {
                update adjusterClaim;
            } catch (DmlException ex) {
                updateBlocked = ex.getMessage().contains('Add Repair Shop process');
            }
            System.assertEquals(true, updateBlocked, 'Adjuster must be blocked from directly updating Repair_Shop_Account__c.');

            String payload = JSON.serialize(new List<Map<String, Object>>{
                new Map<String, Object>{
                    'accountId' => shop.Id,
                    'title' => shop.Name,
                    'phone' => shop.Phone,
                    'location' => new Map<String, Object>{
                        'Street' => shop.BillingStreet,
                        'City' => shop.BillingCity,
                        'State' => shop.BillingState,
                        'PostalCode' => shop.BillingPostalCode,
                        'Country' => shop.BillingCountry,
                        'Latitude' => shop.BillingLatitude,
                        'Longitude' => shop.BillingLongitude
                    }
                }
            });

            String addResult = GoogleMapsController.insertAccount(payload, adjusterClaim.Id);
            System.assertEquals(System.Label.Google_Maps_Controller_Account_Success, addResult);

            Claim updated = [SELECT Repair_Shop_Account__c FROM Claim WHERE Id = :adjusterClaim.Id];
            System.assertEquals(shop.Id, updated.Repair_Shop_Account__c);

            // Verify temporary bypass was cleaned up
            adjusterClaim.Repair_Shop_Account__c = null;
            Boolean postBypassBlocked = false;
            try {
                update adjusterClaim;
            } catch (DmlException ex) {
                postBypassBlocked = ex.getMessage().contains('Add Repair Shop process');
            }
            System.assertEquals(true, postBypassBlocked, 'Validation bypass must be restored after Add Repair Shop completes.');
        }

        List<User> allowedUsers = new List<User>{ managerUser, dataUploaderUser, sysAdminUser };
        Integer idx = 0;
        for (User allowedUser : allowedUsers) {
            System.runAs(allowedUser) {
                Claim c = new Claim(
                    Name = 'Claim-Allowed-' + idx,
                    ReportDate = System.now()
                );
                insert c;
                update new Claim(Id = c.Id, Repair_Shop_Account__c = shop.Id);
                Claim reloaded = [SELECT Repair_Shop_Account__c FROM Claim WHERE Id = :c.Id];
                System.assertEquals(shop.Id, reloaded.Repair_Shop_Account__c);
            }
            idx++;
        }
        Test.stopTest();
    }

    @IsTest
    static void testInsertAccountSavesRatingForNewAndExistingShops() {
        Id scRtId = Schema.SObjectType.Account
            .getRecordTypeInfosByDeveloperName()
            .get('Service_Center')
            .getRecordTypeId();

        Account existingShop = new Account(
            Name = 'Existing Shop No Rating',
            RecordTypeId = scRtId,
            BillingStreet = '100 First St',
            BillingCity = 'Austin',
            BillingState = 'TX',
            BillingPostalCode = '78701',
            Phone = '5125551010'
        );
        insert existingShop;

        Claim claimOne = new Claim(Name = 'Claim-Rate-Existing', ReportDate = System.now());
        Claim claimTwo = new Claim(Name = 'Claim-Rate-NewGoogle', ReportDate = System.now());
        insert new List<Claim>{ claimOne, claimTwo };

        String existingPayload = JSON.serialize(new List<Map<String, Object>>{
            new Map<String, Object>{
                'accountId' => existingShop.Id,
                'title' => existingShop.Name,
                'phone' => existingShop.Phone,
                'rating' => '5 Star',
                'hasRatingUpdate' => true,
                'location' => new Map<String, Object>{
                    'Street' => '100 First St',
                    'City' => 'Austin',
                    'State' => 'TX',
                    'PostalCode' => '78701',
                    'Country' => 'US',
                    'Latitude' => 30.2672,
                    'Longitude' => -97.7431
                }
            }
        });

        String newGooglePayload = JSON.serialize(new List<Map<String, Object>>{
            new Map<String, Object>{
                'id' => 'PLACE_RATED_5STAR',
                'value' => 'PLACE_RATED_5STAR',
                'title' => 'Brand New Google Shop',
                'phone' => '(512) 555-3030',
                'rating' => '4 Star',
                'hasRatingUpdate' => true,
                'location' => new Map<String, Object>{
                    'Street' => '300 Third St',
                    'City' => 'Austin',
                    'State' => 'TX',
                    'PostalCode' => '78701',
                    'Country' => 'US',
                    'Latitude' => 30.2690,
                    'Longitude' => -97.7440
                }
            }
        });

        User repairShopAdmin = createRepairShopAdminUser();
        String existingRes;
        String newRes;
        Boolean invalidCaught = false;
        Test.startTest();
        System.runAs(repairShopAdmin) {
            existingRes = GoogleMapsController.insertAccount(existingPayload, claimOne.Id);
            newRes = GoogleMapsController.insertAccount(newGooglePayload, claimTwo.Id);

            try {
                String invalidPayload = JSON.serialize(new List<Map<String, Object>>{
                    new Map<String, Object>{
                        'accountId' => existingShop.Id,
                        'title' => existingShop.Name,
                        'rating' => 'BadRatingValue',
                        'hasRatingUpdate' => true
                    }
                });
                GoogleMapsController.insertAccount(invalidPayload, claimOne.Id);
            } catch (AuraHandledException ex) {
                invalidCaught = true;
            }
        }
        Test.stopTest();

        System.assertEquals(System.Label.Google_Maps_Controller_Account_Success, existingRes);
        System.assertEquals(System.Label.Google_Maps_Controller_Account_Success, newRes);
        System.assertEquals(true, invalidCaught, 'Invalid rating on Save Selection should fail cleanly.');

        Account updatedExisting = [SELECT Rating FROM Account WHERE Id = :existingShop.Id];
        System.assertEquals('5 Star', updatedExisting.Rating);

        Account createdShop = [
            SELECT Rating, Google_Place_Id__c
            FROM Account
            WHERE Google_Place_Id__c = 'PLACE_RATED_5STAR'
            LIMIT 1
        ];
        System.assertEquals('4 Star', createdShop.Rating);
    }
}