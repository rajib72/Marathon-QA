/**
 * @description Isolated unit test class for QuoteService (SeeAllData=false) covering
 *              Auto quote REST endpoints, calculateQuotes, matrix lookups, surcharges,
 *              allocations, and validation/error handling without relying on org records.
 */
@isTest
public class QuoteServiceTest {

    private static final String TEST_VIN = 'JN1BV7AR9FM419178';
    private static final String TEST_SQUISH = 'JN1BV7AR*FM******';

    private static final String DEALER_MATRIX = 'QS_Test_Dealer_Lookup';
    private static final String GUIDE_MATRIX = 'QS_Test_State_Guide';
    private static final String COVERAGE_MATRIX = 'QS_Test_Coverage';
    private static final String STATE_MATRIX = 'QS_Test_State_Set';
    private static final String RATE_MATRIX = 'QS_Test_Rate_Set';
    private static final String SURCHARGE_MATRIX = 'QS_Test_Surcharge_Set';
    private static final String OPTION_MATRIX = 'QS_Test_Option_Set';

    private static final String CMV_PREFIX = CalculationMatrixVersion.SObjectType.getDescribe().getKeyPrefix();
    private static final Id V_DEALER = Id.valueOf(CMV_PREFIX + '000000000001');
    private static final Id V_GUIDE = Id.valueOf(CMV_PREFIX + '000000000002');
    private static final Id V_COVERAGE = Id.valueOf(CMV_PREFIX + '000000000003');
    private static final Id V_STATE = Id.valueOf(CMV_PREFIX + '000000000004');
    private static final Id V_RATE = Id.valueOf(CMV_PREFIX + '000000000005');
    private static final Id V_SURCHARGE = Id.valueOf(CMV_PREFIX + '000000000006');
    private static final Id V_OPTION = Id.valueOf(CMV_PREFIX + '000000000007');

    private static void resetOverrides() {
        QuoteService.testVersionIdByMatrixName = null;
        QuoteService.testRowsByVersionId = null;
        QuoteService.testClientConfigsOverride = null;
        QuoteService.testMatrixMappingsOverride = null;
        QuoteService.testMatrixNameOverride = '';
        QuoteService.clientConfig = null;
        QuoteService.responseMap.clear();
        QuoteService.responseMapList.clear();
        QuoteService.vehicleMap.clear();
        ContractUtility.forceDbFallbackInTest = false;
    }

