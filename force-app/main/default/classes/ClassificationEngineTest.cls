/**
 * @description MIB-150. Tests for ClassificationEngine and the Class Rule / Class Guide triggers.
 * The background job is switched off here (ClassGuideApplyBatchTest covers it).
 */
@isTest
private class ClassificationEngineTest {

    // ---------------------------------------------------------------- helpers

    static VIN_Detail__c vin(String eth, String make, String model, String trim, String squish) {
        return new VIN_Detail__c(
            Ethnicity__c = eth, MAK_NM__c = make, MDL_DESC__c = model, TRIM_DESC__c = trim,
            BDY_STYLE_CD__c = 'PK', BODY_STYLE_DESC__c = 'PICKUP', DRV_TYP_CD__c = '4WD',
            ENG_FUEL_DESC__c = 'GAS', MDL_YR__c = '2022', NCI_MAK_ABBR_CD__c = make.left(4),
            VIN_SIGNI_PATTRN_MASK__c = squish);
    }

    static Class_Guide__c guide(String name, Boolean active) {
        return new Class_Guide__c(Name = name, Partner__c = 'Amtrust', Purchase_Type__c = 'Used', Active__c = active);
    }

    static Class_Rule__c rule(Id guideId, String cls, String eth, String makes, String models) {
        return new Class_Rule__c(Class_Guide__c = guideId, Class__c = cls, Ethnicity__c = eth, Makes__c = makes,
            Models__c = models, Active__c = true);
    }

    static List<VIN_Detail__c> reload(List<VIN_Detail__c> vins) {
        Set<Id> ids = new Map<Id, VIN_Detail__c>(vins).keySet();
        return Database.query('SELECT ' + ClassificationEngine.vinSelectList() + ' FROM VIN_Detail__c WHERE Id IN :ids');
    }

    static ClassificationEngine.Result run(List<VIN_Detail__c> vins, Boolean dryRun) {
        return ClassificationEngine.classify(reload(vins), ClassificationEngine.activeGuides(null), dryRun);
    }

    static Map<Id, VIN_Class__c> classesByVin(Id guideId) {
        Map<Id, VIN_Class__c> out = new Map<Id, VIN_Class__c>();
        for (VIN_Class__c vc : [SELECT Id, Squish_VIN__c, Class__c, Class_Rule__c, Class_Guide__c, Class_Guide_Name__c,
                                       Guide_VIN_Key__c, Partner__c, Purchase_Type__c
                                FROM VIN_Class__c WHERE Class_Guide__c = :guideId]) {
            out.put(vc.Squish_VIN__c, vc);
        }
        return out;
    }

    // ---------------------------------------------------------------- engine

    @isTest
    static void mostSpecificRuleWins() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        VIN_Detail__c f350 = vin('American', 'FORD', 'F350', 'XLT', '1FT7W2BT*NE******');
        VIN_Detail__c explorer = vin('American', 'FORD', 'EXPLORER', 'XLT', '1FMSK8DH*NG******');
        insert new List<VIN_Detail__c>{ f350, explorer };
        Class_Guide__c g = guide('TEST GUIDE A', true);
        insert g;
        Class_Rule__c general = rule(g.Id, '3', 'American', 'FORD', null);
        Class_Rule__c specific = rule(g.Id, '5', 'American', 'FORD', 'F350; EXCURSION');
        insert new List<Class_Rule__c>{ general, specific };

        Test.startTest();
        ClassificationEngine.Result res = run(new List<VIN_Detail__c>{ f350, explorer }, false);
        Test.stopTest();

        Map<Id, VIN_Class__c> byVin = classesByVin(g.Id);
        System.assertEquals(2, byVin.size(), 'One VIN Class per VIN for the guide');
        System.assertEquals('5', byVin.get(f350.Id).Class__c, 'The more specific rule wins for the F350');
        System.assertEquals(specific.Id, byVin.get(f350.Id).Class_Rule__c, 'Rule lookup set');
        System.assertEquals('3', byVin.get(explorer.Id).Class__c, 'The make rule covers other models');
        VIN_Class__c vc = byVin.get(f350.Id);
        System.assertEquals('TEST GUIDE A', vc.Class_Guide_Name__c, 'Guide name kept for rating');
        System.assertEquals('Amtrust', vc.Partner__c, 'Partner copied from the guide');
        System.assertEquals('Used', vc.Purchase_Type__c, 'Purchase type copied from the guide');
        System.assertEquals(String.valueOf(g.Id) + String.valueOf(f350.Id), vc.Guide_VIN_Key__c, 'Unique key set');
        System.assertEquals(2, res.inserted, 'Two inserts');
        System.assertEquals(0, res.errors, 'No errors');

