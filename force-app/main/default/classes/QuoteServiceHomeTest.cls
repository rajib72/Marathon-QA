@isTest
public class QuoteServiceHomeTest {

    private static final String DEALER_MATRIX   = 'QSH_Dealer_Matrix';
    private static final String STATE_MATRIX    = 'QSH_State_Matrix';
    private static final String COVERAGE_MATRIX = 'QSH_Coverage_Matrix';
    private static final String RATE_MATRIX     = 'QSH_Rate_Matrix';

    // ---------- helpers ----------

    private static Quote_Client_Config__mdt makeConfig() {
        return new Quote_Client_Config__mdt(
            Client_Name__c = 'QSH Test Client',
            Active__c = true,
            Allocation_Enabled__c = false,
            Allow_12_Month_Quotes__c = false,
            Allow_M2M__c = false,
            Dealer_Lookup_Matrix__c = DEALER_MATRIX,
            Coverage_Matrix__c = COVERAGE_MATRIX,
            State_Matrix__c = STATE_MATRIX,
            Default_Contract_Term__c = 36,
            Default_Validation_Days__c = 30
        );
    }

    private static String invoke(String body) {
        RestRequest req = new RestRequest();
        RestResponse res = new RestResponse();
        req.requestUri = '/services/apexrest/QuoteRequestServiceHome/';
        req.httpMethod = 'POST';
        req.requestBody = Blob.valueOf(body);
        RestContext.request = req;
        RestContext.response = res;

        Test.startTest();
        QuoteServiceHome.processQuoteRequest();
        Test.stopTest();

        return res.responseBody.toString();
    }

    private static String body(String client, String state, String residence) {
        return '{"Client":"' + client + '","OriginalState":"' + state
             + '","ResidenceType":"' + residence + '"}';
    }

    private static void resetMaps() {
        QuoteServiceHome.responseMap = new Map<String, Map<String,String>>();
        QuoteServiceHome.responseMapList = new Map<String, List<Map<String,String>>>();
        QuoteServiceHome.dealerOptionCostsByTerm = new Map<String, Map<String, Map<String,String>>>();
        QuoteServiceHome.hwMap = new Map<String,String>();
        QuoteServiceHome.stateSetMatrixSet = new Set<String>();
        QuoteServiceHome.testMatrixNameOverride = '';
        QuoteServiceHome.testUseInjectedConfig = false;
        QuoteServiceHome.testPreserveSeededMaps = false;
        QuoteServiceHome.testRunSetup = false;
    }

    private static Map<String,String> options() {
        return new Map<String,String>{
            'Water Well Pump' => '50', 'Refrigerator Ice Maker' => '30',
            'Stand-Alone Ice Maker' => '20', 'Secondary Refrigerator' => '25',
            'Secondary Freezer' => '15', 'Swimming Pool' => '60', 'Spa' => '40',
            'Clothes Washer/Dryer' => '35', 'Central Vac' => '10',
            'Garage Door Opener' => '12'
        };
    }

    private static Map<String,String> rate(String term, String price, String reserve, String ded) {
        Map<String,String> m = new Map<String,String>();
        if (term != null)    m.put('TermMonths', term);
        if (price != null)   m.put('BasePrice', price);
        if (reserve != null) m.put('BaseReserve', reserve);
        if (ded != null)     m.put('Deductible', ded);
        return m;
    }

    // ---------- processQuoteRequest: validation / error paths ----------

    @isTest static void testBlankRequiredFields() {
        String raw = invoke('{"Client":"","OriginalState":"","ResidenceType":""}');
        Map<String, Object> res = (Map<String, Object>) JSON.deserializeUntyped(raw);
        System.assertEquals(400, Integer.valueOf(res.get('status')));
    }

    @isTest static void testInvalidJson() {
        String raw = invoke('not json');
        Map<String, Object> res = (Map<String, Object>) JSON.deserializeUntyped(raw);
        System.assertEquals(400, Integer.valueOf(res.get('status')));
    }

    @isTest static void testUnsupportedClient() {
        String raw = invoke(body('No Such Client ZZZ', 'FL', 'Single Family'));
        Map<String, Object> res = (Map<String, Object>) JSON.deserializeUntyped(raw);
        System.assertEquals(400, Integer.valueOf(res.get('status')));
        System.assertEquals('Unsupported or inactive client', res.get('error'));
    }

    @isTest static void testInactiveConfig() {
        resetMaps();
        Quote_Client_Config__mdt c = makeConfig();
        c.Active__c = false;
        QuoteServiceHome.clientConfig = c;
        QuoteServiceHome.testUseInjectedConfig = true;
        String raw = invoke(body('QSH Test Client', 'FL', 'Single Family'));
        Map<String, Object> res = (Map<String, Object>) JSON.deserializeUntyped(raw);
        System.assertEquals(400, Integer.valueOf(res.get('status')));
    }