    private static void setupIsolatedContext(Boolean includeAllocationAndVehicle) {
        QuoteService.testClientConfigsOverride = new List<Quote_Client_Config__mdt>{
            new Quote_Client_Config__mdt(
                Client_Name__c = 'Endurance',
                Active__c = true,
                Auto_Enabled__c = true,
                Auto_Allocation_Enabled__c = true,
                Auto_Dealer_Lookup_Matrix__c = DEALER_MATRIX,
                Auto_State_Set_Guide_Matrix__c = GUIDE_MATRIX,
                Auto_Coverage_Matrix__c = COVERAGE_MATRIX,
                Default_Validation_Days__c = 30
            ),
            new Quote_Client_Config__mdt(
                Client_Name__c = 'Protection Direct',
                Active__c = true,
                Auto_Enabled__c = true,
                Auto_Allocation_Enabled__c = false,
                Auto_Dealer_Lookup_Matrix__c = DEALER_MATRIX,
                Auto_State_Set_Guide_Matrix__c = GUIDE_MATRIX,
                Auto_Coverage_Matrix__c = COVERAGE_MATRIX,
                Default_Validation_Days__c = 30
            )
        };

        QuoteService.testMatrixMappingsOverride = new List<DecisionMatrixMapping__mdt>{
            new DecisionMatrixMapping__mdt(
                Table_Name__c = 'Test State Set',
                Coverage_Level__c = '',
                Decision_Matrix_Name__c = STATE_MATRIX
            ),
            new DecisionMatrixMapping__mdt(
                Table_Name__c = 'Test Rate Set',
                Coverage_Level__c = 'Standard Used',
                Decision_Matrix_Name__c = RATE_MATRIX
            ),
            new DecisionMatrixMapping__mdt(
                Table_Name__c = 'Test Surcharge Set',
                Coverage_Level__c = 'Standard Used',
                Decision_Matrix_Name__c = SURCHARGE_MATRIX
            ),
            new DecisionMatrixMapping__mdt(
                Table_Name__c = 'Test Option Set',
                Coverage_Level__c = 'Standard Used',
                Decision_Matrix_Name__c = OPTION_MATRIX
            )
        };

        QuoteService.testVersionIdByMatrixName = new Map<String, Id>{
            DEALER_MATRIX => V_DEALER,
            GUIDE_MATRIX => V_GUIDE,
            COVERAGE_MATRIX => V_COVERAGE,
            STATE_MATRIX => V_STATE,
            RATE_MATRIX => V_RATE,
            SURCHARGE_MATRIX => V_SURCHARGE,
            OPTION_MATRIX => V_OPTION
        };

        QuoteService.testRowsByVersionId = new Map<Id, List<CalculationMatrixRow>>{
            V_STATE => new List<CalculationMatrixRow>{
                new CalculationMatrixRow(
                    CalculationMatrixVersionId = V_STATE,
                    InputData = '{"State":"CA","Active":true}',
                    OutputData = '{"Carrier":"MockCarrier"}'
                ),
                new CalculationMatrixRow(
                    CalculationMatrixVersionId = V_STATE,
                    InputData = '{"State":"TX","Active":true}',
                    OutputData = '{"Carrier":"MockCarrier"}'
                ),
                new CalculationMatrixRow(
                    CalculationMatrixVersionId = V_STATE,
                    InputData = '{"State":"NY","Active":false}',
                    OutputData = '{"Carrier":"MockCarrier"}'
                )
            },
            V_RATE => new List<CalculationMatrixRow>{
                new CalculationMatrixRow(
                    CalculationMatrixVersionId = V_RATE,
                    InputData = '{"CoverageName":"Standard Used","RateClass":"C1","ExpireType":"AddOn","MinMiles":0,"MinAge":0,"TermMonths":36,"TermMiles":36000,"Deductible":100}',
                    OutputData = '{"MaxMiles":150000,"MaxAge":20,"BaseReserve":500,"BasePrice":600,"RateCode":"R1","Commission":25,"PremiumTax":10}'
                ),
                new CalculationMatrixRow(
                    CalculationMatrixVersionId = V_RATE,
                    InputData = '{"CoverageName":"Standard Used","RateClass":"C1","ExpireType":"UpTo","MinMiles":0,"MinAge":0,"TermMonths":48,"TermMiles":48000,"Deductible":200}',
                    OutputData = '{"MaxMiles":150000,"MaxAge":20,"BaseReserve":700,"BasePrice":800,"RateCode":"R2","Commission":30,"PremiumTax":15}'
                )
            },
            V_SURCHARGE => new List<CalculationMatrixRow>{
                new CalculationMatrixRow(
                    CalculationMatrixVersionId = V_SURCHARGE,
                    InputData = '{"CoverageName":"Standard Used","SurchargeName":"Turbo","MinVehicleMiles":0,"MinVehicleAge":0}',
                    OutputData = '{"MaxVehicleMiles":200000,"MaxVehicleAge":20,"SurchargeCost":150}'
                ),
                new CalculationMatrixRow(
                    CalculationMatrixVersionId = V_SURCHARGE,
                    InputData = '{"CoverageName":"Standard Used","SurchargeName":"AWD","MinVehicleMiles":0,"MinVehicleAge":0}',
                    OutputData = '{"MaxVehicleMiles":200000,"MaxVehicleAge":20,"SurchargeCost":75}'
                )
            }
        };

        if (includeAllocationAndVehicle) {
            VIN_Detail__c detail = new VIN_Detail__c(
                Name = TEST_SQUISH,
                BODY_STYLE_DESC__c = 'SPORT UTILITY VEHICLE',
                BDY_STYLE_CD__c = 'UT',
                ENG_CLNDR_RTR_CNT__c = '8',
                DRV_TYP_CD__c = 'AWD',
                ENG_DISPLCMNT_CI__c = '397',
                ENG_DISPLCMNT_CL__c = '6.5',
                ENG_MDL_DESC__c = '6.5L',
                Ethnicity__c = 'American',
                ENG_FUEL_DESC__c = 'Diesel',
                ENG_ASP_SUP_CHGR_CD__c = false,
                ENG_ASP_TRBL_CHGR_CD__c = true,
                MAK_NM__c = 'INFINITI',
                NCI_MAK_ABBR_CD__c = 'INFI',
                MFG_DESC__c = 'Nissan',
                MDL_DESC__c = 'Q50',
                MDL_YR__c = String.valueOf(System.today().year() - 2),
                VIN_SIGNI_PATTRN_MASK__c = TEST_SQUISH,
                TRIM_DESC__c = 'LUXE',
                SEGMENTATION_DESC__c = 'Luxury'
            );
            insert detail;

            insert new VIN_Class__c(
                Class__c = 'C1',
                Class_Guide_Name__c = 'Test Class Guide',
                Partner__c = 'Amtrust',
                Purchase_Type__c = 'Used',
                Squish_VIN__c = detail.Id
            );

            Account clientAcc = TestDataFactory.createSellingAgencyAccount(true);
            clientAcc.Name = 'Endurance';
            update clientAcc;

            Date started = Date.today().addDays(-1);
            insert new List<Allocation_Code__c>{
                new Allocation_Code__c(
                    Name = '8001',
                    Client__c = clientAcc.Id,
                    Product__c = 'Marathon MBI',
                    Coverage_Level__c = 'Standard Used',
                    Insurance_Carrier__c = 'MockCarrier',
                    States__c = 'CA;TX;Include All',
                    Term_Months__c = 'Include All',
                    Allocation_Amount__c = '100.0',
                    Option__c = 'Include All',
                    Descriptor__c = 'Admin Fee',
                    Start_Date__c = started
                ),
                new Allocation_Code__c(
                    Name = '8002',
                    Client__c = clientAcc.Id,
                    Product__c = 'Marathon MBI',
                    Coverage_Level__c = 'Standard Used',
                    Insurance_Carrier__c = 'Include All',
                    States__c = 'Include All',
                    Term_Months__c = 'Include All',
                    Allocation_Amount__c = 'S 2',
                    Descriptor__c = 'Seller Commission',
                    Start_Date__c = started
                ),
                new Allocation_Code__c(
                    Name = '8003',
                    Client__c = clientAcc.Id,
                    Product__c = 'Marathon MBI',
                    Coverage_Level__c = 'Standard Used',
                    Insurance_Carrier__c = 'Include All',
                    States__c = 'Include All',
                    Term_Months__c = 'Include All',
                    Allocation_Amount__c = 'TX 1',
                    Descriptor__c = 'Premium Tax',
                    Start_Date__c = started
                )
            };
        }

        Test.setMock(HttpCalloutMock.class, new MultiEndpointMock());
    }

