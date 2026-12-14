/**
 * @description MIB-150 Stage 3. Tests for ClassGuideMigration (old Rule text reading), ClassGuideMigrationBatch,
 * ClassGuideDifferencesBatch and ClassGuideMigrationController.
 */
@isTest
private class ClassGuideMigrationTest {

    static final String OLD_GUIDE = 'OLD TEST GUIDE M';

    static VIN_Detail__c vin(String eth, String make, String model, String trim, String fuel, String squish) {
        return new VIN_Detail__c(
            Ethnicity__c = eth, MAK_NM__c = make, MDL_DESC__c = model, TRIM_DESC__c = trim,
            BDY_STYLE_CD__c = 'PK', BODY_STYLE_DESC__c = 'PICKUP', DRV_TYP_CD__c = '4WD',
            ENG_FUEL_DESC__c = fuel, MDL_YR__c = '2022', NCI_MAK_ABBR_CD__c = make.left(4),
            VIN_SIGNI_PATTRN_MASK__c = squish);
    }

    static VIN_Class__c oldRow(Id vinId, String cls, String ruleText) {
        return new VIN_Class__c(Squish_VIN__c = vinId, Class_Guide_Name__c = OLD_GUIDE, Class__c = cls,
            Partner__c = 'MBI', Rule__c = ruleText);
    }

    static List<ContentVersion> files(Id guideId) {
        Set<Id> docIds = new Set<Id>();
        for (ContentDocumentLink l : [SELECT ContentDocumentId FROM ContentDocumentLink WHERE LinkedEntityId = :guideId]) {
            docIds.add(l.ContentDocumentId);
        }
        return [SELECT Title, Description, VersionData FROM ContentVersion WHERE ContentDocumentId IN :docIds AND IsLatest = true];
    }

    // ---------------------------------------------------------------- parse

    @isTest
    static void readsTheOldRuleText() {
        ClassGuideMigration.ParsedRule p = ClassGuideMigration.parse(
            '[Ethnicity] = American\n[Makes] = RAM\n[Models] = 2500, 1500, 1500 CLASSIC \n[Fuel] = Diesel\n[Drivetrain] = 4RD');
        System.assert(p.isValid(), 'Valid: ' + p.problems);
        System.assertEquals('American', p.criteria.get('Ethnicity__c'));
        System.assertEquals('RAM', p.criteria.get('Makes__c'));
        System.assertEquals('2500; 1500; 1500 CLASSIC', p.criteria.get('Models__c'), 'Trailing space dropped');
        System.assertEquals('Diesel', p.criteria.get('Fuels__c'));
        System.assertEquals('4RD', p.criteria.get('Drives__c'));
        System.assertEquals(false, p.allMakes);

        ClassGuideMigration.ParsedRule a = ClassGuideMigration.parse(
            '[Ethnicity] = European\n[Makes] = All Makes\n[Models] = All Models \n[Trims] = LX, \n'
            + '[Cylinders] = 4, 6\n[Cylinders] = Is Turbocharged, Normally Aspirated\n[Tonnage] = , 1\n[VIN Prefix] = WDD');
        System.assert(a.isValid(), 'Valid: ' + a.problems);
        System.assert(a.allMakes, 'All Makes noted');
        System.assertEquals(null, a.criteria.get('Makes__c'), 'Makes filled per make later');
        System.assertEquals(null, a.criteria.get('Models__c'), 'All Models = blank Models');
        System.assertEquals('LX; (blank)', a.criteria.get('Trims__c'), 'Trailing comma = blank choice');
        System.assertEquals('4; 6', a.criteria.get('Cylinders__c'));
        System.assertEquals('Turbocharged; Normally Aspirated', a.criteria.get('Aspiration__c'), 'Second [Cylinders] is aspiration');
        System.assertEquals('(blank); 1', a.criteria.get('Tonnages__c'));
        System.assertEquals('WDD', a.criteria.get('VIN_Prefixes__c'));

        // Same rule written differently gives the same key.
        System.assertEquals(
            ClassGuideMigration.parse('[Ethnicity] = American\n[Makes] = FORD\n[Models] = F150 ').key(),
            ClassGuideMigration.parse('[Ethnicity] = american\n[Makes] = Ford\n[Models] = F150').key());

        System.assert(!ClassGuideMigration.parse('').isValid(), 'Blank text');
        System.assert(!ClassGuideMigration.parse('[Makes] = FORD').isValid(), 'No ethnicity');
        System.assert(!ClassGuideMigration.parse('[Ethnicity] = Asian').isValid(), 'No makes');
        System.assert(!ClassGuideMigration.parse('[Ethnicity] = Asian\n[Makes] = KIA\n[Color] = Red').isValid(), 'Unknown label');
        System.assert(!ClassGuideMigration.parse('[Ethnicity] = Asian\n[Makes] = KIA\nsomething').isValid(), 'Unreadable line');
        System.assert(!ClassGuideMigration.parse('[Ethnicity] = Asian\n[Makes] = KIA\n[Makes] = HONDA').isValid(), 'Label twice');
    }