    @isTest static void testMissingDealerMatrixConfig() {
        resetMaps();
        Quote_Client_Config__mdt c = makeConfig();
        c.Dealer_Lookup_Matrix__c = '';
        QuoteServiceHome.clientConfig = c;
        QuoteServiceHome.testUseInjectedConfig = true;
        String raw = invoke(body('QSH Test Client', 'FL', 'Single Family'));
        Map<String, Object> res = (Map<String, Object>) JSON.deserializeUntyped(raw);
        System.assertEquals(400, Integer.valueOf(res.get('status')));
    }

    @isTest static void testMissingCoverageMatrixConfig() {
        resetMaps();
        Quote_Client_Config__mdt c = makeConfig();
        c.Coverage_Matrix__c = '';
        QuoteServiceHome.clientConfig = c;
        QuoteServiceHome.testUseInjectedConfig = true;
        String raw = invoke(body('QSH Test Client', 'FL', 'Single Family'));
        Map<String, Object> res = (Map<String, Object>) JSON.deserializeUntyped(raw);
        System.assertEquals(400, Integer.valueOf(res.get('status')));
    }

    @isTest static void testMissingStateMatrixConfig() {
        resetMaps();
        Quote_Client_Config__mdt c = makeConfig();
        c.State_Matrix__c = '';
        QuoteServiceHome.clientConfig = c;
        QuoteServiceHome.testUseInjectedConfig = true;
        String raw = invoke(body('QSH Test Client', 'FL', 'Single Family'));
        Map<String, Object> res = (Map<String, Object>) JSON.deserializeUntyped(raw);
        System.assertEquals(400, Integer.valueOf(res.get('status')));
    }

    @isTest static void testNoQuotesAvailable() {
        resetMaps();
        QuoteServiceHome.clientConfig = makeConfig();
        QuoteServiceHome.testUseInjectedConfig = true;
        String raw = invoke(body('QSH Test Client', 'FL', 'Single Family'));
        Map<String, Object> res = (Map<String, Object>) JSON.deserializeUntyped(raw);
        System.assertEquals(400, Integer.valueOf(res.get('status')));
        System.assertEquals('No quotes available for the requested criteria.', res.get('error'));
    }

    // ---------- processQuoteRequest: success paths ----------

    @isTest static void testSuccessFL_12MonthSkipped_Dedup_Fallbacks() {
        resetMaps();
        QuoteServiceHome.clientConfig = makeConfig();
        QuoteServiceHome.testUseInjectedConfig = true;
        QuoteServiceHome.testPreserveSeededMaps = true;

        QuoteServiceHome.responseMap.put('D001', new Map<String,String>{
            'Product' => 'Superior Home', 'CoverageLevel' => 'Superior FL', 'ValidationDays' => '45'
        });
        QuoteServiceHome.responseMapList.put('D001', new List<Map<String,String>>{
            rate('36', '1000', null, '100'),
            rate('36', '1000', null, '100'),      // duplicate -> removed
            rate('12', '500',  null, '100'),      // skipped (12 months disabled)
            rate('24', null,   '400', null)       // BaseReserve path, no deductible, '36' option fallback
        });
        QuoteServiceHome.dealerOptionCostsByTerm.put('D001',
            new Map<String, Map<String,String>>{ '36' => options() });

        QuoteServiceHome.responseMap.put('D002', new Map<String,String>{
            'Product' => 'Superior Home', 'CoverageLevel' => ''
        });
        QuoteServiceHome.responseMapList.put('D002', new List<Map<String,String>>{ rate('36','900',null,'0') });

        QuoteServiceHome.responseMap.put('D003', new Map<String,String>{
            'Product' => 'Superior Home', 'CoverageLevel' => 'Superior IO'   // wrong for FL
        });
        QuoteServiceHome.responseMapList.put('D003', new List<Map<String,String>>{ rate('36','900',null,'0') });

        QuoteServiceHome.responseMap.put('D004', new Map<String,String>{
            'Product' => 'Superior Home', 'CoverageLevel' => 'Superior FL'   // no rate list
        });

        String raw = invoke(body('QSH Test Client', 'FL', 'Single Family'));
        QuoteServiceHome.HWResponse res = (QuoteServiceHome.HWResponse) JSON.deserialize(raw, QuoteServiceHome.HWResponse.class);
        System.assertEquals(200, res.status);
        System.assertEquals(2, res.quotes.size(), '12-month and duplicate quotes should be filtered out.');
    }

