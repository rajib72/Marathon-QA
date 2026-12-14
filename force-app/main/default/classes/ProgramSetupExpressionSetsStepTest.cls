@isTest
private class ProgramSetupExpressionSetsStepTest {
    private static final Id SET_VERSION_ID = '9QL000000000001';

    /** A Home setup for 'Prod A' with one coverage: source Elite -> new Elite Plus. */
    private static Program_Setup__c setup(String rateSet, String rateMatrix, String optionMatrix) {
        Program_Setup__c ps = new Program_Setup__c(Setup_Type__c = 'New_Program', Contract_Type__c = 'Home',
            Source_Product__c = 'Prod A', Rate_Set__c = rateSet, Effective_Date__c = Date.newInstance(2027, 1, 1),
            Steps_Selected__c = 'Expression_Sets', Status__c = 'In_Progress');
        Database.insert(ps, AccessLevel.SYSTEM_MODE);
        Coverage_Level__c elite = new Coverage_Level__c(Name = 'Elite');
        Database.insert(elite, AccessLevel.SYSTEM_MODE);
        Database.insert(new Program_Setup_Coverage__c(Program_Setup__c = ps.Id, Source_Coverage_Level__c = elite.Id,
            New_Coverage_Level_Name__c = 'Elite Plus', Rate_Matrix__c = rateMatrix, Option_Matrix__c = optionMatrix),
            AccessLevel.SYSTEM_MODE);
        ProgramSetupSourceService.testRows = new List<Map<String, Object>>{
            new Map<String, Object>{ 'Product' => 'Prod A', 'CoverageLevel' => 'Elite', 'RateSet' => 'Prog A',
                'OptionSets' => 'Opt A', 'SurchargeSets' => 'Sur A' }
        };
        return ps;
    }

    private static ProgramSetupStep.Result runAll(Id setupId) {
        ProgramSetupStep.Context c = new ProgramSetupStep.Context();
        c.setup = [SELECT Id, Name, Setup_Type__c, Contract_Type__c, Source_Product__c, Product__c, Rate_Set__c, Option_Set__c,
                          Surcharge_Set__c, Effective_Date__c FROM Program_Setup__c WHERE Id = :setupId WITH SYSTEM_MODE];
        c.coverages = ProgramSetupRunner.coverages(setupId);
        c.phase = 0;
        c.state = new Map<String, Object>();
        ProgramSetupStep.Result r;
        for (Integer i = 0; i < 6; i++) {
            r = new ProgramSetupExpressionSetsStep().run(c);
            if (r.status != ProgramSetupStep.NEXT) {
                return r;
            }
            c.phase = r.nextPhase;
            c.state = (Map<String, Object>) JSON.deserializeUntyped(JSON.serialize(r.state));
        }
        return r;
    }

    @isTest
    static void addsANewVersionWithTheNewRouteAndLeavesTheOldOneOn() {
        Program_Setup__c ps = setup('Prog B', 'Prog_B_Elite_Plus', 'Opt_Mx');
        ProgramSetupExpressionSetService.testRouting = new Map<String, Map<String, String>>{
            'Rate_Sets' => new Map<String, String>{ 'Prog A|Elite' => 'Mx_Elite' },
            'Options_Sets' => new Map<String, String>{ 'Opt A|Elite' => 'Opt_Elite', 'Opt A|Elite Plus' => 'Opt_Mx' }
        };
        ProgramSetupTestMock m = new ProgramSetupTestMock();
        m.components.put('Rate_Sets', ProgramSetupTestMock.expressionSet('Rate_Sets', 'Rate_Sets_V2'));
        Test.setMock(HttpCalloutMock.class, m);
        ProgramSetupExpressionSetService.testVersions = new List<ProgramSetupExpressionSetService.SetVersion>{
            new ProgramSetupExpressionSetService.SetVersion(SET_VERSION_ID, 'Rate_Sets_V2', 2, true,
                Datetime.newInstanceGmt(2024, 12, 4), null)
        };
        ProgramSetupExpressionSetService.testUpdates = new List<ExpressionSetVersion>();

        Test.startTest();
        ProgramSetupStep.Result r = runAll(ps.Id);
        Test.stopTest();

        Assert.areEqual(ProgramSetupStep.MANUAL, r.status, r.message);
        Assert.isTrue(r.message.contains('Rate_Sets Rate_Sets_V30 (1 routes)'), r.message);
        Assert.isTrue(r.message.contains('switch off: Rate_Sets Rate_Sets_V2'), r.message);
        List<String> saves = m.bodiesContaining('<updateMetadata>');
        Assert.areEqual(1, saves.size(), 'Only Rate_Sets changes; the option route is already there');
        Assert.isTrue(saves[0].contains('<decisionTableName>Prog_B_Elite_Plus</decisionTableName>'));
        Assert.isTrue(saves[0].contains('&apos;Prog B&apos;') && saves[0].contains('&apos;Elite Plus&apos;'));
        Assert.areEqual(0, ProgramSetupExpressionSetService.testUpdates.size(), 'The old version is not switched off');
        Map<String, Object> item = (Map<String, Object>) r.createdItems[0];
        Assert.areEqual('Rate_Sets_V2', item.get('oldVersion'));
        Assert.areEqual('Rate_Sets_V30', item.get('newVersion'));
    }