        // Running again changes nothing.
        ClassificationEngine.Result again = run(new List<VIN_Detail__c>{ f350, explorer }, false);
        System.assertEquals(0, again.inserted + again.updated + again.deleted, 'A second run is a no-op');
    }

    @isTest
    static void tieGoesToOldestRule() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        VIN_Detail__c v = vin('Asian', 'KIA', 'SOUL', 'LX', 'KNDJ23AU*N7******');
        insert v;
        Class_Guide__c g = guide('TEST GUIDE B', true);
        insert g;
        Class_Rule__c newer = rule(g.Id, '4', 'Asian', 'KIA', 'SOUL');
        Class_Rule__c older = rule(g.Id, '2', 'Asian', 'KIA', 'SOUL; RIO');
        insert new List<Class_Rule__c>{ newer, older };
        Test.setCreatedDate(older.Id, Datetime.now().addDays(-10));
        Test.setCreatedDate(newer.Id, Datetime.now().addDays(-1));

        ClassificationEngine.Result res = run(new List<VIN_Detail__c>{ v }, false);

        System.assertEquals(1, res.ties, 'The tie is counted');
        System.assertEquals('2', classesByVin(g.Id).get(v.Id).Class__c, 'Same specificity: the oldest rule wins');
    }

    @isTest
    static void noMatchRemovesClassAndListsVin() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        VIN_Detail__c v = vin('American', 'RAM', '2500', 'SLT', '3C6UR5DL*NG******');
        insert v;
        Class_Guide__c g = guide('TEST GUIDE C', true);
        insert g;
        Class_Rule__c r = rule(g.Id, '5', 'American', 'RAM', '2500');
        insert r;
        run(new List<VIN_Detail__c>{ v }, false);
        System.assertEquals(1, classesByVin(g.Id).size(), 'Classified first');

        r.Active__c = false;
        update r;
        ClassificationEngine.Result res = run(new List<VIN_Detail__c>{ v }, false);

        System.assertEquals(0, classesByVin(g.Id).size(), 'Class removed when no rule matches');
        System.assertEquals(1, res.deleted, 'One delete');
        System.assertEquals(1, res.unclassifiedDelta.get(g.Id), 'Unclassified count goes up by one');
        System.assertEquals(-1, res.ruleDelta.get(r.Id), 'Rule count goes down by one');
        VIN_Detail__c after = reload(new List<VIN_Detail__c>{ v })[0];
        System.assertEquals('TEST GUIDE C', after.Unclassified_Guides__c, 'VIN listed as unclassified for the guide');

        r.Active__c = true;
        update r;
        run(new List<VIN_Detail__c>{ v }, false);
        after = reload(new List<VIN_Detail__c>{ v })[0];
        System.assertEquals(null, after.Unclassified_Guides__c, 'Removed from the unclassified list once a rule matches');
        System.assertEquals(1, classesByVin(g.Id).size(), 'Classified again');
    }

    @isTest
    static void prefixAspirationAndBlankValues() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        VIN_Detail__c turbo = vin('American', 'FORD', 'F150', null, '1FTFW1E8*NF******');
        turbo.ENG_ASP_TRBL_CHGR_CD__c = true;
        VIN_Detail__c plain = vin('American', 'FORD', 'F150', null, '1FTFW1E5*NF******');
        VIN_Detail__c otherPrefix = vin('American', 'FORD', 'F150', null, '2FTFW1E8*NF******');
        otherPrefix.ENG_ASP_TRBL_CHGR_CD__c = true;
        VIN_Detail__c withTrim = vin('American', 'FORD', 'F150', 'LARIAT', '1FTFW1E9*NF******');
        withTrim.ENG_ASP_TRBL_CHGR_CD__c = true;
        List<VIN_Detail__c> vins = new List<VIN_Detail__c>{ turbo, plain, otherPrefix, withTrim };
        insert vins;
        Class_Guide__c g = guide('TEST GUIDE D', true);
        insert g;
        Class_Rule__c base = rule(g.Id, '3', 'American', 'FORD', 'F150');
        Class_Rule__c special = rule(g.Id, '6', 'American', 'FORD', 'F150');
        special.VIN_Prefixes__c = '1FT';
        special.Aspiration__c = 'Is Turbocharged';
        special.Trims__c = '(blank)';
        insert new List<Class_Rule__c>{ base, special };

        run(vins, false);
        Map<Id, VIN_Class__c> byVin = classesByVin(g.Id);

        System.assertEquals('6', byVin.get(turbo.Id).Class__c, 'Prefix, turbo and blank trim all match');
        System.assertEquals('3', byVin.get(plain.Id).Class__c, 'Not turbocharged: falls back to the base rule');
        System.assertEquals('3', byVin.get(otherPrefix.Id).Class__c, 'Other prefix: base rule');
        System.assertEquals('3', byVin.get(withTrim.Id).Class__c, 'A trim value does not match (blank)');
    }

    @isTest
    static void oldRowsLeftAloneUntilTakeOver() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        VIN_Detail__c v = vin('European', 'MERCEDES-BENZ', 'SPRINTER', null, 'W1Y4ECHY*NT******');
        insert v;
        Class_Guide__c g = guide('TEST GUIDE E', true);
        insert g;
        insert rule(g.Id, 'NE', 'European', 'MERCEDES-BENZ', 'SPRINTER');
        VIN_Class__c old1 = new VIN_Class__c(Squish_VIN__c = v.Id, Class_Guide_Name__c = 'TEST GUIDE E', Class__c = '8', Partner__c = 'Amtrust');
        VIN_Class__c old2 = new VIN_Class__c(Squish_VIN__c = v.Id, Class_Guide_Name__c = 'TEST GUIDE E', Class__c = '8', Partner__c = 'Amtrust');
        insert new List<VIN_Class__c>{ old1, old2 };

        ClassificationEngine.Result before = run(new List<VIN_Detail__c>{ v }, false);
        System.assertEquals(1, before.skippedOld, 'Old row not touched before the switch-over');
        System.assertEquals(2, [SELECT COUNT() FROM VIN_Class__c WHERE Squish_VIN__c = :v.Id], 'Nothing added or deleted');
        System.assertEquals('8', [SELECT Class__c FROM VIN_Class__c WHERE Id = :old1.Id].Class__c, 'Old class unchanged');

        g.Take_Over_Existing_Classes__c = true;
        update g;
        ClassificationEngine.Result after = run(new List<VIN_Detail__c>{ v }, false);

        List<VIN_Class__c> rows = [SELECT Id, Class__c, Class_Guide__c, Guide_VIN_Key__c FROM VIN_Class__c WHERE Squish_VIN__c = :v.Id];
        System.assertEquals(1, rows.size(), 'Duplicate row removed');
        System.assertEquals(old1.Id, rows[0].Id, 'The oldest row is kept and updated');
        System.assertEquals('NE', rows[0].Class__c, 'Class set by the rule');
        System.assertEquals(g.Id, rows[0].Class_Guide__c, 'Guide lookup backfilled');
        System.assertNotEquals(null, rows[0].Guide_VIN_Key__c, 'Key backfilled');
        System.assertEquals(1, after.updated, 'One update');
        System.assertEquals(1, after.deleted, 'One delete');
    }

    @isTest
    static void dryRunReportsWithoutSaving() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        VIN_Detail__c matched = vin('Asian', 'SUBARU', 'OUTBACK', null, '4S4BTANC*N3******');
        VIN_Detail__c unmatched = vin('Asian', 'SUBARU', 'BRZ', null, 'JF1ZDBE1*N9******');
        insert new List<VIN_Detail__c>{ matched, unmatched };
        Class_Guide__c g = guide('TEST GUIDE F', true);
        g.Take_Over_Existing_Classes__c = true;
        insert g;
        insert rule(g.Id, '3', 'Asian', 'SUBARU', 'OUTBACK');
        insert new VIN_Class__c(Squish_VIN__c = matched.Id, Class_Guide_Name__c = 'TEST GUIDE F', Class__c = '2', Partner__c = 'Amtrust');

        ClassificationEngine.Result res = run(new List<VIN_Detail__c>{ matched, unmatched }, true);

        Map<String, Integer> byAction = new Map<String, Integer>();
        for (ClassificationEngine.Change c : res.changes) {
            byAction.put(c.action, (byAction.containsKey(c.action) ? byAction.get(c.action) : 0) + 1);
        }
        System.assertEquals(1, byAction.get('Update'), 'Class change reported');
        System.assertEquals(1, byAction.get('Unclassified'), 'No-match VIN reported');
        System.assertEquals('2', [SELECT Class__c FROM VIN_Class__c WHERE Squish_VIN__c = :matched.Id].Class__c, 'Nothing saved');
        System.assertEquals(null, reload(new List<VIN_Detail__c>{ unmatched })[0].Unclassified_Guides__c, 'VIN Detail not changed');
    }

    @isTest
    static void inactiveGuidesAreIgnored() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        VIN_Detail__c v = vin('American', 'JEEP', 'WRANGLER', null, '1C4HJXDG*NW******');
        insert v;
        Class_Guide__c g = guide('TEST GUIDE G', false);
        insert g;
        insert rule(g.Id, '5', 'American', 'JEEP', 'WRANGLER');

        ClassificationEngine.Result res = run(new List<VIN_Detail__c>{ v }, false);

        System.assertEquals(0, res.inserted, 'Inactive guide not applied');
        System.assertEquals(0, [SELECT COUNT() FROM VIN_Class__c WHERE Squish_VIN__c = :v.Id], 'No VIN Class');
    }

    // ---------------------------------------------------------------- triggers

    @isTest
    static void ruleIsTidiedAndScored() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        Class_Guide__c g = guide('TEST GUIDE H', false);
        insert g;
        Class_Rule__c r = rule(g.Id, ' 5 ', 'American', 'FORD', ' F150 ;f150;; F250 ');
        insert r;

        r = [SELECT Models__c, Class__c, Specificity__c, Apply_Status__c, Matched_VIN_Count__c FROM Class_Rule__c WHERE Id = :r.Id];
        System.assertEquals('F150; F250', r.Models__c, 'Values trimmed, repeats dropped');
        System.assertEquals('5', r.Class__c, 'Class trimmed');
        System.assertEquals(3, r.Specificity__c, 'Ethnicity, makes and models filled in');
        System.assertEquals('Pending', r.Apply_Status__c, 'New rule waits for the apply');
        System.assertEquals(0, r.Matched_VIN_Count__c, 'Count starts at zero');

        r.Apply_Status__c = 'Applied';
        update r;
        r.Makes__c = 'FORD; LINCOLN';
        update r;
        r = [SELECT Apply_Status__c, Previous_Scope__c, Specificity__c FROM Class_Rule__c WHERE Id = :r.Id];
        System.assertEquals('Pending', r.Apply_Status__c, 'Criteria change queues an apply');
        System.assert(r.Previous_Scope__c.contains('FORD'), 'Old makes kept so their VINs are re-checked');

        r.Apply_Status__c = 'Applied';
        update r;
        r.Matched_VIN_Count__c = 10;
        update r;
        System.assertEquals('Applied', [SELECT Apply_Status__c FROM Class_Rule__c WHERE Id = :r.Id].Apply_Status__c,
            'Counter changes do not queue an apply');
    }

    @isTest
    static void rulesCannotBeDeleted() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        Class_Guide__c g = guide('TEST GUIDE I', false);
        insert g;
        Class_Rule__c r = rule(g.Id, '5', 'American', 'FORD', null);
        insert r;
        Database.DeleteResult dr = Database.delete(r, false);
        System.assert(!dr.isSuccess(), 'Delete blocked');
    }

    @isTest
    static void ruleNeedsEthnicityAndMakes() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        Class_Guide__c g = guide('TEST GUIDE J', false);
        insert g;
        Database.SaveResult sr = Database.insert(rule(g.Id, '5', 'American', null, null), false);
        System.assert(!sr.isSuccess(), 'Makes required');
    }

    @isTest
    static void guideNamesAreUniqueAndActiveGuidesKept() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        Class_Guide__c g = guide('TEST GUIDE K', true);
        insert g;
        System.assertEquals('Pending', [SELECT Apply_Status__c FROM Class_Guide__c WHERE Id = :g.Id].Apply_Status__c,
            'An active new guide waits for a full apply');

        Database.SaveResult dup = Database.insert(guide('test guide k', false), false);
        System.assert(!dup.isSuccess(), 'Duplicate name blocked, case ignored');

        Database.DeleteResult dr = Database.delete(g, false);
        System.assert(!dr.isSuccess(), 'Active guide cannot be deleted');

        g.Active__c = false;
        update g;
        g.Name = 'TEST GUIDE K2';
        update g;
        g.Active__c = true;
        g.Apply_Status__c = 'Applied';
        update g;
        System.assertEquals('Pending', [SELECT Apply_Status__c FROM Class_Guide__c WHERE Id = :g.Id].Apply_Status__c,
            'Activating queues a full apply');
    }

    @isTest
    static void valueParsing() {
        System.assertEquals(new Set<String>{ 'A', '', 'B C' }, ClassificationEngine.parseValues(' a ;(blank); b c ;'), 'Values');
        System.assertEquals(new Set<String>{ ClassificationEngine.ASP_SUPER, ClassificationEngine.ASP_TURBO, ClassificationEngine.ASP_NORMAL },
            ClassificationEngine.parseAspiration('Is Supercharged; Turbocharged; Normally Aspirated'), 'Old and new aspiration labels');
        System.assert(!ClassificationEngine.differs('A', 'A'), 'Same');
        System.assert(ClassificationEngine.differs('a', 'A'), 'Case counts');
        System.assert(ClassificationEngine.differs(null, 'A'), 'Null vs value');
    }
}