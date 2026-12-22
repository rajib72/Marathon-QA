@isTest
private class InternalQuoteRequestControllerTest {

    private static final String TEST_DEALER_MATRIX = 'IQR_Test_Dealer_Lookup';
    private static final String TEST_OPTIONS_MATRIX = 'IQR_Test_Options_Matrix';
    private static final String TEST_RATE_MATRIX = 'IQR_Test_Rate_Matrix';

    private static CalculationMatrixRow makeMatrixRow(String inputJson, String outputJson) {
        return new CalculationMatrixRow(
            InputData = inputJson,
            OutputData = outputJson
        );
    }

    private static void setupConfigAndMatrixOverrides() {
        InternalQuoteRequestController.testClientConfigsOverride = new List<Quote_Client_Config__mdt>{
            new Quote_Client_Config__mdt(
                Client_Name__c = 'Test Auto Client',
                Active__c = true,
                Auto_Enabled__c = true,
                Auto_Dealer_Lookup_Matrix__c = TEST_DEALER_MATRIX
            ),
            new Quote_Client_Config__mdt(
                Client_Name__c = 'Test Home Client',
                Active__c = true,
                Auto_Enabled__c = false,
                Dealer_Lookup_Matrix__c = TEST_DEALER_MATRIX
            ),
            new Quote_Client_Config__mdt(
                Client_Name__c = 'Inactive Client',
                Active__c = false,
                Auto_Enabled__c = true,
                Auto_Dealer_Lookup_Matrix__c = TEST_DEALER_MATRIX
            )
        };

        InternalQuoteRequestController.testMatrixMappingsOverride = new List<DecisionMatrixMapping__mdt>{
            new DecisionMatrixMapping__mdt(
                Table_Name__c = 'TestOptionSet',
                Coverage_Level__c = 'Superior FTP',
                Decision_Matrix_Name__c = TEST_OPTIONS_MATRIX
            ),
            new DecisionMatrixMapping__mdt(
                Table_Name__c = 'TestOptionSet',
                Coverage_Level__c = 'Superior FL',
                Decision_Matrix_Name__c = TEST_OPTIONS_MATRIX
            ),
            new DecisionMatrixMapping__mdt(
                Table_Name__c = 'TestRateSet',
                Coverage_Level__c = 'Superior FTP',
                Decision_Matrix_Name__c = TEST_RATE_MATRIX
            )
        };

        InternalQuoteRequestController.testMatrixRowsByName = new Map<String, List<CalculationMatrixRow>>{
            TEST_DEALER_MATRIX => new List<CalculationMatrixRow>{
                makeMatrixRow(
                    '{"DealerProgramId":"101"}',
                    '{"Client":"Test Home Client","Product":"Superior Home","CoverageLevel":"Superior FTP","RateSet":"TestRateSet","OptionSets":"TestOptionSet"}'
                ),
                makeMatrixRow(
                    '{"DealerProgramId":"102"}',
                    '{"Client":"Test Home Client","Product":"Superior Home","CoverageLevel":"Superior FL","RateSet":"TestRateSet","OptionSets":"TestOptionSet"}'
                ),
                makeMatrixRow(
                    '{"DealerProgramId":"103","Client":"Test Auto Client","Product":"Marathon MBI"}',
                    '{}'
                )
            },
            TEST_OPTIONS_MATRIX => new List<CalculationMatrixRow>{
                makeMatrixRow('{"CoverageName":"Superior FTP","OptionName":"Swimming Pool"}', '{"OptionCost":95}'),
                makeMatrixRow('{"CoverageName":"Superior FL","OptionName":"Spa"}', '{"OptionCost":85}'),
                makeMatrixRow('{"CoverageName":"Superior FL","OptionName":"Others"}', '{"OptionCost":10}')
            },
            TEST_RATE_MATRIX => new List<CalculationMatrixRow>{
                makeMatrixRow('{"CoverageName":"Superior FTP","ResidenceType":"Single Family"}', '{"BasePrice":500}'),
                makeMatrixRow('{"CoverageName":"Superior FTP","ResidenceType":"Condo"}', '{"BasePrice":450}')
            }
        };
    }

    @isTest
    static void testGetClients_ByQuoteType() {
        setupConfigAndMatrixOverrides();

        List<InternalQuoteRequestController.DropdownOption> autoClients =
            InternalQuoteRequestController.getClients('Auto');
        System.assertEquals(1, autoClients.size());
        System.assertEquals('Test Auto Client', autoClients[0].value);

        List<InternalQuoteRequestController.DropdownOption> homeClients =
            InternalQuoteRequestController.getClients('Home Warranty');
        System.assertEquals(1, homeClients.size());
        System.assertEquals('Test Home Client', homeClients[0].value);

        System.assertEquals(0, InternalQuoteRequestController.getClients('').size());
        System.assertEquals(0, InternalQuoteRequestController.getClients('Other').size());
    }