    @isTest
    static void testProcessQuoteRequest_EndToEnd_CombinedAndFiltered() {
        resetOverrides();
        setupIsolatedContext(true);

        RestRequest req = new RestRequest();
        RestResponse res = new RestResponse();
        req.requestURI = '/services/apexrest/QuoteRequestService/';
        req.httpMethod = 'POST';
        req.requestBody = Blob.valueOf(
            '{ "VIN": "' + TEST_VIN + '", "Vehicle_Mileage_at_Contract_Inception": 11461, "Original_State": "CA", "Client": "Endurance" }'
        );
        RestContext.request = req;
        RestContext.response = res;

        Test.startTest();
        QuoteService.processQuoteRequest();

        QuoteService.ResponseGenerator combinedRes =
            (QuoteService.ResponseGenerator) JSON.deserialize(
                res.responseBody.toString(),
                QuoteService.ResponseGenerator.class
            );
        System.assertEquals(200, combinedRes.status);
        System.assertEquals('', combinedRes.error);
        System.assertEquals('Endurance', combinedRes.payload.Client);
        System.assertEquals(2, combinedRes.quotes.size(), 'Combined run should return both UpTo and AddOn quotes.');
        // First quote should be UpTo (48 months) followed by AddOn (36 months)
        System.assertEquals(48, combinedRes.quotes[0].Contract_Term_Months);
        System.assertEquals(36, combinedRes.quotes[1].Contract_Term_Months);
        // 500 base + 225 surcharge (Turbo 150 + AWD 75) + 100 admin + 25 comm + 10 tax = 860
        System.assertEquals(860.00, combinedRes.quotes[1].Net_Dealer_Cost);

        // Single mode via body param
        req.requestBody = Blob.valueOf(
            '{ "VIN": "' + TEST_VIN + '", "Vehicle_Mileage_at_Contract_Inception": 11461, "Original_State": "CA", "Client": "Endurance", "UpToorAddOn": "AddOn" }'
        );
        QuoteService.processQuoteRequest();
        QuoteService.ResponseGenerator addOnRes =
            (QuoteService.ResponseGenerator) JSON.deserialize(
                res.responseBody.toString(),
                QuoteService.ResponseGenerator.class
            );
        System.assertEquals(200, addOnRes.status);
        System.assertEquals(1, addOnRes.quotes.size());
        System.assertEquals(36, addOnRes.quotes[0].Contract_Term_Months);

        // Single mode via query param
        RestRequest queryReq = new RestRequest();
        RestResponse queryRes = new RestResponse();
        queryReq.requestURI = '/services/apexrest/QuoteRequestService/';
        queryReq.httpMethod = 'POST';
        queryReq.params.put('UpToOrAddOn', 'UpTo');
        queryReq.requestBody = Blob.valueOf(
            '{ "VIN": "' + TEST_VIN + '", "Vehicle_Mileage_at_Contract_Inception": 11461, "Original_State": "TX", "Client": "Protection Direct" }'
        );
        RestContext.request = queryReq;
        RestContext.response = queryRes;

        QuoteService.processQuoteRequest();
        Test.stopTest();

        QuoteService.ResponseGenerator upToRes =
            (QuoteService.ResponseGenerator) JSON.deserialize(
                queryRes.responseBody.toString(),
                QuoteService.ResponseGenerator.class
            );
        System.assertEquals(200, upToRes.status);
        System.assertEquals(1, upToRes.quotes.size());
        System.assertEquals(48, upToRes.quotes[0].Contract_Term_Months);
    }

