/*******************************************************************************************
* @File Name          : EstimateExtractionHomeTest.cls
* @Description        : Tests for the home warranty parts of EstimateExtractionService (MIB-94):
*                       Flat Rate default, the home request to Claude, and the address check.
*                       Claims are built in memory (no DML), so contract validation rules and
*                       Claim triggers don't matter here. Addresses are made up.
*                       Flat Rate exists in some orgs only (QA and UAT, not Prod on 2026-12-15):
*                       the expected type follows EstimateExtractionService.flatRateAvailable().
* Change History:
* DATE         AUTHOR                      Change Description
* ----------   --------------------        ---------------------------------------------
* 2026-12-15   (developer)                 MIB-94 Home warranty: Flat Rate default, address check
******************************************************************************************/
@isTest
private class EstimateExtractionHomeTest {

    private static Claim claimFor(String recordType, Map<String, Object> residence, Map<String, Object> holder) {
        Map<String, Object> policy = new Map<String, Object>{
            'attributes' => new Map<String, Object>{ 'type' => 'InsurancePolicy' },
            'RecordType' => new Map<String, Object>{
                'attributes' => new Map<String, Object>{ 'type' => 'RecordType' },
                'DeveloperName' => recordType
            }
        };
        if (residence != null) {
            policy.putAll(residence);
        }
        if (holder != null) {
            Map<String, Object> account = new Map<String, Object>{
                'attributes' => new Map<String, Object>{ 'type' => 'Account' }
            };
            account.putAll(holder);
            policy.put('NameInsured', account);
        }
        return (Claim) JSON.deserialize(JSON.serialize(new Map<String, Object>{
            'attributes' => new Map<String, Object>{ 'type' => 'Claim' },
            'PolicyNumber' => policy
        }), Claim.class);
    }

    private static Claim homeClaim() {
        return claimFor(EstimateExtractionService.HOME_RECORD_TYPE,
            new Map<String, Object>{
                'Address_1__c' => '100 Test Lane', 'Address_2__c' => null, 'City__c' => 'Columbus',
                'State__c' => 'OH', 'Postal_Code__c' => '43215'
            },
            new Map<String, Object>{
                'BillingStreet' => '55 Sample Road', 'BillingCity' => 'Dublin',
                'BillingState' => 'OH', 'BillingPostalCode' => '43017'
            });
    }

    private static Map<String, Object> line(String type, String description, Decimal total) {
        return new Map<String, Object>{ 'line_type' => type, 'description' => description,
            'quantity' => 1, 'unit_price' => total, 'line_total' => total,
            'component_index' => null, 'match_confidence' => 'none' };
    }

    private static Map<String, Object> estimate(Map<String, Object> customer, Map<String, Object> jobSite) {
        return new Map<String, Object>{
            'document_kind' => 'estimate',
            'shop_name' => 'Test Plumbing',
            'jobs' => new List<Object>{
                new Map<String, Object>{ 'title' => 'Water heater', 'lines' => new List<Object>{
                    line('Flat Rate', 'Replace 50 gal water heater', 1450),
                    line('Part', 'Expansion tank', 85),
                    line('Something else', 'Unlabelled repair', 120)
                }}
            },
            'grand_total' => 1655,
            'warnings' => new List<Object>{ 'Mentions a service fee' },
            'customer_address' => customer,
            'job_site_address' => jobSite
        };
    }

    @isTest
    static void recognisesHomeWarrantyClaims() {
        Assert.isTrue(EstimateExtractionService.isHomeWarranty(homeClaim()));
        Assert.isFalse(EstimateExtractionService.isHomeWarranty(claimFor('Auto_Warranty', null, null)));
        Assert.isFalse(EstimateExtractionService.isHomeWarranty(null));
    }

    @isTest
    static void homeLinesDefaultToFlatRate() {
        Boolean flatRate = EstimateExtractionService.flatRateAvailable();
        String expected = flatRate ? EstimateExtractionService.FLAT_RATE : EstimateExtractionService.OTHER;

        EstimateExtractionService.Result home = EstimateExtractionService.toResult(
            estimate(null, null), new List<EstimateExtractionService.CoverageOption>(), 1, true);
        Assert.isTrue(home.isHomeWarranty);
        Assert.areEqual(expected, home.lines[0].detailType, 'Flat Rate kept (or Other where the org lacks it)');
        Assert.areEqual('Part', home.lines[1].detailType, 'A marked part stays Part');
        Assert.areEqual(expected, home.lines[2].detailType, 'Unrecognised type on a home Claim defaults to Flat Rate');
        Assert.areEqual(flatRate, home.detailTypes.contains(EstimateExtractionService.FLAT_RATE));
        Assert.areEqual(!flatRate, home.warnings.contains(EstimateExtractionService.MSG_FLAT_RATE_MISSING));

        EstimateExtractionService.Result auto = EstimateExtractionService.toResult(
            estimate(null, null), new List<EstimateExtractionService.CoverageOption>(), 1, false);
        Assert.isFalse(auto.isHomeWarranty);
        Assert.areEqual(EstimateExtractionService.OTHER, auto.lines[2].detailType, 'Auto Claims keep Other');
    }