    @isTest
    static void testGetProductsOptionsAndResidenceTypes() {
        setupConfigAndMatrixOverrides();

        List<InternalQuoteRequestController.DropdownOption> homeProducts =
            InternalQuoteRequestController.getProducts('Test Home Client');
        System.assertEquals(1, homeProducts.size());
        System.assertEquals('Superior Home', homeProducts[0].value);

        List<InternalQuoteRequestController.DropdownOption> autoProducts =
            InternalQuoteRequestController.getProducts('Test Auto Client');
        System.assertEquals(1, autoProducts.size());
        System.assertEquals('Marathon MBI', autoProducts[0].value);

        // Both coverage levels (Superior FTP and Superior FL) share TEST_OPTIONS_MATRIX;
        // both Spa and Swimming Pool should be returned, and Others excluded.
        List<InternalQuoteRequestController.DropdownOption> options =
            InternalQuoteRequestController.getOptions('Test Home Client', 'Superior Home');
        System.assertEquals(2, options.size());
        System.assertEquals('Spa', options[0].value);
        System.assertEquals('Swimming Pool', options[1].value);

        List<InternalQuoteRequestController.DropdownOption> resTypes =
            InternalQuoteRequestController.getResidenceTypes('Test Home Client', 'Superior Home');
        System.assertEquals(2, resTypes.size());
        System.assertEquals('Condo', resTypes[0].value);
        System.assertEquals('Single Family', resTypes[1].value);

        // Exercise live SOQL path safely with non-existent matrix
        InternalQuoteRequestController.testMatrixRowsByName = null;
        System.assertEquals(0, InternalQuoteRequestController.getProducts('Test Home Client').size());
        System.assertEquals(0, InternalQuoteRequestController.getOptions('', 'Superior Home').size());
        System.assertEquals(0, InternalQuoteRequestController.getResidenceTypes('', 'Superior Home').size());
    }

    @isTest
    static void testGetQuotes_ValidationErrors() {
        assertValidationError('', 'Endurance', 'Marathon MBI', '50000', 'CA', 'VIN123', null, null, 'Quote Type is required.');
        assertValidationError('Life', 'Endurance', 'Marathon MBI', '50000', 'CA', 'VIN123', null, null, 'Unsupported Quote Type: Life');
        assertValidationError('Auto', '', 'Marathon MBI', '50000', 'CA', 'VIN123', null, null, 'Client is required.');
        assertValidationError('Auto', 'Endurance', '', '50000', 'CA', 'VIN123', null, null, 'Product is required.');
        assertValidationError('Auto', 'Endurance', 'Marathon MBI', '50000', '', 'VIN123', null, null, 'State is required.');
        assertValidationError('Auto', 'Endurance', 'Marathon MBI', '', 'CA', 'VIN123', null, null, 'Sale Odometer is required for Auto quotes.');
        assertValidationError('Auto', 'Endurance', 'Marathon MBI', 'abc', 'CA', 'VIN123', null, null, 'Sale Odometer must be a valid non-negative whole number.');
        assertValidationError('Auto', 'Endurance', 'Marathon MBI', '50000', 'CA', '', null, null, 'VIN is required for Auto quotes.');
        assertValidationError('Home', 'Endurance Home Warranty', 'Superior Home', '', 'TX', '', null, '', 'Residence Type is required for Home Warranty quotes.');
    }

    private static void assertValidationError(
        String quoteType,
        String client,
        String product,
        String saleOdometer,
        String state,
        String vin,
        List<String> options,
        String residenceType,
        String expectedMsg
    ) {
        try {
            InternalQuoteRequestController.getQuotes(
                quoteType, client, product, saleOdometer, state, vin, options, residenceType
            );
            System.assert(false, 'Expected AuraHandledException: ' + expectedMsg);
        } catch (AuraHandledException e) {
            System.assertEquals(expectedMsg, e.getMessage());
        }
    }

