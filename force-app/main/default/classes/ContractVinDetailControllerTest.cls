/**
 * MIB-129: tests for ContractVinDetailController.
 */
@isTest
private class ContractVinDetailControllerTest {

    // 17-character test VIN and the Squish VINs it can match
    private static final String VIN = '137FA55326E214697';
    private static final String FIRST_PATTERN = '137FA553*6E******';   // pattern 1 (highest priority)
    private static final String LATER_PATTERN = '137FA553*6E21469*';  // pattern 3

    private static VIN_Detail__c vinDetail(String squishVin) {
        // Required fields in QA as of 2026-12-07 (values from VinUtilityBulkifiedTest)
        return new VIN_Detail__c(
            Name = squishVin,
            VIN_SIGNI_PATTRN_MASK__c = squishVin,
            BODY_STYLE_DESC__c = 'SPORT UTILITY VEHICLE',
            BDY_STYLE_CD__c = 'UT',
            DRV_TYP_CD__c = 'AWD',
            ENG_FUEL_DESC__c = 'Diesel',
            MAK_NM__c = 'HUMMER',
            NCI_MAK_ABBR_CD__c = 'HUMM',
            MDL_DESC__c = 'H1',
            MDL_YR__c = '2006'
        );
    }

    @isTest
    static void vinWithMatchReturnsLink() {
        VIN_Detail__c detail = vinDetail(FIRST_PATTERN);
        insert detail;

        Test.startTest();
        ContractVinDetailController.VinDetailLink link = ContractVinDetailController.getVinDetailLink(VIN);
        Test.stopTest();

        System.assertNotEquals(null, link, 'A VIN with a VIN Detail match should return a link');
        System.assertEquals(detail.Id, link.vinDetailId, 'Link should point to the matching VIN Detail');
        System.assertEquals(FIRST_PATTERN, link.squishVin, 'Link should show the matching Squish VIN');
    }

    @isTest
    static void vinWithMatchOnLaterPatternReturnsLink() {
        VIN_Detail__c detail = vinDetail(LATER_PATTERN);
        insert detail;

        Test.startTest();
        ContractVinDetailController.VinDetailLink link = ContractVinDetailController.getVinDetailLink(VIN);
        Test.stopTest();

        System.assertNotEquals(null, link, 'A match on a later pattern should still return a link');
        System.assertEquals(detail.Id, link.vinDetailId, 'Link should point to the later-pattern VIN Detail');
        System.assertEquals(LATER_PATTERN, link.squishVin, 'Link should show the later-pattern Squish VIN');
    }

    @isTest
    static void firstPatternWinsWhenSeveralMatch() {
        VIN_Detail__c first = vinDetail(FIRST_PATTERN);
        VIN_Detail__c later = vinDetail(LATER_PATTERN);
        insert new List<VIN_Detail__c>{ later, first };

        Test.startTest();
        ContractVinDetailController.VinDetailLink link = ContractVinDetailController.getVinDetailLink(VIN);
        Test.stopTest();

        System.assertEquals(first.Id, link.vinDetailId, 'The first pattern should win, same as the existing VIN logic');
    }

    @isTest
    static void vinWithNoMatchReturnsNull() {
        insert vinDetail('1HGCM826*3A******');

        Test.startTest();
        ContractVinDetailController.VinDetailLink link = ContractVinDetailController.getVinDetailLink(VIN);
        Test.stopTest();

        System.assertEquals(null, link, 'A VIN with no VIN Detail match should return null');
    }

    @isTest
    static void blankVinReturnsNull() {
        insert vinDetail(FIRST_PATTERN);

        Test.startTest();
        System.assertEquals(null, ContractVinDetailController.getVinDetailLink(null), 'Null VIN should return null');
        System.assertEquals(null, ContractVinDetailController.getVinDetailLink(''), 'Empty VIN should return null');
        System.assertEquals(null, ContractVinDetailController.getVinDetailLink('   '), 'Blank VIN should return null');
        Test.stopTest();
    }

    @isTest
    static void vinNot17CharactersReturnsNull() {
        insert vinDetail(FIRST_PATTERN);

        Test.startTest();
        System.assertEquals(null, ContractVinDetailController.getVinDetailLink('137FA55326E21469'), '16 characters should return null');
        System.assertEquals(null, ContractVinDetailController.getVinDetailLink('137FA55326E2146977'), '18 characters should return null');
        Test.stopTest();
    }

    @isTest
    static void surroundingSpacesAreIgnored() {
        VIN_Detail__c detail = vinDetail(FIRST_PATTERN);
        insert detail;

        Test.startTest();
        ContractVinDetailController.VinDetailLink link = ContractVinDetailController.getVinDetailLink(' ' + VIN + ' ');
        Test.stopTest();

        System.assertEquals(detail.Id, link.vinDetailId, 'Leading and trailing spaces should not stop the match');
    }
}