    @isTest
    static void testStateValidationErrors_InactiveAndMissingState() {
        resetOverrides();
        setupIsolatedContext(true);

        RestRequest req = new RestRequest();
        RestResponse res = new RestResponse();
        req.requestURI = '/services/apexrest/QuoteRequestService/';
        req.httpMethod = 'POST';
        RestContext.request = req;
        RestContext.response = res;

        Test.startTest();
        // Inactive state NY
        req.requestBody = Blob.valueOf(
            '{ "VIN": "' + TEST_VIN + '", "Vehicle_Mileage_at_Contract_Inception": 11461, "Original_State": "NY", "Client": "Endurance" }'
        );
        QuoteService.processQuoteRequest();
        Map<String, Object> inactiveRes = (Map<String, Object>) JSON.deserializeUntyped(res.responseBody.toString());
        System.assertEquals(400, Integer.valueOf(inactiveRes.get('status')));
        System.assert(((String) inactiveRes.get('error')).contains('inactive or restricted'));

        // Unlisted state FL
        req.requestBody = Blob.valueOf(
            '{ "VIN": "' + TEST_VIN + '", "Vehicle_Mileage_at_Contract_Inception": 11461, "Original_State": "FL", "Client": "Endurance" }'
        );
        QuoteService.processQuoteRequest();
        Map<String, Object> missingRes = (Map<String, Object>) JSON.deserializeUntyped(res.responseBody.toString());
        System.assertEquals(400, Integer.valueOf(missingRes.get('status')));
        System.assert(((String) missingRes.get('error')).contains('not on the State Set'));
        Test.stopTest();
    }