    @isTest static void testSuccessFL_12MonthAllowed() {
        resetMaps();
        Quote_Client_Config__mdt c = makeConfig();
        c.Allow_12_Month_Quotes__c = true;
        QuoteServiceHome.clientConfig = c;
        QuoteServiceHome.testUseInjectedConfig = true;
        QuoteServiceHome.testPreserveSeededMaps = true;

        QuoteServiceHome.responseMap.put('D001', new Map<String,String>{
            'Product' => 'Superior Home', 'CoverageLevel' => 'Superior FL', 'ValidationDays' => '30'
        });
        QuoteServiceHome.responseMapList.put('D001', new List<Map<String,String>>{
            rate('12', '500', null, '100'), rate('36', '900', null, '100')
        });

        String raw = invoke(body('QSH Test Client', 'FL', 'Single Family'));
        QuoteServiceHome.HWResponse res = (QuoteServiceHome.HWResponse) JSON.deserialize(raw, QuoteServiceHome.HWResponse.class);
        System.assertEquals(200, res.status);
        System.assertEquals(2, res.quotes.size(), 'Both 12-month and 36-month quotes should be returned.');
    }

    @isTest static void testSuccessTX_M2M_DefaultsAndOptionFallbacks() {
        resetMaps();
        Quote_Client_Config__mdt c = makeConfig();
        c.Allow_M2M__c = true;
        QuoteServiceHome.clientConfig = c;
        QuoteServiceHome.testUseInjectedConfig = true;
        QuoteServiceHome.testPreserveSeededMaps = true;

        QuoteServiceHome.responseMap.put('M2M1', new Map<String,String>{
            'Product' => 'Superior M2M Home', 'CoverageLevel' => 'Superior M2M FTP', 'ValidationDays' => '30'
        });
        QuoteServiceHome.responseMapList.put('M2M1', new List<Map<String,String>>{ rate('36','150',null,'100') });
        QuoteServiceHome.dealerOptionCostsByTerm.put('M2M1',
            new Map<String, Map<String,String>>{ '1' => options() });

        QuoteServiceHome.responseMap.put('P2', new Map<String,String>{
            'Product' => 'Superior Home', 'CoverageLevel' => 'Superior FTP'   // default validation days
        });
        QuoteServiceHome.responseMapList.put('P2', new List<Map<String,String>>{ rate(null,'700',null,'50') });
        QuoteServiceHome.dealerOptionCostsByTerm.put('P2',
            new Map<String, Map<String,String>>{ '1' => options() });

        QuoteServiceHome.responseMap.put('P3', new Map<String,String>{
            'Product' => 'Superior Home', 'CoverageLevel' => 'Superior FTP', 'ValidationDays' => '30'
        });
        QuoteServiceHome.responseMapList.put('P3', new List<Map<String,String>>{ rate('24','800',null,'50') });
        QuoteServiceHome.dealerOptionCostsByTerm.put('P3',
            new Map<String, Map<String,String>>{ '12' => options() });

        QuoteServiceHome.responseMap.put('P4', new Map<String,String>{
            'Product' => 'Superior Home', 'CoverageLevel' => 'Superior FTP', 'ValidationDays' => '30'
        });
        QuoteServiceHome.responseMapList.put('P4', new List<Map<String,String>>{ rate('36',null,null,'100') });

        String raw = invoke(body('QSH Test Client', 'TX', 'Single Family'));
        QuoteServiceHome.HWResponse res = (QuoteServiceHome.HWResponse) JSON.deserialize(raw, QuoteServiceHome.HWResponse.class);
        System.assertEquals(200, res.status);
        System.assertEquals(4, res.quotes.size());
    }

    @isTest static void testSuccessCA() {
        resetMaps();
        QuoteServiceHome.clientConfig = makeConfig();
        QuoteServiceHome.testUseInjectedConfig = true;
        QuoteServiceHome.testPreserveSeededMaps = true;

        QuoteServiceHome.responseMap.put('CA1', new Map<String,String>{
            'Product' => 'Superior Home', 'CoverageLevel' => 'Superior IO', 'ValidationDays' => '30'
        });
        QuoteServiceHome.responseMapList.put('CA1', new List<Map<String,String>>{ rate('36','1100',null,'75') });

        String raw = invoke(body('QSH Test Client', 'CA', 'Condo'));
        QuoteServiceHome.HWResponse res = (QuoteServiceHome.HWResponse) JSON.deserialize(raw, QuoteServiceHome.HWResponse.class);
        System.assertEquals(200, res.status);
        System.assertEquals(1, res.quotes.size());
    }