    @isTest
    static void stopsWhenTheProgramIsRoutedElsewhereOrHasNoMatrix() {
        Program_Setup__c ps = setup('Prog B', 'Prog_B_Elite_Plus', null);
        ProgramSetupExpressionSetService.testRouting = new Map<String, Map<String, String>>{
            'Rate_Sets' => new Map<String, String>{ 'Prog A|Elite' => 'Mx_Elite', 'Prog B|Elite Plus' => 'Other_Mx' }
        };
        ProgramSetupTestMock m = new ProgramSetupTestMock();
        Test.setMock(HttpCalloutMock.class, m);

        ProgramSetupStep.Result r = runAll(ps.Id);
        Assert.areEqual(ProgramSetupStep.FAILED, r.status);
        Assert.isTrue(r.message.contains('already routed to Other_Mx in Rate_Sets, not to Prog_B_Elite_Plus'), r.message);
        Assert.isTrue(r.message.contains('no Option Matrix on the coverage'), r.message);
        Assert.areEqual(0, m.requests.size(), 'Nothing saved');
    }

    @isTest
    static void doneWhenEverythingIsAlreadyRouted() {
        Program_Setup__c ps = setup('Prog B', 'Prog_B_Elite_Plus', 'Opt_Mx');
        ProgramSetupExpressionSetService.testRouting = new Map<String, Map<String, String>>{
            'Rate_Sets' => new Map<String, String>{ 'Prog B|Elite Plus' => 'Prog_B_Elite_Plus' },
            'Options_Sets' => new Map<String, String>{ 'Opt A|Elite Plus' => 'Opt_Mx' }
        };
        ProgramSetupStep.Result r = runAll(ps.Id);
        Assert.areEqual(ProgramSetupStep.DONE, r.status, r.message);
        Assert.isTrue(r.message.startsWith('Already routed'), r.message);
    }

    @isTest
    static void partialChangeSkipsKindsWithoutAMatrix() {
        Program_Setup__c ps = setup('Prog B', 'Prog_B_Elite_Plus', null);
        ps.Setup_Type__c = 'Partial';
        Database.update(ps, AccessLevel.SYSTEM_MODE);
        ProgramSetupExpressionSetService.testRouting = new Map<String, Map<String, String>>{
            'Rate_Sets' => new Map<String, String>{ 'Prog B|Elite Plus' => 'Prog_B_Elite_Plus' }
        };
        ProgramSetupStep.Result r = runAll(ps.Id);
        Assert.areEqual(ProgramSetupStep.DONE, r.status, r.message);
        Assert.isFalse(r.message.contains('Option'), r.message);
    }

    @isTest
    static void tagComesFromTheSetupNumber() {
        Program_Setup__c ps = setup('Prog B', null, null);
        Program_Setup__c withName = [SELECT Name FROM Program_Setup__c WHERE Id = :ps.Id WITH SYSTEM_MODE];
        Assert.areEqual(withName.Name.replace('-', '_'), ProgramSetupExpressionSetsStep.tag(withName));
        Assert.isTrue(ProgramSetupRunner.HANDLERS.containsKey('Expression_Sets'));
    }
}