    @isTest
    static void testErrorResponses_ValidationAndBadPayloads() {
        resetOverrides();
        setupIsolatedContext(false);

        RestRequest req = new RestRequest();
        RestResponse res = new RestResponse();
        req.requestURI = '/services/apexrest/QuoteRequestService/';
        req.httpMethod = 'POST';
        RestContext.request = req;
        RestContext.response = res;

        Test.startTest();
        // Missing required field (null integer)
        req.requestBody = Blob.valueOf('{ "VIN": "", "Vehicle_Mileage_at_Contract_Inception": null, "Original_State": "", "Client": "" }');
        QuoteService.processQuoteRequest();
        Map<String, Object> nullRes = (Map<String, Object>) JSON.deserializeUntyped(res.responseBody.toString());
        System.assertEquals(400, Integer.valueOf(nullRes.get('status')));
        System.assertEquals('Null value received for required field', (String) nullRes.get('error'));

        // Bad type (empty string for integer)
        req.requestBody = Blob.valueOf('{ "VIN": "' + TEST_VIN + '", "Vehicle_Mileage_at_Contract_Inception": "", "Original_State": "CA", "Client": "Endurance" }');
        QuoteService.processQuoteRequest();
        Map<String, Object> badTypeRes = (Map<String, Object>) JSON.deserializeUntyped(res.responseBody.toString());
        System.assertEquals(400, Integer.valueOf(badTypeRes.get('status')));
        System.assertEquals('Bad Request. Please send request with correct data type.', (String) badTypeRes.get('error'));

        // Invalid JSON
        req.requestBody = Blob.valueOf('not-json');
        QuoteService.processQuoteRequest();
        Map<String, Object> badJsonRes = (Map<String, Object>) JSON.deserializeUntyped(res.responseBody.toString());
        System.assertEquals(400, Integer.valueOf(badJsonRes.get('status')));

        // Null body
        req.requestBody = null;
        QuoteService.processQuoteRequest();
        Map<String, Object> nullBodyRes = (Map<String, Object>) JSON.deserializeUntyped(res.responseBody.toString());
        System.assertEquals(400, Integer.valueOf(nullBodyRes.get('status')));

        // Unsupported client
        req.requestBody = Blob.valueOf('{ "VIN": "' + TEST_VIN + '", "Vehicle_Mileage_at_Contract_Inception": 11461, "Original_State": "CA", "Client": "UnsupportedTestClient" }');
        QuoteService.processQuoteRequest();
        Map<String, Object> unsupportedRes = (Map<String, Object>) JSON.deserializeUntyped(res.responseBody.toString());
        System.assertEquals(400, Integer.valueOf(unsupportedRes.get('status')));

        try {
            QuoteService.calculateQuotes(null);
            System.assert(false, 'Expected QuoteConfigurationException for null request.');
        } catch (QuoteService.QuoteConfigurationException ex) {
            System.assertEquals('Quote request cannot be null.', ex.getMessage());
        }
        Test.stopTest();
    }

