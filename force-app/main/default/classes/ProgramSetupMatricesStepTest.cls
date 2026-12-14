@isTest
private class ProgramSetupMatricesStepTest {
    private static final Id MATRIX_ID = '0lI000000000001';
    private static final Id V1_ID = '0lN000000000001';
    private static final Id V2_ID = '0lN000000000002';

    private static Id csv(String text) {
        ContentVersion cv = new ContentVersion(Title = 'rates', PathOnClient = 'rates.csv', VersionData = Blob.valueOf(text));
        Database.insert(cv, AccessLevel.SYSTEM_MODE);
        return cv.Id;
    }

    private static Program_Setup__c setup(String contractType, String rateSet) {
        Program_Setup__c ps = new Program_Setup__c(Setup_Type__c = 'New_Program', Contract_Type__c = contractType,
            Source_Product__c = 'Prod A', Rate_Set__c = rateSet, Effective_Date__c = Date.newInstance(2027, 1, 1),
            Steps_Selected__c = 'Matrices', Status__c = 'In_Progress');
        Database.insert(ps, AccessLevel.SYSTEM_MODE);
        return ps;
    }

    /** Runs the step phase by phase, saving the state as the runner does. Returns the last result. */
    private static ProgramSetupStep.Result runAll(Id setupId) {
        ProgramSetupStep.Context c = new ProgramSetupStep.Context();
        c.setup = [SELECT Id, Setup_Type__c, Contract_Type__c, Source_Product__c, Product__c, Rate_Set__c, Option_Set__c,
                          Surcharge_Set__c, Effective_Date__c FROM Program_Setup__c WHERE Id = :setupId WITH SYSTEM_MODE];
        c.coverages = ProgramSetupRunner.coverages(setupId);
        c.phase = 0;
        c.state = new Map<String, Object>();
        ProgramSetupStep.Result r;
        for (Integer i = 0; i < 15; i++) {
            r = new ProgramSetupMatricesStep().run(c);
            if (r.status != ProgramSetupStep.NEXT && r.status != ProgramSetupStep.RETRY) {
                return r;
            }
            c.phase = r.nextPhase;
            c.state = (Map<String, Object>) JSON.deserializeUntyped(JSON.serialize(r.state));
        }
        return r;
    }

    private static ProgramSetupTestMock mock(String matrix) {
        ProgramSetupTestMock m = new ProgramSetupTestMock();
        m.components.put(matrix, ProgramSetupTestMock.matrixDefinition(matrix));
        m.components.put(matrix + '_V1', ProgramSetupTestMock.matrixVersion(matrix, matrix + '_V1'));
        Test.setMock(HttpCalloutMock.class, m);
        ProgramSetupMatrixService.testTakenVersionNames = new Set<String>();
        ProgramSetupMatrixService.testUpdates = new List<CalculationMatrixVersion>();
        return m;
    }

    private static List<ProgramSetupMatrixService.DefinitionVersion> v1(String matrix) {
        return new List<ProgramSetupMatrixService.DefinitionVersion>{
            new ProgramSetupMatrixService.DefinitionVersion(matrix + '_V1', 1, 'Active')
        };
    }

    @isTest
    static void addsAVersionToAnExistingMatrixAndSwitchesItOn() {
        Program_Setup__c ps = setup('Home', null);
        Id file = csv('A,B\r\n1,2\r\n');
        Database.insert(new Program_Setup_Coverage__c(Program_Setup__c = ps.Id, New_Coverage_Level_Name__c = 'Gold',
            Rate_Matrix__c = 'Rate_Mx', Rate_File__c = file, Option_Matrix__c = 'Opt_Mx'), AccessLevel.SYSTEM_MODE);

        ProgramSetupTestMock m = mock('Rate_Mx');
        ProgramSetupMatrixService.testDefinitionVersions = new Map<String, List<ProgramSetupMatrixService.DefinitionVersion>>{
            'Rate_Mx' => v1('Rate_Mx'), 'Opt_Mx' => v1('Opt_Mx')
        };
        ProgramSetupMatrixService.testColumns = new Map<String, Set<String>>{ 'Rate_Mx' => new Set<String>{ 'A', 'B' } };
        ProgramSetupMatrixService.testCalcVersions = new Map<String, List<ProgramSetupMatrixService.MatrixVersion>>{
            'Rate_Mx' => new List<ProgramSetupMatrixService.MatrixVersion>{
                new ProgramSetupMatrixService.MatrixVersion(V1_ID, MATRIX_ID, 'Rate_Mx_V1', 3, true, 'Completed'),
                new ProgramSetupMatrixService.MatrixVersion(V2_ID, MATRIX_ID, 'Rate_Mx_V2', null, false, 'Completed')
            }
        };
        ProgramSetupMatrixService.testRowCounts = new Map<String, Integer>{ String.valueOf(V2_ID) => 12 };

        Test.startTest();
        ProgramSetupStep.Result r = runAll(ps.Id);
        Test.stopTest();

        Assert.areEqual(ProgramSetupStep.DONE, r.status, r.message);
        Assert.isTrue(r.message.contains('Rate_Mx_V2 on, rank 4'), r.message);
        Assert.isTrue(r.message.contains('Opt_Mx unchanged'), r.message);
        Assert.isFalse(r.message.contains('Surcharge'), 'Home has no surcharge matrix');
        Assert.areEqual(1, m.bodiesContaining('<fullName>Rate_Mx_V2</fullName>').size(), 'One new version');
        Assert.areEqual(2, ProgramSetupMatrixService.testUpdates.size(), 'Rank, then switched on');
        Assert.areEqual(1, r.recordUpdates.size());
        Assert.areEqual('Rate_Mx', r.recordUpdates[0].get('Rate_Matrix__c'));
        Assert.areEqual(2, r.createdItems.size());
    }