    // ---------- generateErrorResponse / fetchAllMetadataMatches ----------

    @isTest static void testGenerateErrorResponse() {
        QuoteServiceHome.HWRequest req = new QuoteServiceHome.HWRequest();
        req.Client = 'Test'; req.OriginalState = 'TX'; req.ResidenceType = 'Condo';
        QuoteServiceHome.generateErrorResponse('Error', req);
        QuoteServiceHome.generateErrorResponse('', null);
    }

    @isTest static void testFetchAllMetadataMatches_NoMatch() {
        QuoteServiceHome.fetchAllMetadataMatches('NoTable', 'NoCoverage');
    }

    // ---------- dealerCodeLookup ----------

    @isTest static void testDealerCodeLookup_MatrixMissing() {
        resetMaps();
        QuoteServiceHome.hwMap.put('OriginalState', 'FL');
        try {
            QuoteServiceHome.dealerCodeLookup('QSH Test Client', 'No_Such_Matrix_ZZZ', STATE_MATRIX);
        } catch (QuoteServiceHome.HWValidationException e) {
            System.debug(e.getMessage());
        }
    }

    @isTest static void testDealerCodeLookup_WithMatrix() {
        Quote_Client_Config__mdt c = makeConfig();
        c.State_Coverage_Mapping__c = 'FL=Superior FL;TX=Superior FTP';
        QuoteServiceHome.clientConfig = c;

        Test.setMock(HttpCalloutMock.class, new QuoteServiceHomeMock(
            '{"rows":['
            + '{"rowData":{"Client":"QSH Test Client","DealerProgramId":"D001","Product":"Superior Home","CoverageLevel":"Superior FL","RateSet":"RS","OptionSets":"OS"}},'
            + '{"rowData":{"Client":"QSH Test Client","DealerProgramId":"D002","Product":"Superior M2M Home","CoverageLevel":"Superior M2M FL","RateSet":"RS","OptionSets":"OS"}},'
            + '{"rowData":{"Client":"QSH Test Client","DealerProgramId":"D003","Product":"Superior Home","CoverageLevel":"Superior FTP","RateSet":"RS","OptionSets":"OS"}},'
            + '{"rowData":{"Client":"Other Client","DealerProgramId":"D004","Product":"Superior Home","CoverageLevel":"Superior FL","RateSet":"RS","OptionSets":"OS"}}'
            + ']}'
        ));

        resetMaps();
        QuoteServiceHome.hwMap.put('OriginalState', 'FL');

        Test.startTest();
        try {
            QuoteServiceHome.dealerCodeLookup('QSH Test Client', DEALER_MATRIX, STATE_MATRIX);
        } catch (Exception e) {
            System.debug(e.getMessage());
        }
        Test.stopTest();
    }

    @isTest static void testDealerCodeLookup_DefaultStateRules_NoRowsMatch() {
        QuoteServiceHome.clientConfig = null;
        Test.setMock(HttpCalloutMock.class, new QuoteServiceHomeMock('{"rows":[]}'));

        for (String st : new List<String>{ 'CA', 'TX', 'FL' }) {
            resetMaps();
            QuoteServiceHome.hwMap.put('OriginalState', st);
            try {
                QuoteServiceHome.dealerCodeLookup('QSH Test Client', DEALER_MATRIX, STATE_MATRIX);
            } catch (Exception e) {
                System.debug(e.getMessage());
            }
        }
    }

    // ---------- stateSetLookup ----------

    @isTest static void testStateSetLookup_EmptySet() {
        resetMaps();
        QuoteServiceHome.HWRequest req = new QuoteServiceHome.HWRequest();
        req.OriginalState = 'FL';
        try {
            QuoteServiceHome.stateSetLookup(req, 30);
        } catch (QuoteServiceHome.HWValidationException e) {
            System.debug(e.getMessage());
        }
    }

    @isTest static void testStateSetLookup_MatrixNotFound() {
        resetMaps();
        QuoteServiceHome.stateSetMatrixSet.add('No_Such_State_Matrix_ZZZ');
        QuoteServiceHome.HWRequest req = new QuoteServiceHome.HWRequest();
        req.OriginalState = 'FL';
        try {
            QuoteServiceHome.stateSetLookup(req, 30);
        } catch (QuoteServiceHome.HWValidationException e) {
            System.debug(e.getMessage());
        }
    }

