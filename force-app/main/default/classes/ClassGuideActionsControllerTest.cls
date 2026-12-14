/**
 * @description MIB-150 Stage 2. Tests for ClassGuideActionsController (Clone Guide, Re-apply Guide,
 * Unclassified VINs) and the clean-up job that runs when a guide is deactivated.
 */
@isTest
private class ClassGuideActionsControllerTest {

    static VIN_Detail__c vin(String squish, String unclassified) {
        return new VIN_Detail__c(
            Ethnicity__c = 'American', MAK_NM__c = 'FORD', MDL_DESC__c = 'F150', BDY_STYLE_CD__c = 'PK',
            BODY_STYLE_DESC__c = 'PICKUP', DRV_TYP_CD__c = '4WD', ENG_FUEL_DESC__c = 'GAS', MDL_YR__c = '2022',
            NCI_MAK_ABBR_CD__c = 'FORD', VIN_SIGNI_PATTRN_MASK__c = squish, Unclassified_Guides__c = unclassified);
    }

    static Class_Guide__c guide(String name, Boolean active) {
        Class_Guide__c g = new Class_Guide__c(Name = name, Partner__c = 'Amtrust', Purchase_Type__c = 'Used', Active__c = active);
        insert g;
        return g;
    }

    @isTest
    static void cloneCopiesActiveRules() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        Class_Guide__c g = guide('TEST CLONE SOURCE', true);
        insert new List<Class_Rule__c>{
            new Class_Rule__c(Class_Guide__c = g.Id, Class__c = '3', Ethnicity__c = 'American', Makes__c = 'FORD', Active__c = true),
            new Class_Rule__c(Class_Guide__c = g.Id, Class__c = '5', Ethnicity__c = 'American', Makes__c = 'FORD',
                Models__c = 'F350', Trims__c = 'LARIAT', Active__c = true),
            new Class_Rule__c(Class_Guide__c = g.Id, Class__c = '9', Ethnicity__c = 'American', Makes__c = 'RAM', Active__c = false)
        };

        ClassGuideActionsController.GuideInfo info = ClassGuideActionsController.getGuide(g.Id);
        System.assertEquals(2, info.activeRuleCount, 'Two active rules');
        System.assert(info.partnerOptions.contains('Endurance'), 'Partner options');

        Test.startTest();
        Id copyId = ClassGuideActionsController.cloneGuide(g.Id, 'TEST CLONE COPY', 'MBI', 'New');
        Test.stopTest();

