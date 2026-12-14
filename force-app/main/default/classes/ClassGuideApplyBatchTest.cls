/**
 * @description MIB-150. Tests for the background apply (ClassGuideApplyBatch) and the VIN Detail
 * ingestion hand-off in VINDetailTriggerHandler.
 */
@isTest
private class ClassGuideApplyBatchTest {

    static VIN_Detail__c vin(String eth, String make, String model, String squish) {
        return new VIN_Detail__c(
            Ethnicity__c = eth, MAK_NM__c = make, MDL_DESC__c = model,
            BDY_STYLE_CD__c = 'PK', BODY_STYLE_DESC__c = 'PICKUP', DRV_TYP_CD__c = '4WD',
            ENG_FUEL_DESC__c = 'GAS', MDL_YR__c = '2022', NCI_MAK_ABBR_CD__c = make.left(4),
            VIN_SIGNI_PATTRN_MASK__c = squish);
    }

    static Class_Guide__c guide(String name, Boolean active) {
        return new Class_Guide__c(Name = name, Partner__c = 'MBI', Active__c = active);
    }

    static Class_Rule__c rule(Id guideId, String cls, String eth, String makes, String models) {
        return new Class_Rule__c(Class_Guide__c = guideId, Class__c = cls, Ethnicity__c = eth, Makes__c = makes,
            Models__c = models, Active__c = true);
    }

    static Boolean vinTriggerActive() {
        return UtilityClass.triggerActiveCheck('VIN_Detail__c');
    }

    @isTest
    static void activatingGuideRunsFullApply() {
        VIN_Detail__c f350 = vin('American', 'FORD', 'F350', '1FT7W2BT*NE******');
        VIN_Detail__c f150 = vin('American', 'FORD', 'F150', '1FTFW1E8*NF******');
        VIN_Detail__c honda = vin('Asian', 'HONDA', 'CIVIC', '2HGFE2F5*NH******');
        insert new List<VIN_Detail__c>{ f350, f150, honda };
        Class_Guide__c g = guide('TEST BATCH GUIDE A', false);
        insert g;
        Class_Rule__c general = rule(g.Id, '3', 'American', 'FORD', null);
        Class_Rule__c specific = rule(g.Id, '5', 'American', 'FORD', 'F350');
        insert new List<Class_Rule__c>{ general, specific };

        Test.startTest();
        g.Active__c = true;
        update g;
        Test.stopTest();

        g = [SELECT Apply_Status__c, Unclassified_VIN_Count__c, Last_Applied__c FROM Class_Guide__c WHERE Id = :g.Id];
        System.assertEquals('Applied', g.Apply_Status__c, 'Guide applied');
        System.assertNotEquals(null, g.Last_Applied__c, 'Last applied set');
        System.assertEquals(1, g.Unclassified_VIN_Count__c, 'The Honda matches no rule');
        Map<Id, Class_Rule__c> rules = new Map<Id, Class_Rule__c>([
            SELECT Id, Apply_Status__c, Matched_VIN_Count__c FROM Class_Rule__c WHERE Class_Guide__c = :g.Id]);
        System.assertEquals(1, rules.get(general.Id).Matched_VIN_Count__c, 'General rule wins the F150');
        System.assertEquals(1, rules.get(specific.Id).Matched_VIN_Count__c, 'Specific rule wins the F350');
        System.assertEquals('Applied', rules.get(general.Id).Apply_Status__c, 'Rule status updated');
        System.assertEquals('5', [SELECT Class__c FROM VIN_Class__c WHERE Squish_VIN__c = :f350.Id AND Class_Guide__c = :g.Id].Class__c,
            'F350 classed by the specific rule');
        System.assertEquals('TEST BATCH GUIDE A', [SELECT Unclassified_Guides__c FROM VIN_Detail__c WHERE Id = :honda.Id].Unclassified_Guides__c,
            'Honda listed as unclassified');
    }

    @isTest
    static void editingRuleReappliesItsVins() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        VIN_Detail__c f350 = vin('American', 'FORD', 'F350', '1FT7W2BT*NE******');
        insert f350;
        Class_Guide__c g = guide('TEST BATCH GUIDE B', true);
        insert g;
        Class_Rule__c general = rule(g.Id, '3', 'American', 'FORD', null);
        Class_Rule__c specific = rule(g.Id, '5', 'American', 'FORD', 'F350');
        insert new List<Class_Rule__c>{ general, specific };
        List<VIN_Detail__c> vins = Database.query('SELECT ' + ClassificationEngine.vinSelectList() + ' FROM VIN_Detail__c WHERE Id = \'' + f350.Id + '\'');
        ClassificationEngine.classify(vins, ClassificationEngine.activeGuides(null), false);
        g.Apply_Status__c = 'Applied';
        update g;
        general.Apply_Status__c = 'Applied';
        general.Matched_VIN_Count__c = 0;
        specific.Apply_Status__c = 'Applied';
        specific.Matched_VIN_Count__c = 1;
        update new List<Class_Rule__c>{ general, specific };
        ClassGuideApplyBatch.dispatchDisabled = false;