    @isTest
    static void csvCellsAreQuoted() {
        System.assertEquals('plain', ClassGuideMigration.csvCell('plain'));
        System.assertEquals('"a, b"', ClassGuideMigration.csvCell('a, b'));
        System.assertEquals('"say ""hi"""', ClassGuideMigration.csvCell('say "hi"'));
        System.assertEquals('', ClassGuideMigration.csvCell(null));
        ClassGuideMigration.makesOverride = new Map<String, List<String>>{ 'EUROPEAN' => new List<String>{ 'BMW', 'All Makes', 'bmw', 'AUDI' } };
        System.assertEquals(new List<String>{ 'BMW', 'AUDI' }, ClassGuideMigration.makesFor('European'), 'All Makes label and repeats left out');
    }

    // ---------------------------------------------------------------- migration

    @isTest
    static void migratesOldRulesIntoAnInactiveGuide() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        ClassGuideMigration.makesOverride = new Map<String, List<String>>{ 'EUROPEAN' => new List<String>{ 'BMW', 'AUDI' } };
        VIN_Detail__c f150 = vin('American', 'FORD', 'F150', 'XLT', 'GAS', '1FTFW1E5*NF******');
        VIN_Detail__c f150b = vin('American', 'FORD', 'F150', 'LARIAT', 'GAS', '1FTFW1E8*NF******');
        VIN_Detail__c f150c = vin('American', 'FORD', 'F150', 'XL', 'GAS', '1FTFW1EB*NF******');
        VIN_Detail__c bmw = vin('European', 'BMW', 'I4', 'M50', 'ELECTRIC', 'WBY73AW0*NF******');
        VIN_Detail__c ram = vin('American', 'RAM', '1500', 'BIG HORN', 'GAS', '1C6SRFFT*NN******');
        insert new List<VIN_Detail__c>{ f150, f150b, f150c, bmw, ram };

        String fordText = '[Ethnicity] = American\n[Makes] = FORD\n[Models] = F150 ';
        String evText = '[Ethnicity] = European\n[Makes] = All Makes\n[Models] = All Models \n[Fuel] = ELECTRIC';
        insert new List<VIN_Class__c>{
            oldRow(f150.Id, '3', fordText),
            oldRow(f150b.Id, '3', fordText.trim()),        // same rule, written without the trailing space
            oldRow(f150c.Id, '4', fordText),               // minority class for the same rule
            oldRow(bmw.Id, 'EV', evText),
            oldRow(ram.Id, null, '[Ethnicity] = American\n[Makes] = RAM\n[Models] = 1500 ')  // no class: migrated as NE
        };

        Test.startTest();
        ClassGuideMigration.migrate(OLD_GUIDE, false);
        Test.stopTest();

        Class_Guide__c g = [SELECT Id, Name, Active__c, Partner__c, Take_Over_Existing_Classes__c FROM Class_Guide__c WHERE Name = :OLD_GUIDE];
        System.assertEquals(false, g.Active__c, 'Migrated guide starts inactive');
        System.assertEquals(false, g.Take_Over_Existing_Classes__c, 'Old rows protected');
        System.assertEquals('MBI', g.Partner__c, 'Partner from the old rows');

        List<Class_Rule__c> rules = [SELECT Class__c, Ethnicity__c, Makes__c, Models__c, Fuels__c, Active__c, Specificity__c, Migration_Source__c
                                     FROM Class_Rule__c WHERE Class_Guide__c = :g.Id];
        System.assertEquals(4, rules.size(), 'FORD rule, RAM rule (no class, so NE) and one EV rule per European make: ' + rules);
        Map<String, Class_Rule__c> byMake = new Map<String, Class_Rule__c>();
        for (Class_Rule__c r : rules) {
            byMake.put(r.Makes__c, r);
        }
        System.assertEquals('3', byMake.get('FORD').Class__c, 'Class on most rows wins');
        System.assertEquals('F150', byMake.get('FORD').Models__c);
        System.assert(byMake.get('FORD').Migration_Source__c.contains('also class 4 on 1 old rows'), byMake.get('FORD').Migration_Source__c);
        System.assertEquals('NE', byMake.get('RAM').Class__c, 'Old rows with no class migrate as NE');
        System.assert(byMake.get('RAM').Migration_Source__c.contains('migrated as class NE'), byMake.get('RAM').Migration_Source__c);
        System.assertEquals('EV', byMake.get('BMW').Class__c);
        System.assertEquals('ELECTRIC', byMake.get('AUDI').Fuels__c);
        System.assertEquals(null, byMake.get('AUDI').Models__c, 'All Models = blank');
        System.assertEquals(3, byMake.get('AUDI').Specificity__c, 'Ethnicity, make, fuel');