        Class_Guide__c copy = [SELECT Active__c, Cloned_From__c, Partner__c, Purchase_Type__c, Apply_Status__c FROM Class_Guide__c WHERE Id = :copyId];
        System.assertEquals(false, copy.Active__c, 'Clone starts inactive');
        System.assertEquals(g.Id, copy.Cloned_From__c, 'Cloned From set');
        System.assertEquals('MBI', copy.Partner__c, 'New partner');
        System.assertEquals('New', copy.Purchase_Type__c, 'New purchase type');
        List<Class_Rule__c> rules = [SELECT Class__c, Trims__c, Apply_Status__c, Active__c FROM Class_Rule__c WHERE Class_Guide__c = :copyId ORDER BY Class__c];
        System.assertEquals(2, rules.size(), 'Only active rules copied');
        System.assertEquals('LARIAT', rules[1].Trims__c, 'Criteria copied');
        System.assertEquals('Pending', rules[0].Apply_Status__c, 'Copied rules wait for activation');
        System.assertEquals(0, [SELECT COUNT() FROM VIN_Class__c WHERE Class_Guide__c = :copyId], 'Nothing applied yet');
    }

    @isTest
    static void cloneRefusesBadInput() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        Class_Guide__c g = guide('TEST CLONE SOURCE 2', false);
        Integer errors = 0;
        try {
            ClassGuideActionsController.cloneGuide(g.Id, 'test clone source 2', 'MBI', null);
        } catch (AuraHandledException e) {
            errors++;
        }
        try {
            ClassGuideActionsController.cloneGuide(g.Id, '', 'MBI', null);
        } catch (AuraHandledException e) {
            errors++;
        }
        System.assertEquals(2, errors, 'Duplicate and blank names refused');
        System.assertEquals(1, [SELECT COUNT() FROM Class_Guide__c], 'Nothing left behind');
    }

    @isTest
    static void reapplyQueuesFullApply() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        Class_Guide__c inactive = guide('TEST REAPPLY OFF', false);
        Boolean refused = false;
        try {
            ClassGuideActionsController.reapplyGuide(inactive.Id);
        } catch (AuraHandledException e) {
            refused = true;
        }
        System.assert(refused, 'Inactive guide refused');

        Class_Guide__c active = guide('TEST REAPPLY ON', true);
        String msg = ClassGuideActionsController.reapplyGuide(active.Id);
        System.assert(msg.contains('already'), 'Still pending from activation');
        active.Apply_Status__c = 'Applied';
        update active;
        ClassGuideActionsController.reapplyGuide(active.Id);
        System.assertEquals('Pending', [SELECT Apply_Status__c FROM Class_Guide__c WHERE Id = :active.Id].Apply_Status__c,
            'Full apply queued');
    }

    @isTest
    static void unclassifiedMatchesWholeNames() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        insert new List<VIN_Detail__c>{
            vin('1FTFW1E1*NF******', 'G1'),
            vin('1FTFW1E2*NF******', 'G1; G2'),
            vin('1FTFW1E3*NF******', 'G2; G1'),
            vin('1FTFW1E4*NF******', 'G2; G1; G3'),
            vin('1FTFW1E5*NF******', 'G10'),
            vin('1FTFW1E6*NF******', null)
        };
        Class_Guide__c g = guide('G1', true);
        ClassGuideActionsController.Unclassified u = ClassGuideActionsController.getUnclassified(g.Id);
        System.assertEquals(4, u.count, 'Whole-name matches only (not G10)');
        System.assertEquals(4, u.rows.size(), 'Rows');
    }

    @isTest
    static void deactivatingClearsUnclassifiedList() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        insert new List<VIN_Detail__c>{
            vin('1FTFW1E1*NF******', 'TEST CLEAR'),
            vin('1FTFW1E2*NF******', 'TEST CLEAR; OTHER'),
            vin('1FTFW1E3*NF******', 'OTHER'),
            vin('1FTFW1E4*NF******', 'TEST CLEARING')
        };
        Class_Guide__c g = guide('TEST CLEAR', true);
        g.Apply_Status__c = 'Applied';
        g.Unclassified_VIN_Count__c = 2;
        update g;
        ClassGuideApplyBatch.dispatchDisabled = false;

        Test.startTest();
        g.Active__c = false;
        update g;
        Test.stopTest();

        Map<String, String> bySquish = new Map<String, String>();
        for (VIN_Detail__c v : [SELECT VIN_SIGNI_PATTRN_MASK__c, Unclassified_Guides__c FROM VIN_Detail__c]) {
            bySquish.put(v.VIN_SIGNI_PATTRN_MASK__c, v.Unclassified_Guides__c);
        }
        System.assertEquals(null, bySquish.get('1FTFW1E1*NF******'), 'Only guide removed');
        System.assertEquals('OTHER', bySquish.get('1FTFW1E2*NF******'), 'Other guides kept');
        System.assertEquals('OTHER', bySquish.get('1FTFW1E3*NF******'), 'Untouched');
        System.assertEquals('TEST CLEARING', bySquish.get('1FTFW1E4*NF******'), 'Longer name not touched');
        g = [SELECT Apply_Status__c, Unclassified_VIN_Count__c FROM Class_Guide__c WHERE Id = :g.Id];
        System.assertEquals(null, g.Apply_Status__c, 'Cleared guide has no apply status');
        System.assertEquals(0, g.Unclassified_VIN_Count__c, 'Count reset');
    }
}