        Test.startTest();
        specific.Models__c = 'F250';
        update specific;
        Test.stopTest();

        System.assertEquals('3', [SELECT Class__c FROM VIN_Class__c WHERE Squish_VIN__c = :f350.Id AND Class_Guide__c = :g.Id].Class__c,
            'F350 falls back to the general rule');
        Map<Id, Class_Rule__c> rules = new Map<Id, Class_Rule__c>([
            SELECT Id, Apply_Status__c, Matched_VIN_Count__c, Last_Applied__c FROM Class_Rule__c WHERE Class_Guide__c = :g.Id]);
        System.assertEquals('Applied', rules.get(specific.Id).Apply_Status__c, 'Edited rule applied');
        System.assertNotEquals(null, rules.get(specific.Id).Last_Applied__c, 'Last applied set');
        System.assertEquals(0, rules.get(specific.Id).Matched_VIN_Count__c, 'Edited rule lost the F350');
        System.assertEquals(1, rules.get(general.Id).Matched_VIN_Count__c, 'General rule gained it');
    }

    @isTest
    static void smallSaveIsClassifiedInline() {
        if (!vinTriggerActive()) {
            return;
        }
        ClassGuideApplyBatch.dispatchDisabled = true;
        ClassificationEngine.settingOverride = new Class_Guide_Setting__mdt(Rule_Engine_Ingestion__c = true, Inline_Limit__c = 200);
        Class_Guide__c g = guide('TEST BATCH GUIDE C', true);
        insert g;
        insert rule(g.Id, '2', 'Asian', 'KIA', 'SOUL');

        Test.startTest();
        VIN_Detail__c soul = vin('Asian', 'KIA', 'SOUL', 'KNDJ23AU*N7******');
        insert soul;
        Test.stopTest();

        System.assertEquals('2', [SELECT Class__c FROM VIN_Class__c WHERE Squish_VIN__c = :soul.Id AND Class_Guide__c = :g.Id].Class__c,
            'Classified in the same save');
        System.assertEquals(false, [SELECT Classification_Pending__c FROM VIN_Detail__c WHERE Id = :soul.Id].Classification_Pending__c,
            'Pending flag cleared');

        // A change to a classification field re-classifies.
        soul.MDL_DESC__c = 'RIO';
        update soul;
        System.assertEquals(0, [SELECT COUNT() FROM VIN_Class__c WHERE Squish_VIN__c = :soul.Id AND Class_Guide__c = :g.Id],
            'No rule for RIO: class removed');
    }

    @isTest
    static void largeSaveGoesToBackgroundJob() {
        if (!vinTriggerActive()) {
            return;
        }
        ClassGuideApplyBatch.dispatchDisabled = true;
        Class_Guide__c g = guide('TEST BATCH GUIDE D', true);
        insert g;
        insert rule(g.Id, '4', 'European', 'BMW', null);
        g.Apply_Status__c = 'Applied';
        update g;
        // The new rule is still Pending; mark it applied so the job picks up the VINs.
        Class_Rule__c r = [SELECT Id FROM Class_Rule__c WHERE Class_Guide__c = :g.Id];
        r.Apply_Status__c = 'Applied';
        update r;
        ClassGuideApplyBatch.dispatchDisabled = false;
        ClassificationEngine.settingOverride = new Class_Guide_Setting__mdt(Rule_Engine_Ingestion__c = true, Inline_Limit__c = 1);

        Test.startTest();
        List<VIN_Detail__c> bmws = new List<VIN_Detail__c>{
            vin('European', 'BMW', 'X5', '5UXCR6C0*N9******'),
            vin('European', 'BMW', 'X3', '5UX53DP0*N9******')
        };
        insert bmws;
        System.assertEquals(2, [SELECT COUNT() FROM VIN_Detail__c WHERE Classification_Pending__c = true],
            'Too many for inline: flagged for the background job');
        Test.stopTest();

        System.assertEquals(2, [SELECT COUNT() FROM VIN_Class__c WHERE Class_Guide__c = :g.Id], 'Background job classified both');
        System.assertEquals(0, [SELECT COUNT() FROM VIN_Detail__c WHERE Classification_Pending__c = true], 'Flags cleared');
    }

    @isTest
    static void switchOffKeepsOldBehaviour() {
        ClassificationEngine.settingOverride = new Class_Guide_Setting__mdt(Rule_Engine_Ingestion__c = false, Inline_Limit__c = 200);
        VIN_Detail__c v = vin('American', 'RAM', '1500', '1C6SRFFT*NN******');
        insert v;
        System.assertEquals(false, [SELECT Classification_Pending__c FROM VIN_Detail__c WHERE Id = :v.Id].Classification_Pending__c,
            'Switch off: nothing flagged');
    }

    @isTest
    static void dispatchWithNothingWaiting() {
        Test.startTest();
        Id jobId = ClassGuideApplyBatch.dispatch(false);
        Test.stopTest();
        System.assertEquals(null, jobId, 'No job started when nothing is waiting');
        System.assertEquals('a || b', ClassGuideApplyBatch.scopeLine('a', 'b'), 'Scope line format');
    }
}