    private static void runStateSet(String rowsJson) {
        resetMaps();
        QuoteServiceHome.stateSetMatrixSet.add(STATE_MATRIX);
        QuoteServiceHome.responseMap.put('D001', new Map<String,String>{ 'Product' => 'Superior Home' });
        Test.setMock(HttpCalloutMock.class, new QuoteServiceHomeMock(rowsJson));

        QuoteServiceHome.HWRequest req = new QuoteServiceHome.HWRequest();
        req.OriginalState = 'FL';

        Test.startTest();
        try {
            QuoteServiceHome.stateSetLookup(req, 30);
        } catch (Exception e) {
            System.debug(e.getMessage());
        }
        Test.stopTest();
    }

    @isTest static void testStateSetLookup_Active() {
        runStateSet('{"rows":[{"rowData":{"State":"FL","Active":true,"Carrier":"AmTrust"}}]}');
    }

    @isTest static void testStateSetLookup_Inactive() {
        runStateSet('{"rows":[{"rowData":{"State":"FL","Active":false,"Carrier":"AmTrust"}}]}');
    }

    @isTest static void testStateSetLookup_StateNotFound() {
        runStateSet('{"rows":[{"rowData":{"State":"NY","Active":true,"Carrier":"AmTrust"}}]}');
    }

    // ---------- callCoverageLevelDM ----------

    @isTest static void testCallCoverageLevelDM_BlankName() {
        try {
            QuoteServiceHome.callCoverageLevelDM('');
        } catch (QuoteServiceHome.HWValidationException e) {
            System.debug(e.getMessage());
        }
    }

    @isTest static void testCallCoverageLevelDM_MatrixNotFound() {
        resetMaps();
        QuoteServiceHome.callCoverageLevelDM('No_Such_Coverage_Matrix_ZZZ');
    }

    @isTest static void testCallCoverageLevelDM_WithMatrix() {
        resetMaps();
        QuoteServiceHome.responseMap.put('D001', new Map<String,String>{ 'CoverageLevel' => 'Superior FL' });
        Test.setMock(HttpCalloutMock.class, new QuoteServiceHomeMock(
            '{"rows":[{"rowData":{"CoverageLevel":"Superior FL","ValidationDays":"60"}}]}'));

        Test.startTest();
        try {
            QuoteServiceHome.callCoverageLevelDM(COVERAGE_MATRIX);
        } catch (Exception e) {
            System.debug(e.getMessage());
        }
        Test.stopTest();
    }

    // ---------- rateCostLookupHW ----------

    @isTest static void testRateCostLookupHW_NoMapping() {
        resetMaps();
        QuoteServiceHome.responseMap.put('X1', new Map<String,String>{
            'RateSet' => 'NoSuchRateSet', 'CoverageLevel' => 'NoSuchCoverage'
        });
        QuoteServiceHome.hwMap.put('ResidenceType', 'Single Family');
        QuoteServiceHome.rateCostLookupHW();
    }

    @isTest static void testRateCostLookupHW_Override() {
        resetMaps();
        QuoteServiceHome.responseMap.put('426', new Map<String,String>{
            'RateSet' => 'Superior RSC', 'CoverageLevel' => 'Superior FTP', 'Product' => 'Superior Home'
        });
        QuoteServiceHome.hwMap.put('ResidenceType', 'Single Family');
        QuoteServiceHome.hwMap.put('InsuranceCarrier', 'AmTrust');
        QuoteServiceHome.testMatrixNameOverride = RATE_MATRIX;

        Test.startTest();
        try {
            QuoteServiceHome.rateCostLookupHW();
        } catch (Exception e) {
            System.debug(e.getMessage());
        }
        Test.stopTest();
    }

    @isTest static void testRateCostLookupHW_OverrideMatrixMissing() {
        resetMaps();
        QuoteServiceHome.responseMap.put('426', new Map<String,String>{
            'RateSet' => 'Superior RSC', 'CoverageLevel' => 'Superior FTP'
        });
        QuoteServiceHome.hwMap.put('ResidenceType', 'Single Family');
        QuoteServiceHome.testMatrixNameOverride = 'No_Such_Rate_Matrix_ZZZ';
        QuoteServiceHome.rateCostLookupHW();
    }

    // ---------- optionsCostLookupHW ----------

    @isTest static void testOptionsCostLookupHW() {
        QuoteServiceHome.clientConfig = makeConfig();
        resetMaps();
        QuoteServiceHome.responseMap.put('129', new Map<String,String>{
            'OptionSets' => 'MBI Options - AmTrust (CA)', 'CoverageLevel' => 'Standard Used'
        });
        QuoteServiceHome.responseMapList.put('129', new List<Map<String,String>>{
            new Map<String,String>{ 'TermMonths' => '36' }
        });

        Test.startTest();
        QuoteServiceHome.optionsCostLookupHW();
        Test.stopTest();
    }