    @isTest
    static void homeRequestAsksForFlatRateAndAddresses() {
        EstimateExtractionService.Settings s = new EstimateExtractionService.Settings();
        s.enabled = true;
        List<EstimateExtractionService.CoverageOption> none = new List<EstimateExtractionService.CoverageOption>();

        String home = EstimateExtractionService.buildRequestBody(s, 'aW1n', 'application/pdf', none, true);
        Assert.isTrue(home.contains('"Flat Rate"'), 'Flat Rate offered as a line type');
        Assert.isTrue(home.contains('"customer_address"'));
        Assert.isTrue(home.contains('"job_site_address"'));
        Assert.isTrue(home.contains('HOME WARRANTY'));
        Assert.isNotNull(JSON.deserializeUntyped(home), 'Request is valid JSON');

        String auto = EstimateExtractionService.buildRequestBody(s, 'aW1n', 'application/pdf', none);
        Assert.isFalse(auto.contains('"customer_address"'), 'Auto requests ask for no address');
        Assert.isFalse(auto.contains('"Flat Rate"'));
        Assert.isFalse(auto.contains('HOME WARRANTY'));
    }

    @isTest
    static void mismatchedAddressesRaiseAlerts() {
        Map<String, Object> input = estimate(
            new Map<String, Object>{ 'street' => '55 Sample Rd.', 'city' => 'Dublin', 'state' => 'Ohio', 'postal_code' => '43017-2201' },
            new Map<String, Object>{ 'street' => '900 Other Street', 'city' => 'Columbus', 'state' => 'OH', 'postal_code' => '43215' });
        EstimateExtractionService.Result r = EstimateExtractionService.toResult(
            input, new List<EstimateExtractionService.CoverageOption>(), 1, true);
        EstimateExtractionService.checkAddresses(r, input, homeClaim());

        Assert.areEqual(1, r.addressAlerts.size(), 'Customer matches the holder; job site does not match the residence');
        Assert.isTrue(r.addressAlerts[0].contains(EstimateExtractionService.LABEL_JOB_SITE));
        Assert.isTrue(r.addressAlerts[0].contains('Residence Address'));
        Assert.isTrue(r.addressAlerts[0].contains(EstimateExtractionAddressCheck.DIFF_NUMBER));
        Assert.isFalse(JSON.serialize(r).contains('Other Street'), 'The estimate\'s addresses are not stored');
        Assert.isFalse(JSON.serialize(r).contains('Sample R'), 'The estimate\'s addresses are not stored');
    }

    @isTest
    static void missingAddressesAreNotedFirst() {
        Map<String, Object> input = estimate(null, null);
        EstimateExtractionService.Result r = EstimateExtractionService.toResult(
            input, new List<EstimateExtractionService.CoverageOption>(), 1, true);
        EstimateExtractionService.checkAddresses(r, input, homeClaim());

        Assert.isTrue(r.addressAlerts.isEmpty());
        Assert.isTrue(r.warnings[0].startsWith('No ' + EstimateExtractionService.LABEL_CUSTOMER), r.warnings[0]);
        Assert.isTrue(r.warnings[1].startsWith('No ' + EstimateExtractionService.LABEL_JOB_SITE), r.warnings[1]);
        Assert.isTrue(r.warnings.contains('Mentions a service fee'), 'Claude\'s own warnings follow');

        // Contract with no addresses, and an estimate address with no street
        Claim bare = claimFor(EstimateExtractionService.HOME_RECORD_TYPE, null, null);
        Map<String, Object> partial = estimate(
            new Map<String, Object>{ 'city' => 'Dublin', 'state' => 'OH' },
            new Map<String, Object>{ 'street' => '100 Test Lane' });
        EstimateExtractionService.Result r2 = EstimateExtractionService.toResult(
            partial, new List<EstimateExtractionService.CoverageOption>(), 1, true);
        EstimateExtractionService.checkAddresses(r2, partial, bare);
        Assert.isTrue(r2.addressAlerts.isEmpty());
        Assert.isTrue(r2.warnings[0].contains('blank'), r2.warnings[0]);
        Assert.isTrue(r2.warnings[1].contains('blank'), r2.warnings[1]);
        Assert.isNull(EstimateExtractionService.holderAddress(null));
        Assert.isNull(EstimateExtractionService.residenceAddress(null));

        EstimateExtractionService.Result r3 = EstimateExtractionService.toResult(
            partial, new List<EstimateExtractionService.CoverageOption>(), 1, true);
        EstimateExtractionService.checkAddresses(r3, partial, homeClaim());
        Assert.isTrue(r3.warnings[0].contains('has no street'), r3.warnings[0]);
    }
}