    @isTest
    static void clonesTheSourceProgramsMatrixForANewProgram() {
        Program_Setup__c ps = setup('Auto', 'Prog B');
        Coverage_Level__c elite = new Coverage_Level__c(Name = 'Elite');
        Database.insert(elite, AccessLevel.SYSTEM_MODE);
        Id file = csv('"A","B"\n1,2\n');
        Database.insert(new Program_Setup_Coverage__c(Program_Setup__c = ps.Id, Source_Coverage_Level__c = elite.Id,
            New_Coverage_Level_Name__c = 'Elite Plus', Rate_File__c = file,
            Option_Matrix__c = 'Opt_Mx', Surcharge_Matrix__c = 'Sur_Mx'), AccessLevel.SYSTEM_MODE);

        ProgramSetupTestMock m = mock('Mx_Elite');
        ProgramSetupSourceService.testRows = new List<Map<String, Object>>{
            new Map<String, Object>{ 'Product' => 'Prod A', 'CoverageLevel' => 'Elite', 'RateSet' => 'Prog A',
                'OptionSets' => 'Opt A', 'SurchargeSets' => 'Sur A' }
        };
        ProgramSetupExpressionSetService.testRouting = new Map<String, Map<String, String>>{
            'Rate_Sets' => new Map<String, String>{ 'Prog A|Elite' => 'Mx_Elite' }
        };
        ProgramSetupMatrixService.testDefinitionVersions = new Map<String, List<ProgramSetupMatrixService.DefinitionVersion>>{
            'Mx_Elite' => v1('Mx_Elite'), 'Opt_Mx' => v1('Opt_Mx'), 'Sur_Mx' => v1('Sur_Mx')
        };
        ProgramSetupMatrixService.testColumns = new Map<String, Set<String>>{ 'Mx_Elite' => new Set<String>{ 'A', 'B' } };
        ProgramSetupMatrixService.testCalcVersions = new Map<String, List<ProgramSetupMatrixService.MatrixVersion>>{
            'Prog_B_Elite_Plus' => new List<ProgramSetupMatrixService.MatrixVersion>{
                new ProgramSetupMatrixService.MatrixVersion(V2_ID, MATRIX_ID, 'Prog_B_Elite_Plus_V1', null, false, 'Completed')
            }
        };
        ProgramSetupMatrixService.testRowCounts = new Map<String, Integer>{ String.valueOf(V2_ID) => 3 };

        Test.startTest();
        ProgramSetupStep.Result r = runAll(ps.Id);
        Test.stopTest();

        Assert.areEqual(ProgramSetupStep.DONE, r.status, r.message);
        Assert.isTrue(r.message.contains('Prog_B_Elite_Plus_V1 (new matrix) on, rank 1'), r.message);
        Assert.areEqual(1, m.bodiesContaining('<fullName>Prog_B_Elite_Plus</fullName>').size(), 'Matrix cloned');
        Map<String, Object> item = (Map<String, Object>) r.createdItems[0];
        Assert.areEqual('Mx_Elite', item.get('source'));
        Assert.areEqual('Prog B', item.get('newSet'));
        Assert.areEqual('Elite Plus', item.get('newCoverage'));
    }