        List<ContentVersion> logs = files(g.Id);
        System.assertEquals(1, logs.size(), 'Migration log saved on the guide');
        System.assert(logs[0].Title.startsWith('Migration log'), logs[0].Title);
        System.assert(logs[0].Description.contains('5 old VIN Classes read'), logs[0].Description);
        System.assertEquals(5, [SELECT COUNT() FROM VIN_Class__c WHERE Class_Guide_Name__c = :OLD_GUIDE AND Class_Guide__c = null],
            'Old VIN Classes untouched');
    }

    @isTest
    static void migrateRefusesBadStarts() {
        try {
            ClassGuideMigration.migrate('NO SUCH GUIDE', false);
            System.assert(false, 'Expected an error');
        } catch (ClassGuideMigration.MigrationException e) {
            System.assert(e.getMessage().contains('No old VIN Classes'), e.getMessage());
        }
        try {
            ClassGuideMigration.migrate(' ', false);
            System.assert(false, 'Expected an error');
        } catch (ClassGuideMigration.MigrationException e) {
            System.assert(e.getMessage().contains('Give the old class guide name'), e.getMessage());
        }
        ClassGuideApplyBatch.dispatchDisabled = true;
        Class_Guide__c g = new Class_Guide__c(Name = OLD_GUIDE, Partner__c = 'MBI', Active__c = false);
        insert g;
        insert new Class_Rule__c(Class_Guide__c = g.Id, Class__c = '1', Ethnicity__c = 'Asian', Makes__c = 'KIA', Active__c = true);
        try {
            ClassGuideMigration.migrate(OLD_GUIDE, false);
            System.assert(false, 'Expected an error');
        } catch (ClassGuideMigration.MigrationException e) {
            System.assert(e.getMessage().contains('already has rules'), e.getMessage());
        }
    }

    // ---------------------------------------------------------------- differences report

    @isTest
    static void differencesReportComparesWithoutSaving() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        VIN_Detail__c same = vin('American', 'FORD', 'F150', 'XLT', 'GAS', '1FTFW1E5*NF******');
        VIN_Detail__c changes = vin('American', 'FORD', 'F250', 'XLT', 'GAS', '1FT7W2B6*NE******');
        VIN_Detail__c loses = vin('Asian', 'KIA', 'SOUL', 'LX', 'GAS', 'KNDJ23AU*N7******');
        VIN_Detail__c gets = vin('American', 'FORD', 'RANGER', 'XL', 'GAS', '1FTER4FH*NL******');
        VIN_Detail__c still = vin('Asian', 'KIA', 'RIO', 'LX', 'GAS', '3KPA24AD*NE******');
        VIN_Detail__c blank = vin('American', 'FORD', 'EXPLORER', 'XLT', 'GAS', '1FMSK8DH*NG******');
        insert new List<VIN_Detail__c>{ same, changes, loses, gets, still, blank };
        insert new List<VIN_Class__c>{
            oldRow(same.Id, '3', 'x'), oldRow(changes.Id, '2', 'x'), oldRow(loses.Id, '1', 'x'), oldRow(blank.Id, null, 'x') };

        Class_Guide__c g = new Class_Guide__c(Name = OLD_GUIDE, Partner__c = 'MBI', Active__c = false);
        insert g;
        Class_Rule__c ford = new Class_Rule__c(Class_Guide__c = g.Id, Class__c = '3', Ethnicity__c = 'American',
            Makes__c = 'FORD', Active__c = true);
        insert ford;

        Test.startTest();
        Database.executeBatch(new ClassGuideDifferencesBatch(g.Id), ClassGuideDifferencesBatch.SCOPE_SIZE);
        Test.stopTest();

        ContentVersion cv = files(g.Id)[0];
        System.assert(cv.Title.startsWith('Differences - ' + OLD_GUIDE), cv.Title);
        System.assert(cv.Description.contains('6 VINs'), cv.Description);
        System.assert(cv.Description.contains(ClassGuideDifferencesBatch.GETS_BLANK + ' 1'), cv.Description);
        System.assert(cv.Description.contains(ClassGuideDifferencesBatch.SAME + ' 1'), cv.Description);
        System.assert(cv.Description.contains(ClassGuideDifferencesBatch.CHANGES + ' 1'), cv.Description);
        System.assert(cv.Description.contains(ClassGuideDifferencesBatch.LOSES + ' 1'), cv.Description);
        System.assert(cv.Description.contains(ClassGuideDifferencesBatch.GETS_NEW + ' 1'), cv.Description);
        System.assert(cv.Description.contains(ClassGuideDifferencesBatch.STILL + ' 1'), cv.Description);
        String csv = cv.VersionData.toString();
        System.assert(csv.startsWith('Outcome,Make,Model,Years'), csv);
        System.assert(csv.contains('Class changes,FORD,F250,2022,2,3,'), csv);

        // Dry run: VIN Classes unchanged, no new rows, no unclassified flags.
        System.assertEquals(4, [SELECT COUNT() FROM VIN_Class__c WHERE Class_Guide_Name__c = :OLD_GUIDE]);
        System.assertEquals('2', [SELECT Class__c FROM VIN_Class__c WHERE Squish_VIN__c = :changes.Id].Class__c);
        System.assertEquals(0, [SELECT COUNT() FROM VIN_Detail__c WHERE Unclassified_Guides__c != null]);
        // Counts filled on the inactive guide.
        System.assertEquals(4, [SELECT Matched_VIN_Count__c FROM Class_Rule__c WHERE Id = :ford.Id].Matched_VIN_Count__c);
        System.assertEquals(2, [SELECT Unclassified_VIN_Count__c FROM Class_Guide__c WHERE Id = :g.Id].Unclassified_VIN_Count__c);
    }

    @isTest
    static void reportLinesStopAtTheLimit() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        ClassGuideDifferencesBatch.maxLines = 1;
        VIN_Detail__c a = vin('American', 'FORD', 'F150', 'XLT', 'GAS', '1FTFW1E5*NF******');
        VIN_Detail__c b = vin('American', 'FORD', 'F250', 'XLT', 'GAS', '1FT7W2B6*NE******');
        insert new List<VIN_Detail__c>{ a, b };
        Class_Guide__c g = new Class_Guide__c(Name = OLD_GUIDE, Partner__c = 'MBI', Active__c = false);
        insert g;
        insert new Class_Rule__c(Class_Guide__c = g.Id, Class__c = '3', Ethnicity__c = 'American', Makes__c = 'FORD', Active__c = true);

        Test.startTest();
        Database.executeBatch(new ClassGuideDifferencesBatch(g.Id), ClassGuideDifferencesBatch.SCOPE_SIZE);
        Test.stopTest();

        ContentVersion cv = files(g.Id)[0];
        System.assert(cv.Description.contains('Line limit reached'), cv.Description);
        System.assert(cv.VersionData.toString().contains('report line limit reached'), cv.VersionData.toString());
    }

    // ---------------------------------------------------------------- action

    @isTest
    static void actionStartsTheReportAndListsFiles() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        VIN_Detail__c v = vin('American', 'FORD', 'F150', 'XLT', 'GAS', '1FTFW1E5*NF******');
        insert v;
        Class_Guide__c g = new Class_Guide__c(Name = OLD_GUIDE, Partner__c = 'MBI', Active__c = false);
        insert g;

        try {
            ClassGuideMigrationController.runReport(g.Id);
            System.assert(false, 'Expected an error');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('no active rules'), e.getMessage());
        }
        insert new Class_Rule__c(Class_Guide__c = g.Id, Class__c = '3', Ethnicity__c = 'American', Makes__c = 'FORD', Active__c = true);

        Test.startTest();
        String msg = ClassGuideMigrationController.runReport(g.Id);
        Test.stopTest();
        System.assert(msg.contains('Differences report started'), msg);

        ClassGuideMigrationController.Info details = ClassGuideMigrationController.getInfo(g.Id);
        System.assertEquals(OLD_GUIDE, details.guideName);
        System.assertEquals(1, details.activeRuleCount);
        System.assertEquals(1, details.files.size(), 'Report file listed');
        System.assert(details.files[0].title.startsWith('Differences'), details.files[0].title);
    }
}