    // ---------- allocationCostLookup ----------

    @isTest static void testAllocationCostLookup_NoAccount() {
        resetMaps();
        QuoteServiceHome.allocationCostLookup('No Such Account ZZZ');
    }

    @isTest static void testAllocationCostLookup_Matched() {
        String acctName = 'QSH Alloc Client';
        Account acc = TestDataFactory.createSellingAgencyAccount(true);
        acc.Name = acctName;
        update acc;

        Date started = Date.today().addDays(-1);
        List<Allocation_Code__c> codes = new List<Allocation_Code__c>();
        for (String d : new List<String>{ 'Other', 'Premium Tax', 'Seller Commission', 'Reserve' }) {
            codes.add(new Allocation_Code__c(
                Name = '8001', Client__c = acc.Id, Product__c = 'Superior Home',
                Coverage_Level__c = 'Superior FL', Allocation_Amount__c = '100.0',
                Descriptor__c = d, Term_Months__c = 'Include All',
                Insurance_Carrier__c = 'Include All', Start_Date__c = started));
        }
        codes.add(new Allocation_Code__c(
            Name = '8007', Client__c = acc.Id, Product__c = 'Superior Home',
            Coverage_Level__c = 'Superior FL', Allocation_Amount__c = 'S 9',
            Descriptor__c = 'Obligor Tax', Term_Months__c = 'Include All',
            Insurance_Carrier__c = 'Include All', Start_Date__c = started));
        codes.add(new Allocation_Code__c(
            Name = '8002', Client__c = acc.Id, Product__c = 'Superior Home',
            Coverage_Level__c = 'Superior FL', Allocation_Amount__c = '$25.00',
            Descriptor__c = 'Other', Term_Months__c = 'Include All',
            Insurance_Carrier__c = 'AmTrust;Other', Start_Date__c = started));
        codes.add(new Allocation_Code__c(
            Name = '8003', Client__c = acc.Id, Product__c = 'Different',
            Coverage_Level__c = 'Superior FL', Allocation_Amount__c = '10',
            Descriptor__c = 'Other', Term_Months__c = 'Include All', Start_Date__c = started));
        codes.add(new Allocation_Code__c(
            Name = '8004', Client__c = acc.Id, Product__c = 'Superior Home',
            Coverage_Level__c = 'Different', Allocation_Amount__c = '10',
            Descriptor__c = 'Other', Term_Months__c = 'Include All', Start_Date__c = started));
        codes.add(new Allocation_Code__c(
            Name = '8005', Client__c = acc.Id, Product__c = 'Superior Home',
            Coverage_Level__c = 'Superior FL', Allocation_Amount__c = '10',
            Descriptor__c = 'Other', Term_Months__c = 'Include All',
            Insurance_Carrier__c = 'SomeoneElse', Start_Date__c = started));
        codes.add(new Allocation_Code__c(
            Name = '8006', Client__c = acc.Id, Product__c = 'Superior Home',
            Coverage_Level__c = 'Superior FL', Allocation_Amount__c = 'abc',
            Descriptor__c = 'Other', Term_Months__c = '99', Start_Date__c = started));
        insert codes;

        resetMaps();
        QuoteServiceHome.responseMap.put('129', new Map<String,String>{
            'Product' => 'Superior Home', 'CoverageLevel' => 'Superior FL'
        });
        QuoteServiceHome.responseMapList.put('129', new List<Map<String,String>>{
            new Map<String,String>{
                'BasePrice' => '100', 'BaseReserve' => '50', 'TermMonths' => '36',
                'PremiumTax' => '5', 'ObligorTax' => '71.02', 'Commission' => '7', 'InsuranceCarrier' => 'AmTrust'
            },
            new Map<String,String>{ 'TermMonths' => '36', 'InsuranceCarrier' => 'AmTrust' }
        });

        Test.startTest();
        QuoteServiceHome.allocationCostLookup(acctName);
        Test.stopTest();

        // 50 (BaseReserve) + 100 (8001 Other) + 5 (Premium Tax) + 71.02 (Obligor Tax S 9) + 25 (8002 Other) = 251.02
        // (Seller Commission and Reserve are excluded; 8006 'abc' is non-numeric and skipped)
        System.assertEquals('251.02', QuoteServiceHome.responseMapList.get('129')[0].get('BasePrice'));
        // 0 (no BaseReserve/BasePrice) + 100 (8001 Other) + 25 (8002 Other) = 125.00
        System.assertEquals('125.00', QuoteServiceHome.responseMapList.get('129')[1].get('BasePrice'));
    }