    @isTest
    static void checksEverythingBeforeChangingAnything() {
        Program_Setup__c ps = setup('Auto', 'Prog B');
        Coverage_Level__c elite = new Coverage_Level__c(Name = 'Elite');
        Database.insert(elite, AccessLevel.SYSTEM_MODE);
        Id badFile = csv('A,C\n1,2\n');
        Database.insert(new Program_Setup_Coverage__c(Program_Setup__c = ps.Id, Source_Coverage_Level__c = elite.Id,
            New_Coverage_Level_Name__c = 'Elite Plus', Rate_File__c = badFile), AccessLevel.SYSTEM_MODE);

        ProgramSetupTestMock m = mock('Mx_Elite');
        ProgramSetupSourceService.testRows = new List<Map<String, Object>>{
            new Map<String, Object>{ 'Product' => 'Prod A', 'CoverageLevel' => 'Elite', 'RateSet' => 'Prog A',
                'OptionSets' => 'Opt A', 'SurchargeSets' => 'Sur A' }
        };
        ProgramSetupExpressionSetService.testRouting = new Map<String, Map<String, String>>{
            'Rate_Sets' => new Map<String, String>{ 'Prog A|Elite' => 'Mx_Elite' },
            'Options_Sets' => new Map<String, String>{ 'Opt A|Elite' => 'Opt_Elite' }
        };
        ProgramSetupMatrixService.testDefinitionVersions = new Map<String, List<ProgramSetupMatrixService.DefinitionVersion>>{
            'Mx_Elite' => v1('Mx_Elite'), 'Opt_Elite' => v1('Opt_Elite')
        };
        ProgramSetupMatrixService.testColumns = new Map<String, Set<String>>{ 'Mx_Elite' => new Set<String>{ 'A', 'B' } };

        Test.startTest();
        ProgramSetupStep.Result r = runAll(ps.Id);
        Test.stopTest();

        Assert.areEqual(ProgramSetupStep.FAILED, r.status);
        Assert.isTrue(r.message.contains('columns not in Mx_Elite: C'), r.message);
        Assert.isTrue(r.message.contains('columns missing from the file: B'), r.message);
        Assert.isTrue(r.message.contains('new matrix Opt_A_Elite_Plus needs a CSV file'), r.message);
        Assert.isTrue(r.message.contains('Sur A / Elite is not routed in Surcharge_Sets'), r.message);
        Assert.areEqual(0, m.bodiesContaining('<createMetadata>').size(), 'Nothing created');
    }

    @isTest
    static void waitsForLoadsAndStopsOnLoadErrors() {
        Program_Setup__c ps = setup('Home', null);
        Id file = csv('A\n1\n');
        Database.insert(new Program_Setup_Coverage__c(Program_Setup__c = ps.Id, New_Coverage_Level_Name__c = 'Gold',
            Rate_Matrix__c = 'Rate_Mx', Rate_File__c = file, Option_Matrix__c = 'Opt_Mx'), AccessLevel.SYSTEM_MODE);
        mock('Rate_Mx');
        ProgramSetupMatrixService.testDefinitionVersions = new Map<String, List<ProgramSetupMatrixService.DefinitionVersion>>{
            'Rate_Mx' => v1('Rate_Mx'), 'Opt_Mx' => v1('Opt_Mx')
        };
        ProgramSetupMatrixService.testColumns = new Map<String, Set<String>>{ 'Rate_Mx' => new Set<String>{ 'A' } };
        ProgramSetupMatrixService.MatrixVersion v2 =
            new ProgramSetupMatrixService.MatrixVersion(V2_ID, MATRIX_ID, 'Rate_Mx_V2', null, false, null);
        ProgramSetupMatrixService.testCalcVersions = new Map<String, List<ProgramSetupMatrixService.MatrixVersion>>{
            'Rate_Mx' => new List<ProgramSetupMatrixService.MatrixVersion>{ v2 }
        };

        Test.startTest();
        ProgramSetupStep.Context c = new ProgramSetupStep.Context();
        c.setup = [SELECT Id, Setup_Type__c, Contract_Type__c, Source_Product__c, Product__c, Rate_Set__c, Option_Set__c,
                          Surcharge_Set__c, Effective_Date__c FROM Program_Setup__c WHERE Id = :ps.Id WITH SYSTEM_MODE];
        c.coverages = ProgramSetupRunner.coverages(ps.Id);
        c.phase = 0;
        c.state = new Map<String, Object>();
        ProgramSetupStep.Result r;
        for (Integer i = 0; i < 4; i++) {
            r = new ProgramSetupMatricesStep().run(c);
            c.phase = r.nextPhase;
            c.state = (Map<String, Object>) JSON.deserializeUntyped(JSON.serialize(r.state));
        }
        Assert.areEqual(ProgramSetupStep.RETRY, r.status, 'Load still running: check again later');

        v2.loadStatus = 'CompletedWithErrors';
        r = new ProgramSetupMatricesStep().run(c);
        Test.stopTest();
        Assert.areEqual(ProgramSetupStep.FAILED, r.status);
        Assert.isTrue(r.message.contains('Nothing was switched on'), r.message);
        Assert.areEqual(0, ProgramSetupMatrixService.testUpdates.size());
    }

