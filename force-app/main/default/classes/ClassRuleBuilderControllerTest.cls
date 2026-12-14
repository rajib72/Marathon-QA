/**
 * @description MIB-150 Stage 2. Tests for ClassRuleBuilderController (Rule Builder).
 */
@isTest
private class ClassRuleBuilderControllerTest {

    static VIN_Detail__c vin(String eth, String make, String model, String trim, String squish) {
        return new VIN_Detail__c(
            Ethnicity__c = eth, MAK_NM__c = make, MDL_DESC__c = model, TRIM_DESC__c = trim,
            BDY_STYLE_CD__c = 'PK', BODY_STYLE_DESC__c = 'PICKUP', DRV_TYP_CD__c = '4WD',
            ENG_FUEL_DESC__c = 'GAS', MDL_YR__c = '2022', NCI_MAK_ABBR_CD__c = make.left(4),
            VIN_SIGNI_PATTRN_MASK__c = squish);
    }

    @testSetup
    static void setup() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        VIN_Detail__c turbo = vin('American', 'FORD', 'F150', 'XLT', '1FTFW1E8*NF******');
        turbo.ENG_ASP_TRBL_CHGR_CD__c = true;
        insert new List<VIN_Detail__c>{
            turbo,
            vin('American', 'FORD', 'F150', null, '1FTFW1E5*NF******'),
            vin('American', 'FORD', 'F350', 'LARIAT', '1FT8W3BT*NE******'),
            vin('Asian', 'KIA', 'SOUL', 'LX', 'KNDJ23AU*N7******')
        };
        Class_Guide__c g = new Class_Guide__c(Name = 'TEST BUILDER GUIDE', Partner__c = 'MBI', Active__c = true);
        insert g;
        insert new Class_Rule__c(Class_Guide__c = g.Id, Class__c = '3', Ethnicity__c = 'American', Makes__c = 'FORD',
            Models__c = 'F150', Active__c = true);
    }

    static Id guideId() {
        return [SELECT Id FROM Class_Guide__c WHERE Name = 'TEST BUILDER GUIDE'].Id;
    }

    static Class_Rule__c existingRule() {
        return [SELECT Id, Name FROM Class_Rule__c WHERE Class_Guide__r.Name = 'TEST BUILDER GUIDE' LIMIT 1];
    }

    static String toJson(Map<String, List<String>> m) {
        return JSON.serialize(m);
    }

    static Map<String, Integer> asMap(List<ClassRuleBuilderController.ValueCount> values) {
        Map<String, Integer> out = new Map<String, Integer>();
        for (ClassRuleBuilderController.ValueCount v : values) {
            out.put(v.value, v.count);
        }
        return out;
    }

    @isTest
    static void contextForGuideAndRule() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        ClassRuleBuilderController.Context g = ClassRuleBuilderController.getContext(guideId());
        System.assertEquals('TEST BUILDER GUIDE', g.guideName, 'Guide context');
        System.assertEquals(null, g.ruleId, 'New rule');
        System.assert(g.ethnicities.contains('American'), 'Ethnicities from the picklist');

        Class_Rule__c r = existingRule();
        ClassRuleBuilderController.Context c = ClassRuleBuilderController.getContext(r.Id);
        System.assertEquals(r.Id, c.ruleId, 'Rule context');
        System.assertEquals(guideId(), c.guideId, 'Rule context knows its guide');
        System.assertEquals(new List<String>{ 'F150' }, c.criteria.get('Models__c'), 'Criteria split into values');
        System.assertEquals('3', c.cls, 'Class');
    }

    @isTest
    static void valuesComeFromVinDetails() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        Map<String, Integer> makes = asMap(ClassRuleBuilderController.getMakes('American'));
        System.assertEquals(3, makes.get('FORD'), 'Make with its VIN count');
        System.assert(!makes.containsKey('KIA'), 'Other ethnicities left out');

        Map<String, List<String>> scope = new Map<String, List<String>>{
            'Ethnicity__c' => new List<String>{ 'American' }, 'Makes__c' => new List<String>{ 'FORD' } };
        Map<String, Integer> models = asMap(ClassRuleBuilderController.getValues(toJson(scope), 'Models__c'));
        System.assertEquals(2, models.get('F150'), 'F150 count');
        System.assertEquals(1, models.get('F350'), 'F350 count');

        scope.put('Models__c', new List<String>{ 'F150' });
        Map<String, Integer> trims = asMap(ClassRuleBuilderController.getValues(toJson(scope), 'Trims__c'));
        System.assertEquals(1, trims.get('XLT'), 'Trim scoped by model');
        System.assertEquals(1, trims.get('(blank)'), 'Empty trims listed as (blank)');
        System.assert(!trims.containsKey('LARIAT'), 'F350 trim not listed');

        System.assertEquals(0, ClassRuleBuilderController.getValues(toJson(new Map<String, List<String>>()), 'Models__c').size(),
            'Nothing without ethnicity and makes');
    }

    @isTest
    static void previewCountsAndOverlaps() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        Id rId = existingRule().Id;
        Map<String, List<String>> c = new Map<String, List<String>>{
            'Ethnicity__c' => new List<String>{ 'American' }, 'Makes__c' => new List<String>{ 'FORD' },
            'Models__c' => new List<String>{ 'F150', 'F350' } };

        ClassRuleBuilderController.Preview p = ClassRuleBuilderController.preview(guideId(), null, toJson(c));
        System.assertEquals(3, p.matchCount, 'Three Fords');
        System.assertEquals(3, p.specificity, 'Three criteria');
        System.assertEquals(3, p.sample.size(), 'Sample');
        System.assertEquals(1, p.overlaps.size(), 'Overlaps the F150 rule at the same specificity');
        System.assertEquals(2, p.overlaps[0].count, 'Shares the two F150s');
        System.assertEquals('American; FORD; models F150', p.overlaps[0].summary, 'Overlapping rule described');

        // Editing the existing rule doesn't overlap itself.
        ClassRuleBuilderController.Preview self = ClassRuleBuilderController.preview(guideId(), rId, toJson(c));
        System.assertEquals(0, self.overlaps.size(), 'A rule is not compared with itself');

        c.put('Trims__c', new List<String>{ '(blank)' });
        ClassRuleBuilderController.Preview blank = ClassRuleBuilderController.preview(guideId(), null, toJson(c));
        System.assertEquals(1, blank.matchCount, '(blank) trim');
        System.assertEquals(4, blank.specificity, 'Four criteria');
        System.assertEquals(0, blank.overlaps.size(), 'Different specificity: no overlap');

        c.remove('Trims__c');
        c.put('Aspiration__c', new List<String>{ 'Turbocharged' });
        c.put('VIN_Prefixes__c', new List<String>{ '1FTF' });
        System.assertEquals(1, ClassRuleBuilderController.preview(guideId(), null, toJson(c)).matchCount, 'Turbo and prefix');
        c.put('Aspiration__c', new List<String>{ 'Normally Aspirated' });
        System.assertEquals(1, ClassRuleBuilderController.preview(guideId(), null, toJson(c)).matchCount, 'Normally aspirated F150');
    }

    @isTest
    static void saveBlocksOverlapsAndSavesRules() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        Map<String, List<String>> c = new Map<String, List<String>>{
            'Ethnicity__c' => new List<String>{ 'American' }, 'Makes__c' => new List<String>{ 'FORD' },
            'Models__c' => new List<String>{ 'F150', 'F350' } };
        Boolean blocked = false;
        try {
            ClassRuleBuilderController.saveRule(guideId(), null, toJson(c), '4', true);
        } catch (AuraHandledException e) {
            blocked = e.getMessage().contains('overlaps') && e.getMessage().contains('class 3: American; FORD; models F150');
        }
        System.assert(blocked, 'Active overlapping rule blocked, with the other rule described');

        Id inactiveId = ClassRuleBuilderController.saveRule(guideId(), null, toJson(c), '4', false);
        System.assertNotEquals(null, inactiveId, 'An inactive rule can be saved');

        c.put('Trims__c', new List<String>{ 'LARIAT', 'XLT' });
        Id ruleId = ClassRuleBuilderController.saveRule(guideId(), null, toJson(c), ' 6 ', true);
        Class_Rule__c r = [SELECT Class__c, Trims__c, Specificity__c, Active__c, Apply_Status__c FROM Class_Rule__c WHERE Id = :ruleId];
        System.assertEquals('6', r.Class__c, 'Class trimmed');
        System.assertEquals('LARIAT; XLT', r.Trims__c, 'Values joined with semicolons');
        System.assertEquals(4, r.Specificity__c, 'Specificity set by the trigger');
        System.assertEquals('Pending', r.Apply_Status__c, 'Waits for the background apply');

        ClassRuleBuilderController.saveRule(guideId(), ruleId, toJson(c), '7', true);
        System.assertEquals('7', [SELECT Class__c FROM Class_Rule__c WHERE Id = :ruleId].Class__c, 'Edit updates the rule');

        ClassRuleBuilderController.ApplyStatus s = ClassRuleBuilderController.getApplyStatus(ruleId);
        System.assertEquals('Pending', s.status, 'Status read back');
        System.assertEquals(true, s.guideActive, 'Guide is active');
    }

    @isTest
    static void saveChecksInput() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        Map<String, List<String>> noMakes = new Map<String, List<String>>{ 'Ethnicity__c' => new List<String>{ 'American' } };
        Map<String, List<String>> ok = new Map<String, List<String>>{
            'Ethnicity__c' => new List<String>{ 'Asian' }, 'Makes__c' => new List<String>{ 'KIA' } };
        Integer errors = 0;
        try {
            ClassRuleBuilderController.saveRule(guideId(), null, toJson(noMakes), '2', true);
        } catch (AuraHandledException e) {
            errors++;
        }
        try {
            ClassRuleBuilderController.saveRule(guideId(), null, toJson(ok), 'TOOLONG', true);
        } catch (AuraHandledException e) {
            errors++;
        }
        try {
            ClassRuleBuilderController.getValues(toJson(ok), 'Makes__c');
        } catch (AuraHandledException e) {
            errors++;
        }
        System.assertEquals(3, errors, 'Missing makes, long class and a bad field are refused');
    }

    @isTest
    static void rulesAreDescribedInWords() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        Map<String, List<String>> c = new Map<String, List<String>>{
            'Ethnicity__c' => new List<String>{ 'Asian' }, 'Makes__c' => new List<String>{ 'KIA' },
            'Trims__c' => new List<String>{ 'LX', '(blank)' },
            'Models__c' => new List<String>{ 'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J' } };
        System.assertEquals('Asian; KIA; models A, B, C, D, E, F, G, H and 2 more; trims LX, (blank)',
            ClassRuleBuilderController.describe(c), 'Criteria in words, long lists cut');
        c.remove('Models__c');
        c.remove('Trims__c');
        System.assertEquals('Asian; KIA; all models', ClassRuleBuilderController.describe(c), 'Blank models = all models');
    }

    @isTest
    static void likeValuesAreEscaped() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        System.assertEquals('1F\\_T\\%', ClassRuleBuilderController.escapeLike('1F_T%'), 'Wildcards escaped');
    }
}