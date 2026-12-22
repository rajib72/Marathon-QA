/*******************************************************************************************
* @File Name          : EstimateExtractionAddressCheckTest.cls
* @Description        : Tests for EstimateExtractionAddressCheck. Addresses are made up.
* Change History:
* DATE         AUTHOR                      Change Description
* ----------   --------------------        ---------------------------------------------
* 2026-12-15   (developer)                 MIB-94 Home warranty address check, initial version
******************************************************************************************/
@isTest
private class EstimateExtractionAddressCheckTest {

    private static EstimateExtractionAddressCheck.Address addr(String street, String unit, String city,
                                                               String state, String zip) {
        return new EstimateExtractionAddressCheck.Address(street, unit, city, state, zip);
    }

    private static EstimateExtractionAddressCheck.Comparison cmp(EstimateExtractionAddressCheck.Address a,
                                                                 EstimateExtractionAddressCheck.Address b) {
        return EstimateExtractionAddressCheck.compare(a, b);
    }

    @isTest
    static void sameAddressWrittenDifferentlyMatches() {
        EstimateExtractionAddressCheck.Comparison c = cmp(
            addr('123 North Main Street Apt 4', null, 'Springfield', 'Illinois', '62704-1234'),
            addr('123 N. MAIN ST #4', null, 'SPRINGFIELD', 'IL', '62704'));
        Assert.areEqual(EstimateExtractionAddressCheck.Outcome.MATCHED, c.outcome);
        Assert.isTrue(c.differences.isEmpty());

        // Missing suffix, small typo, unit only on one side, multi-line street
        Assert.areEqual(EstimateExtractionAddressCheck.Outcome.MATCHED,
            cmp(addr('4501 Lakeshor Dr', '2B', 'Fort Wayne', 'IN', '46805'),
                addr('4501 Lakeshore\nUnit 2B', null, 'Ft. Wayne', 'IN', '46805')).outcome);
    }

    @isTest
    static void differentPartsAreReported() {
        EstimateExtractionAddressCheck.Address contract = addr('100 Test Lane', null, 'Columbus', 'OH', '43215');

        EstimateExtractionAddressCheck.Comparison houseNo = cmp(addr('108 Test Lane', null, 'Columbus', 'OH', '43215'), contract);
        Assert.areEqual(EstimateExtractionAddressCheck.Outcome.MISMATCHED, houseNo.outcome);
        Assert.areEqual(new List<String>{ EstimateExtractionAddressCheck.DIFF_NUMBER }, houseNo.differences);

        EstimateExtractionAddressCheck.Comparison street = cmp(addr('100 Maple Ave', null, 'Columbus', 'OH', '43215'), contract);
        Assert.areEqual(new List<String>{ EstimateExtractionAddressCheck.DIFF_STREET }, street.differences);

        EstimateExtractionAddressCheck.Comparison place = cmp(addr('100 Test Lane', null, 'Dayton', 'OH', '45402'), contract);
        Assert.areEqual(new List<String>{ EstimateExtractionAddressCheck.DIFF_LOCATION }, place.differences);

        // A mistyped ZIP is forgiven when city and state agree
        Assert.areEqual(EstimateExtractionAddressCheck.Outcome.MATCHED,
            cmp(addr('100 Test Lane', null, 'Columbus', 'Ohio', '43251'), contract).outcome);
        // No ZIP on the estimate: city and state decide
        Assert.areEqual(EstimateExtractionAddressCheck.Outcome.MATCHED,
            cmp(addr('100 Test Ln', null, 'Columbus', 'OH', null), contract).outcome);
        Assert.areEqual(EstimateExtractionAddressCheck.Outcome.MISMATCHED,
            cmp(addr('100 Test Ln', null, 'Columbus', 'GA', null), contract).outcome);
    }

    @isTest
    static void missingAndIncompleteAddresses() {
        EstimateExtractionAddressCheck.Address contract = addr('100 Test Lane', null, 'Columbus', 'OH', '43215');
        Assert.areEqual(EstimateExtractionAddressCheck.Outcome.MISSING_ON_ESTIMATE, cmp(null, contract).outcome);
        Assert.areEqual(EstimateExtractionAddressCheck.Outcome.MISSING_ON_ESTIMATE,
            cmp(addr(null, null, null, null, null), contract).outcome);
        Assert.areEqual(EstimateExtractionAddressCheck.Outcome.MISSING_ON_CONTRACT,
            cmp(addr('100 Test Lane', null, null, null, null), null).outcome);
        Assert.areEqual(EstimateExtractionAddressCheck.Outcome.INCOMPLETE,
            cmp(addr(null, null, 'Columbus', 'OH', '43215'), contract).outcome);
    }

    @isTest
    static void readsClaudeAnswerAndNormalizes() {
        Assert.isNull(EstimateExtractionAddressCheck.fromToolInput(null));
        Assert.isNull(EstimateExtractionAddressCheck.fromToolInput('100 Test Lane'));
        Assert.isNull(EstimateExtractionAddressCheck.fromToolInput(new Map<String, Object>{ 'unit' => '4' }));
        EstimateExtractionAddressCheck.Address a = EstimateExtractionAddressCheck.fromToolInput(new Map<String, Object>{
            'street' => ' 100 Test Lane ', 'unit' => null, 'city' => 'Columbus', 'state' => 'OH', 'postal_code' => '43215'
        });
        Assert.areEqual('100 Test Lane', a.street);
        Assert.areEqual('43215', a.postalCode);

        Assert.areEqual('NORTHST', EstimateExtractionAddressCheck.parseStreet('123 North St').name);
        Assert.areEqual('123', EstimateExtractionAddressCheck.parseStreet('123 North St').houseNumber);
        Assert.isNull(EstimateExtractionAddressCheck.parseStreet(null).name);
        Assert.areEqual('NY', EstimateExtractionAddressCheck.stateCode('New York'));
        Assert.areEqual('TX', EstimateExtractionAddressCheck.stateCode('tx'));
        Assert.isNull(EstimateExtractionAddressCheck.stateCode(''));
        Assert.isNull(EstimateExtractionAddressCheck.zip5('123'));
        Assert.isTrue(EstimateExtractionAddressCheck.similar('MAIN', 'MAIM'));
        Assert.isFalse(EstimateExtractionAddressCheck.similar('MAIN', 'OAK'));
    }
}