    @isTest
    static void apiNamesAndCoverageNames() {
        Assert.areEqual('Prog_B_Elite_Plus', ProgramSetupStep.apiName('Prog B - Elite Plus!', 70));
        Assert.areEqual('M_2027_Rates', ProgramSetupStep.apiName('2027 Rates', 70));
        Assert.areEqual('Abc', ProgramSetupStep.apiName('Abc_def', 4));
        Assert.areEqual('Gold', ProgramSetupMatricesStep.coverageName(new Program_Setup_Coverage__c(New_Coverage_Level_Name__c = 'Gold')));
    }

    @isTest
    static void readsRoutingFromTheCurrentExpressionSetVersion() {
        ProgramSetupTestMock m = new ProgramSetupTestMock();
        m.components.put('Rate_Sets', ProgramSetupTestMock.expressionSet('Rate_Sets', 'Rate_Sets_V2'));
        Test.setMock(HttpCalloutMock.class, m);
        ProgramSetupExpressionSetService.testVersions = new List<ProgramSetupExpressionSetService.SetVersion>{
            new ProgramSetupExpressionSetService.SetVersion(null, 'Rate_Sets_V2', 2, true,
                Datetime.newInstanceGmt(2024, 12, 4), null)
        };
        Test.startTest();
        Assert.areEqual('Mx_Elite', ProgramSetupExpressionSetService.matrixFor('Rate_Sets', 'Prog A', 'Elite'));
        Assert.isNull(ProgramSetupExpressionSetService.matrixFor('Rate_Sets', 'Prog Z', 'Elite'));
        Test.stopTest();
        Assert.areEqual(1, m.bodiesContaining('<fullNames>Rate_Sets</fullNames>').size(), 'Read once per transaction');
    }

    @isTest
    static void sourceProgramMustBeFoundAndUnambiguous() {
        try {
            ProgramSetupSourceService.sourceFor('Prod A', 'Elite');
            Assert.fail('No lookup version in a test org');
        } catch (ProgramSetupSourceService.SourceException e) {
            Assert.isTrue(e.getMessage().contains('Dealer_Code_Lookup'), e.getMessage());
        }
        ProgramSetupSourceService.testRows = new List<Map<String, Object>>{
            new Map<String, Object>{ 'Product' => 'Prod A', 'CoverageLevel' => 'Elite', 'RateSet' => 'R1' },
            new Map<String, Object>{ 'Product' => 'Prod A', 'CoverageLevel' => 'Elite', 'RateSet' => 'R2' }
        };
        try {
            ProgramSetupSourceService.sourceFor('Prod A', 'Elite');
            Assert.fail('Two rate sets');
        } catch (ProgramSetupSourceService.SourceException e) {
            Assert.isTrue(e.getMessage().contains('more than one'), e.getMessage());
        }
        try {
            ProgramSetupSourceService.sourceFor('Prod B', 'Elite');
            Assert.fail('Unknown product');
        } catch (ProgramSetupSourceService.SourceException e) {
            Assert.isTrue(e.getMessage().contains('No dealer program'), e.getMessage());
        }
    }

    @isTest
    static void partialChangeLeavesEmptyKindsAlone() {
        Program_Setup__c ps = setup('Auto', null);
        ps.Setup_Type__c = 'Partial';
        Database.update(ps, AccessLevel.SYSTEM_MODE);
        Id file = csv('A,B\n1,2\n');
        Database.insert(new Program_Setup_Coverage__c(Program_Setup__c = ps.Id, New_Coverage_Level_Name__c = 'Gold',
            Rate_Matrix__c = 'Rate_Mx', Rate_File__c = file), AccessLevel.SYSTEM_MODE);
        ProgramSetupTestMock m = mock('Rate_Mx');
        ProgramSetupMatrixService.testDefinitionVersions = new Map<String, List<ProgramSetupMatrixService.DefinitionVersion>>{
            'Rate_Mx' => v1('Rate_Mx')
        };
        ProgramSetupMatrixService.testColumns = new Map<String, Set<String>>{ 'Rate_Mx' => new Set<String>{ 'A', 'B' } };
        ProgramSetupMatrixService.testCalcVersions = new Map<String, List<ProgramSetupMatrixService.MatrixVersion>>{
            'Rate_Mx' => new List<ProgramSetupMatrixService.MatrixVersion>{
                new ProgramSetupMatrixService.MatrixVersion(V2_ID, MATRIX_ID, 'Rate_Mx_V2', null, false, 'Completed')
            }
        };
        ProgramSetupMatrixService.testRowCounts = new Map<String, Integer>{ String.valueOf(V2_ID) => 2 };

        Test.startTest();
        ProgramSetupStep.Result r = runAll(ps.Id);
        Test.stopTest();

        Assert.areEqual(ProgramSetupStep.DONE, r.status, r.message);
        Assert.areEqual(1, r.createdItems.size(), 'Only the rate matrix; option and surcharge left alone');
        Assert.isTrue(r.message.contains('Rate_Mx_V2 on, rank 1'), r.message);
    }
}