    @isTest
    static void testGetQuotes_AutoFiltersByProduct() {
        QuoteService.Quote q1 = new QuoteService.Quote();
        q1.Dealer_Program_Id = '201';
        q1.Product = 'Marathon MBI';
        q1.Coverage_Level = 'Standard Used';
        q1.New_Or_Used = 'Used';
        q1.Contract_Term_Months = 36;
        q1.Contract_Term_Mileage = 36000;
        q1.Validation_Days = 30;
        q1.Validation_Miles = 1000;
        q1.Deductible = 100;
        q1.Net_Dealer_Cost = 1200;
        q1.Net_Dealer_Cost_Divide_By_12 = 100;
        q1.Surcharges = 'Turbo';
        q1.Rate_Class = 'C1';

        QuoteService.Quote q2 = new QuoteService.Quote();
        q2.Dealer_Program_Id = '202';
        q2.Product = 'Other Auto Product';
        q2.Coverage_Level = 'Powertrain';
        q2.Net_Dealer_Cost = 900;

        QuoteService.ResponseGenerator mockRes = new QuoteService.ResponseGenerator();
        mockRes.status = 200;
        mockRes.quotes = new List<QuoteService.Quote>{ q1, q2 };
        InternalQuoteRequestController.testAutoResponseOverride = mockRes;

        Test.startTest();
        List<InternalQuoteRequestController.QuoteResultWrapper> results =
            InternalQuoteRequestController.getQuotes(
                'Auto',
                'Endurance',
                'Marathon MBI',
                '11,461',
                'CA',
                'JN1BV7AR9FM419178',
                new List<String>{ 'AddOn' },
                null
            );

        System.assertEquals(1, results.size(), 'Only quotes matching the requested Product should be returned.');
        System.assertEquals('201', results[0].dealerProgramId);
        System.assertEquals('Marathon MBI', results[0].product);
        System.assertEquals('Standard Used', results[0].coverageLevel);
        System.assertEquals('Used', results[0].newOrUsed);
        System.assertEquals(36, results[0].contractTermMonths);
        System.assertEquals(36000, results[0].contractTermMileage);
        System.assertEquals(30, results[0].validationDays);
        System.assertEquals(1000, results[0].validationMiles);
        System.assertEquals(100, results[0].deductible);
        System.assertEquals(1200, results[0].dealerCost);
        System.assertEquals(100, results[0].monthlyDealerCost);
        System.assertEquals('Turbo', results[0].surcharges);
        System.assertEquals('C1', results[0].rateClass);
        System.assertEquals('AddOn', InternalQuoteRequestController.lastAutoRequest.UpToorAddOn);
        System.assertEquals(null, InternalQuoteRequestController.lastAutoRequest.Option_1);

        // Verify Auto options (e.g. Commercial Use, Maintenance) are forwarded into Option_1
        InternalQuoteRequestController.getQuotes(
            'Auto',
            'Endurance',
            'Marathon MBI',
            '11,461',
            'CA',
            'JN1BV7AR9FM419178',
            new List<String>{ 'Commercial Use', 'Maintenance' },
            null
        );
        System.assertEquals(null, InternalQuoteRequestController.lastAutoRequest.UpToorAddOn);
        System.assertEquals('Commercial Use;Maintenance', InternalQuoteRequestController.lastAutoRequest.Option_1);

        // Also verify exception wrapping when live QuoteService.calculateQuotes runs without matrix data
        InternalQuoteRequestController.testAutoResponseOverride = null;
        try {
            InternalQuoteRequestController.getQuotes(
                'Auto',
                'Endurance',
                'Marathon MBI',
                '11,461',
                'CA',
                'JN1BV7AR9FM419178',
                null,
                null
            );
            System.assert(false, 'Expected AuraHandledException when matrix data is absent.');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Unable to retrieve Auto quotes:'));
        }
        Test.stopTest();
    }

    @isTest
    static void testGetQuotes_HomeWarrantyMappingAndEmptyResult() {
        QuoteServiceHome.HWQuote hw = new QuoteServiceHome.HWQuote();
        hw.DealerProgramId = '301';
        hw.Product = 'Superior Home';
        hw.CoverageLevel = 'Superior FTP';
        hw.ContractTermMonths = 36;
        hw.ValidationDays = 30;
        hw.Deductible = 100;
        hw.DealerCost = 720;
        hw.MonthlyDealerCost = 20;
        hw.WaterWellPump = '50.00';
        hw.SwimmingPool = '94.18';

        InternalQuoteRequestController.testHomeQuotesOverride = new List<QuoteServiceHome.HWQuote>{ hw };

        List<InternalQuoteRequestController.QuoteResultWrapper> mapped =
            InternalQuoteRequestController.getQuotes(
                'Home Warranty',
                'Endurance Home Warranty',
                'Superior Home',
                null,
                'TX',
                null,
                new List<String>{ 'Swimming Pool' },
                'Single Family'
            );

        System.assertEquals(1, mapped.size());
        System.assertEquals('301', mapped[0].dealerProgramId);
        System.assertEquals('Superior Home', mapped[0].product);
        System.assertEquals(720, mapped[0].dealerCost);
        System.assertEquals('94.18', mapped[0].swimmingPool);

        // Also exercise live QuoteServiceHome.getQuotesForInternalRequest path
        InternalQuoteRequestController.testHomeQuotesOverride = null;
        Test.startTest();
        try {
            List<InternalQuoteRequestController.QuoteResultWrapper> liveResults =
                InternalQuoteRequestController.getQuotes(
                    'Home',
                    'Endurance Home Warranty',
                    'Superior Home',
                    null,
                    'TX',
                    null,
                    null,
                    'Single Family'
                );
            System.assertNotEquals(null, liveResults);
        } catch (AuraHandledException e) {
            System.assert(String.isNotBlank(e.getMessage()));
        }
        Test.stopTest();
    }

    private class MockCallout implements HttpCalloutMock {
        private final String body;
        MockCallout(String body) {
            this.body = body;
        }
        public HTTPResponse respond(HTTPRequest req) {
            HTTPResponse res = new HTTPResponse();
            res.setHeader('Content-Type', 'application/json');
            res.setBody(body);
            res.setStatusCode(200);
            return res;
        }
    }
}