    @isTest
    static void testDirectLookupMethods_AndLiveQueryFallback() {
        resetOverrides();
        setupIsolatedContext(true);

        Test.startTest();
        QuoteService.setup(createReq('Endurance', 'CA', 'AddOn'));
        System.assert(QuoteService.responseMap.containsKey('129'));
        System.assertEquals('C1', QuoteService.responseMap.get('129').get('class'));
        System.assertEquals('MockCarrier', QuoteService.responseMap.get('129').get('Carrier'));
        System.assertEquals('30', QuoteService.responseMap.get('129').get('ValidationDays'));
        System.assertEquals(1, QuoteService.responseMapList.get('129').size());

        // Exercise rateCostLookup directly
        QuoteService.responseMapList.clear();
        QuoteService.rateCostLookup('UpTo');
        System.assertEquals(1, QuoteService.responseMapList.get('129').size());

        // Exercise fetchMetadatabyTableName
        DecisionMatrixMapping__mdt foundMap = QuoteService.fetchMetadatabyTableName('Test Rate Set', 'Standard Used');
        System.assertEquals(RATE_MATRIX, foundMap.Decision_Matrix_Name__c);

        // Exercise live matrix SOQL path safely when testVersionIdByMatrixName is cleared
        QuoteService.testVersionIdByMatrixName = null;
        try {
            QuoteService.dealerCodeLookup('Endurance');
            System.assert(false, 'Expected QuoteConfigurationException when no matrices exist in isolated test.');
        } catch (QuoteService.QuoteConfigurationException ex) {
            System.assert(ex.getMessage().contains('Auto Dealer Lookup Matrix'));
        }
        Test.stopTest();
    }