    @isTest static void testAllocationCostLookup_ObligorTaxNumericOverride() {
        String acctName = 'QSH Obligor Override Client';
        Account acc = TestDataFactory.createSellingAgencyAccount(true);
        acc.Name = acctName;
        update acc;

        Date started = Date.today().addDays(-1);
        insert new Allocation_Code__c(
            Name = '8010', Client__c = acc.Id, Product__c = 'Superior Home',
            Coverage_Level__c = 'Superior FL', Allocation_Amount__c = '$15.50',
            Descriptor__c = 'Obligor Tax', Term_Months__c = 'Include All',
            Insurance_Carrier__c = 'Include All', Start_Date__c = started);

        resetMaps();
        QuoteServiceHome.responseMap.put('129', new Map<String,String>{
            'Product' => 'Superior Home', 'CoverageLevel' => 'Superior FL'
        });
        QuoteServiceHome.responseMapList.put('129', new List<Map<String,String>>{
            new Map<String,String>{
                'BaseReserve' => '100', 'TermMonths' => '36',
                'ObligorTax' => '71.02', 'InsuranceCarrier' => 'AmTrust'
            }
        });

        Test.startTest();
        QuoteServiceHome.allocationCostLookup(acctName);
        Test.stopTest();

        System.assertEquals('115.50', QuoteServiceHome.responseMapList.get('129')[0].get('BasePrice'));
    }

    // ---------- setup ----------

    @isTest static void testSetupMethod() {
        resetMaps();
        QuoteServiceHome.HWRequest req = new QuoteServiceHome.HWRequest();
        req.Client = 'QSH Test Client'; req.OriginalState = 'FL'; req.ResidenceType = 'Single Family';

        Test.setMock(HttpCalloutMock.class, new QuoteServiceHomeMock('{"rows":[]}'));

        Test.startTest();
        try {
            QuoteServiceHome.setup(req, makeConfig());
        } catch (Exception e) {
            System.debug(e.getMessage());
        }
        Test.stopTest();
    }

    // ---------- additional branch coverage ----------

    @isTest static void testM2MProductWhenM2MDisabled() {
        resetMaps();
        QuoteServiceHome.clientConfig = makeConfig();
        QuoteServiceHome.testUseInjectedConfig = true;
        QuoteServiceHome.testPreserveSeededMaps = true;

        QuoteServiceHome.responseMap.put('M1', new Map<String,String>{
            'Product' => 'Superior M2M Home', 'CoverageLevel' => 'Superior FTP', 'ValidationDays' => '30'
        });
        QuoteServiceHome.responseMapList.put('M1', new List<Map<String,String>>{ rate('24','300',null,'50') });

        String raw = invoke(body('QSH Test Client', 'TX', 'Single Family'));
        QuoteServiceHome.HWResponse res = (QuoteServiceHome.HWResponse) JSON.deserialize(raw, QuoteServiceHome.HWResponse.class);
        System.assertEquals(200, res.status);
        System.assertEquals(24, res.quotes[0].ContractTermMonths);
    }

    @isTest static void testStateMismatchFiltersOut() {
        resetMaps();
        QuoteServiceHome.clientConfig = makeConfig();
        QuoteServiceHome.testUseInjectedConfig = true;
        QuoteServiceHome.testPreserveSeededMaps = true;

        // CA request, but program coverage is FTP without 'io' -> filtered; leads to "No quotes available"
        QuoteServiceHome.responseMap.put('C1', new Map<String,String>{
            'Product' => 'Paramount Home', 'CoverageLevel' => 'Paramount FTP', 'ValidationDays' => '30'
        });
        QuoteServiceHome.responseMapList.put('C1', new List<Map<String,String>>{ rate('36','500',null,'50') });

        String raw = invoke(body('QSH Test Client', 'CA', 'Single Family'));
        Map<String, Object> res = (Map<String, Object>) JSON.deserializeUntyped(raw);
        System.assertEquals(400, Integer.valueOf(res.get('status')));
    }

    @isTest static void testFtpFilteredForTX() {
        resetMaps();
        QuoteServiceHome.clientConfig = makeConfig();
        QuoteServiceHome.testUseInjectedConfig = true;
        QuoteServiceHome.testPreserveSeededMaps = true;

        // TX request, but program coverage is FL -> filtered
        QuoteServiceHome.responseMap.put('T1', new Map<String,String>{
            'Product' => 'Superior Home', 'CoverageLevel' => 'Superior FL', 'ValidationDays' => '30'
        });
        QuoteServiceHome.responseMapList.put('T1', new List<Map<String,String>>{ rate('36','500',null,'50') });

        String raw = invoke(body('QSH Test Client', 'TX', 'Single Family'));
        Map<String, Object> res = (Map<String, Object>) JSON.deserializeUntyped(raw);
        System.assertEquals(400, Integer.valueOf(res.get('status')));
    }