    @isTest
    static void testSurchargeRateClassFiltering_AndOptionsAndExtendedEligibility() {
        resetOverrides();
        setupIsolatedContext(true);

        // Replace surcharge rows with RateClassList-partitioned Turbo rows, Extended Eligibility, and 1 Ton
        QuoteService.testRowsByVersionId.put(
            V_SURCHARGE,
            new List<CalculationMatrixRow>{
                new CalculationMatrixRow(
                    CalculationMatrixVersionId = V_SURCHARGE,
                    InputData = '{"CoverageName":"Standard Used","SurchargeName":"Turbo","MinVehicleMiles":0,"MinVehicleAge":0,"RateClassList":"1"}',
                    OutputData = '{"MaxVehicleMiles":200000,"MaxVehicleAge":20,"SurchargeCost":150}'
                ),
                new CalculationMatrixRow(
                    CalculationMatrixVersionId = V_SURCHARGE,
                    InputData = '{"CoverageName":"Standard Used","SurchargeName":"Turbo","MinVehicleMiles":0,"MinVehicleAge":0,"RateClassList":"2"}',
                    OutputData = '{"MaxVehicleMiles":200000,"MaxVehicleAge":20,"SurchargeCost":150}'
                ),
                new CalculationMatrixRow(
                    CalculationMatrixVersionId = V_SURCHARGE,
                    InputData = '{"CoverageName":"Standard Used","SurchargeName":"Turbo","MinVehicleMiles":0,"MinVehicleAge":0,"RateClassList":"C1"}',
                    OutputData = '{"MaxVehicleMiles":200000,"MaxVehicleAge":20,"SurchargeCost":150}'
                ),
                new CalculationMatrixRow(
                    CalculationMatrixVersionId = V_SURCHARGE,
                    InputData = '{"CoverageName":"Standard Used","SurchargeName":"Extended Eligibility 12-24k","MinVehicleMiles":0,"MinVehicleAge":0,"RateClassList":"C1"}',
                    OutputData = '{"MaxVehicleMiles":24000,"MaxVehicleAge":20,"SurchargeCost":125}'
                ),
                new CalculationMatrixRow(
                    CalculationMatrixVersionId = V_SURCHARGE,
                    InputData = '{"CoverageName":"Standard Used","SurchargeName":"1 Ton","MinVehicleMiles":0,"MinVehicleAge":0}',
                    OutputData = '{"MaxVehicleMiles":200000,"MaxVehicleAge":20,"SurchargeCost":50}'
                )
            }
        );

        QuoteService.testRowsByVersionId.put(
            V_OPTION,
            new List<CalculationMatrixRow>{
                new CalculationMatrixRow(
                    CalculationMatrixVersionId = V_OPTION,
                    InputData = '{"CoverageName":"Standard Used","OptionName":"Commercial Use","MinVehicleMiles":0,"MinVehicleAge":0,"MinTermMonths":0,"MinTermMiles":0}',
                    OutputData = '{"MaxVehicleMiles":200000,"MaxVehicleAge":20,"MaxTermMonths":999,"MaxTermMiles":999999,"OptionCost":250}'
                ),
                new CalculationMatrixRow(
                    CalculationMatrixVersionId = V_OPTION,
                    InputData = '{"CoverageName":"Standard Used","OptionName":"Maintenance","MinVehicleMiles":0,"MinVehicleAge":0,"MinTermMonths":0,"MinTermMiles":0}',
                    OutputData = '{"MaxVehicleMiles":200000,"MaxVehicleAge":20,"MaxTermMonths":999,"MaxTermMiles":999999,"OptionCost":90}'
                )
            }
        );

        VIN_Detail__c detail = [SELECT Id, TRK_TNG_RAT_CD__c FROM VIN_Detail__c WHERE VIN_SIGNI_PATTRN_MASK__c = :TEST_SQUISH LIMIT 1];
        detail.TRK_TNG_RAT_CD__c = 'D';
        update detail;

        Account clientAcc = [SELECT Id FROM Account WHERE Name = 'Endurance' LIMIT 1];
        insert new Allocation_Code__c(
            Name = '8004',
            Client__c = clientAcc.Id,
            Product__c = 'Marathon MBI',
            Coverage_Level__c = 'Standard Used',
            Insurance_Carrier__c = 'Include All',
            States__c = 'Include All',
            Term_Months__c = 'Include All',
            Allocation_Amount__c = '10',
            Option__c = 'Maintenance',
            Descriptor__c = 'Maintenance Admin Fee',
            Start_Date__c = Date.today().addDays(-1)
        );

        Test.startTest();
        // Without Option_1: Maintenance allocation ($10) must NOT apply; Turbo applies once (not 3x); Extended Eligibility 12-24k and 1 Ton apply
        QuoteService.EnduranceRequest reqNoOpt = createReq('Endurance', 'CA', 'AddOn');
        reqNoOpt.Vehicle_Mileage_at_Contract_Inception = 12561;
        reqNoOpt.Option_1 = '';
        QuoteService.ResponseGenerator resNoOpt = QuoteService.calculateQuotes(reqNoOpt);
        System.assertEquals(1, resNoOpt.quotes.size());
        System.assertEquals('Turbo;Extended Eligibility 12-24k;1 Ton', resNoOpt.quotes[0].Surcharges);
        // 500 base + (150 Turbo + 125 ExtElig + 50 1Ton) + 100 admin + 25 comm + 10 tax = 960
        System.assertEquals(960.00, resNoOpt.quotes[0].Net_Dealer_Cost);

        // With Option_1 = 'Commercial Use;Maintenance': +250 +90 option costs and +10 Maintenance Admin Fee allocation
        QuoteService.EnduranceRequest reqWithOpt = createReq('Endurance', 'CA', 'AddOn');
        reqWithOpt.Vehicle_Mileage_at_Contract_Inception = 12561;
        reqWithOpt.Option_1 = 'Commercial Use;Maintenance';
        QuoteService.ResponseGenerator resWithOpt = QuoteService.calculateQuotes(reqWithOpt);
        System.assertEquals(1, resWithOpt.quotes.size());
        System.assertEquals(1310.00, resWithOpt.quotes[0].Net_Dealer_Cost);
        Test.stopTest();
    }

    @isTest
    static void testMultiValueTermAllocation_AndFutureModelYearClampedToZero() {
        resetOverrides();
        setupIsolatedContext(true);

        VIN_Detail__c detail = [SELECT Id, MDL_YR__c FROM VIN_Detail__c WHERE VIN_SIGNI_PATTRN_MASK__c = :TEST_SQUISH LIMIT 1];
        detail.MDL_YR__c = String.valueOf(System.today().year() + 1);
        update detail;

        Account clientAcc = [SELECT Id FROM Account WHERE Name = 'Endurance' LIMIT 1];
        insert new Allocation_Code__c(
            Name = '8005',
            Client__c = clientAcc.Id,
            Product__c = 'Marathon MBI',
            Coverage_Level__c = 'Standard Used',
            Insurance_Carrier__c = 'Include All',
            States__c = 'Include All',
            Term_Months__c = '36;48',
            Allocation_Amount__c = '15',
            Option__c = 'Include All',
            Descriptor__c = 'Multi-Term Fee',
            Start_Date__c = Date.today().addDays(-1)
        );

        Test.startTest();
        QuoteService.ResponseGenerator res = QuoteService.calculateQuotes(createReq('Endurance', 'CA', null));
        System.assertEquals(2, res.quotes.size(), 'Future model year should clamp age to 0 and return both UpTo and AddOn quotes.');
        // UpTo (48 mo): 700 base + 225 surcharge (150 Turbo + 75 AWD) + 100 admin + 15 multi-term + 30 comm + 15 tax = 1085
        System.assertEquals(1085.00, res.quotes[0].Net_Dealer_Cost);
        // AddOn (36 mo): 500 base + 225 surcharge + 100 admin + 15 multi-term + 25 comm + 10 tax = 875
        System.assertEquals(875.00, res.quotes[1].Net_Dealer_Cost);
        Test.stopTest();
    }

    private static QuoteService.EnduranceRequest createReq(String client, String state, String mode) {
        QuoteService.EnduranceRequest r = new QuoteService.EnduranceRequest();
        r.VIN = TEST_VIN;
        r.Vehicle_Mileage_at_Contract_Inception = 11461;
        r.Original_State = state;
        r.Client = client;
        r.UpToorAddOn = mode;
        return r;
    }

    public class MultiEndpointMock implements HttpCalloutMock {
        public HTTPResponse respond(HTTPRequest req) {
            String endpoint = req.getEndpoint();
            String body = '{"rows":[]}';

            if (endpoint.contains(String.valueOf(V_DEALER))) {
                body = '{"rows":[{"rowData":{"DealerProgramId":"129","ClientAllocationTables":"Endurance Auto - Marathon MBI","RateSet":"Test Rate Set","CoverageLevel":"Standard Used","ClassGuide":"Test Class Guide","OptionSets":"Test Option Set","Product":"Marathon MBI","Client":"Endurance","SurchargeSets":"Test Surcharge Set","StateSet":"Test State Set"}},{"rowData":{"DealerProgramId":"229","ClientAllocationTables":"Protection Direct - Marathon MBI","RateSet":"Test Rate Set","CoverageLevel":"Standard Used","ClassGuide":"Test Class Guide","OptionSets":"Test Option Set","Product":"Marathon MBI","Client":"Protection Direct","SurchargeSets":"N/A","StateSet":"Test State Set"}}]}';
            } else if (endpoint.contains(String.valueOf(V_GUIDE))) {
                body = '{"rows":[{"rowData":{"Client":"Endurance","CoverageLevel":"Standard Used","Product":"Marathon MBI","StateSet":"Test State Set"}},{"rowData":{"Client":"Protection Direct","CoverageLevel":"Standard Used","Product":"Marathon MBI","StateSet":"Test State Set"}}]}';
            } else if (endpoint.contains(String.valueOf(V_COVERAGE))) {
                body = '{"rows":[{"rowData":{"CoverageLevel":"Standard Used","Product":"Marathon MBI","ValidationDays":"30","ValidationMiles":"1000","PurchaseType":"Used","IsActive":true}}]}';
            }

            HTTPResponse res = new HTTPResponse();
            res.setHeader('Content-Type', 'application/json');
            res.setBody(body);
            res.setStatusCode(200);
            return res;
        }
    }
}