    @isTest static void testGetQuotesForInternalRequest_SuccessAndValidationError() {
        resetMaps();
        Quote_Client_Config__mdt c = makeConfig();
        c.Allow_12_Month_Quotes__c = true;
        QuoteServiceHome.clientConfig = c;
        QuoteServiceHome.testUseInjectedConfig = true;
        QuoteServiceHome.testPreserveSeededMaps = true;

        QuoteServiceHome.responseMap.put('D1', new Map<String,String>{
            'Product' => 'Superior Home', 'CoverageLevel' => 'Superior FTP', 'ValidationDays' => '30'
        });
        QuoteServiceHome.responseMap.put('D2', new Map<String,String>{
            'Product' => 'Other Home Product', 'CoverageLevel' => 'Superior FTP', 'ValidationDays' => '30'
        });
        QuoteServiceHome.responseMapList.put('D1', new List<Map<String,String>>{ rate('36','800',null,'100') });
        QuoteServiceHome.responseMapList.put('D2', new List<Map<String,String>>{ rate('36','900',null,'100') });

        Test.startTest();
        List<QuoteServiceHome.HWQuote> internalQuotes =
            QuoteServiceHome.getQuotesForInternalRequest('QSH Test Client', 'TX', 'Single Family', 'Superior Home', null);
        System.assertEquals(1, internalQuotes.size(), 'Internal request should filter to Superior Home.');
        System.assertEquals('Superior Home', internalQuotes[0].Product);

        try {
            QuoteServiceHome.getQuotesForInternalRequest('', 'TX', 'Single Family', 'Superior Home', null);
            System.assert(false, 'Expected AuraHandledException for blank client.');
        } catch (AuraHandledException ex) {
            System.assert(String.isNotBlank(ex.getMessage()));
        }
        Test.stopTest();
    }

    @isTest(seeAllData=true)
    static void testEndToEnd_WithOrgMatrices() {
        resetMaps();
        QuoteServiceHome.testRunSetup = true;
        ContractUtility.forceDbFallbackInTest = true;
        try {
            Test.startTest();
            List<QuoteServiceHome.HWQuote> quotes =
                QuoteServiceHome.getQuotesForInternalRequest(
                    'Endurance Home Warranty',
                    'TX',
                    'Single Family',
                    'Superior Home',
                    null
                );
            Test.stopTest();
            System.assertNotEquals(null, quotes);
            System.assert(!quotes.isEmpty(), 'Expected live Home Warranty quotes from org matrices.');
        } finally {
            ContractUtility.forceDbFallbackInTest = false;
            QuoteServiceHome.testRunSetup = false;
        }
    }

    @isTest static void testStateSetLookup_NoCarrierColumn() {
        runStateSet('{"rows":[{"rowData":{"State":"FL","Active":true}}]}');
    }

    @isTest static void testStateSetLookup_NoRowsKey() {
        runStateSet('{}');
    }

    @isTest static void testDealerCodeLookup_M2MMappingExpansion() {
        Quote_Client_Config__mdt c = makeConfig();
        c.State_Coverage_Mapping__c = 'TX=Superior FTP, Superior M2M FTP;BADENTRY';
        QuoteServiceHome.clientConfig = c;

        Test.setMock(HttpCalloutMock.class, new QuoteServiceHomeMock(
            '{"rows":[{"rowData":{"Client":"QSH Test Client","DealerProgramId":"D9","Product":"Superior Home",'
            + '"CoverageLevel":"Superior FTP","RateSet":"RS","OptionSets":"OS"}}]}'
        ));

        resetMaps();
        QuoteServiceHome.hwMap.put('OriginalState', 'tx');

        Test.startTest();
        try {
            QuoteServiceHome.dealerCodeLookup('QSH Test Client', DEALER_MATRIX, STATE_MATRIX);
        } catch (Exception e) {
            System.debug(e.getMessage());
        }
        Test.stopTest();
    }

    // ---------- HTTP mock ----------

    public class QuoteServiceHomeMock implements HttpCalloutMock {
        String body;
        public QuoteServiceHomeMock(String body) { this.body = body; }
        public HTTPResponse respond(HTTPRequest req) {
            HttpResponse res = new HttpResponse();
            res.setHeader('Content-Type', 'application/json');
            res.setBody(body);
            res.setStatusCode(200);
            return res;
        }
    }
}