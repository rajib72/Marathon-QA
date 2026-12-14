@isTest
private class ProgramSetupMatrixServiceTest {
    private static final Id MATRIX_ID = '0lI000000000001';
    private static final Id V1_ID = '0lN000000000001';
    private static final Id V2_ID = '0lN000000000002';
    private static final Id V3_ID = '0lN000000000003';

    private static ProgramSetupTestMock setUp() {
        ProgramSetupTestMock mock = new ProgramSetupTestMock();
        mock.components.put('Src', ProgramSetupTestMock.matrixDefinition('Src'));
        mock.components.put('Src_V1', ProgramSetupTestMock.matrixVersion('Src', 'Src_V1'));
        Test.setMock(HttpCalloutMock.class, mock);
        ProgramSetupMatrixService.testTakenVersionNames = new Set<String>();
        ProgramSetupMatrixService.testDefinitionVersions = new Map<String, List<ProgramSetupMatrixService.DefinitionVersion>>{
            'Src' => new List<ProgramSetupMatrixService.DefinitionVersion>{
                new ProgramSetupMatrixService.DefinitionVersion('Src_V1', 1, 'Active')
            }
        };
        return mock;
    }

    @isTest
    static void clonesStructureAndCreatesADraftVersionAtTheEffectiveDate() {
        ProgramSetupTestMock mock = setUp();
        Datetime start = ProgramSetupApi.startOfDay(Date.newInstance(2027, 1, 1));
        Test.startTest();
        String v = ProgramSetupMatrixService.cloneMatrix('Src', 'New_Mx', start);
        Test.stopTest();

        Assert.areEqual('New_Mx_V1', v);
        String defCreate = mock.bodiesContaining('<createMetadata><metadata xsi:type="DecisionMatrixDefinition">')[0];
        Assert.isTrue(defCreate.contains('<fullName>New_Mx</fullName>'));
        Assert.isTrue(defCreate.contains('<label>New_Mx</label>'));
        Assert.isTrue(defCreate.contains('<columnName>DealerProgramId</columnName>'), 'Columns are copied');
        Assert.isFalse(defCreate.contains('<versions>'), 'Source versions are not copied with the definition');

        String verCreate = mock.bodiesContaining('<createMetadata><metadata xsi:type="DecisionMatrixDefinitionVersion">')[0];
        Assert.isTrue(verCreate.contains('<fullName>New_Mx_V1</fullName>'));
        Assert.isTrue(verCreate.contains('<decisionMatrixDefinition>New_Mx</decisionMatrixDefinition>'));
        Assert.isTrue(verCreate.contains('<status>Draft</status>'));
        Assert.isTrue(verCreate.contains('<startDate>2027-01-01T06:00:00.000Z</startDate>'));
        Assert.isFalse(verCreate.contains('<endDate>'), 'No end date on the new version');
        Assert.isFalse(verCreate.contains('<rank>'), 'Rank is set when the version is switched on');
    }

    @isTest
    static void doesNotRecreateAMatrixThatExists() {
        ProgramSetupTestMock mock = setUp();
        mock.components.put('New_Mx', ProgramSetupTestMock.matrixDefinition('New_Mx'));
        Test.startTest();
        ProgramSetupMatrixService.cloneMatrix('Src', 'New_Mx', System.now());
        Test.stopTest();
        Assert.areEqual(0, mock.bodiesContaining('xsi:type="DecisionMatrixDefinition">').size());
        Assert.areEqual(1, mock.bodiesContaining('xsi:type="DecisionMatrixDefinitionVersion">').size());
    }

    @isTest
    static void missingSourceIsReported() {
        setUp();
        try {
            ProgramSetupMatrixService.cloneMatrix('Nope', 'New_Mx', System.now());
            Assert.fail('Expected an exception');
        } catch (ProgramSetupMatrixService.MatrixException e) {
            Assert.isTrue(e.getMessage().contains('Nope'));
        }
    }

    @isTest
    static void addVersionUsesTheNextNumberAndAFreeName() {
        ProgramSetupTestMock mock = setUp();
        ProgramSetupMatrixService.testDefinitionVersions.get('Src').add(
            new ProgramSetupMatrixService.DefinitionVersion('Src_V2', 2, 'Inactive'));
        ProgramSetupMatrixService.testTakenVersionNames = new Set<String>{ 'Src_V3' };
        Test.startTest();
        String v = ProgramSetupMatrixService.addVersion('Src', System.now());
        Test.stopTest();
        Assert.areEqual('Src_V3_2', v, 'Version names are unique across the org');
        Assert.isTrue(mock.bodiesContaining('<versionNumber>3</versionNumber>').size() == 1);
    }

    @isTest
    static void loadsRowsInChunksAndFromAFile() {
        ProgramSetupTestMock mock = setUp();
        ProgramSetupMatrixService.testCalcVersions = new Map<String, List<ProgramSetupMatrixService.MatrixVersion>>{
            'New_Mx' => new List<ProgramSetupMatrixService.MatrixVersion>{
                new ProgramSetupMatrixService.MatrixVersion(V1_ID, MATRIX_ID, 'New_Mx_V1', null, false, null)
            }
        };
        List<Map<String, Object>> rows = new List<Map<String, Object>>();
        for (Integer i = 0; i < ProgramSetupMatrixService.ROWS_PER_CALL + 5; i++) {
            rows.add(new Map<String, Object>{ 'DealerProgramId' => String.valueOf(i) });
        }
        Test.startTest();
        ProgramSetupMatrixService.loadRows('New_Mx', 'New_Mx_V1', rows);
        ProgramSetupMatrixService.loadRowsFromFile('New_Mx', 'New_Mx_V1', '068000000000001');
        Test.stopTest();
        Integer rowCalls = 0;
        for (HttpRequest r : mock.requests) {
            if (r.getEndpoint().endsWith('/decision-matrices/' + MATRIX_ID + '/versions/' + V1_ID + '/rows')) {
                rowCalls++;
            }
        }
        Assert.areEqual(3, rowCalls, 'Two chunks of rows and one file');
        Assert.areEqual(1, mock.bodiesContaining('"fileId":"068000000000001').size());
    }

    @isTest
    static void rowsAreNotLoadedIntoAnActiveVersion() {
        setUp();
        ProgramSetupMatrixService.testCalcVersions = new Map<String, List<ProgramSetupMatrixService.MatrixVersion>>{
            'New_Mx' => new List<ProgramSetupMatrixService.MatrixVersion>{
                new ProgramSetupMatrixService.MatrixVersion(V1_ID, MATRIX_ID, 'New_Mx_V1', 1, true, 'Completed')
            }
        };
        try {
            ProgramSetupMatrixService.loadRows('New_Mx', 'New_Mx_V1', new List<Map<String, Object>>());
            Assert.fail('Expected an exception');
        } catch (ProgramSetupMatrixService.MatrixException e) {
            Assert.isTrue(e.getMessage().contains('inactive'));
        }
    }

    @isTest
    static void activationTakesTheHighestActiveRankPlusOne() {
        ProgramSetupMatrixService.testCalcVersions = new Map<String, List<ProgramSetupMatrixService.MatrixVersion>>{
            'Mx' => new List<ProgramSetupMatrixService.MatrixVersion>{
                new ProgramSetupMatrixService.MatrixVersion(V1_ID, MATRIX_ID, 'Mx_V1', 3, true, 'Completed'),
                new ProgramSetupMatrixService.MatrixVersion(V2_ID, MATRIX_ID, 'Mx_V2', 9, false, 'Completed'),
                new ProgramSetupMatrixService.MatrixVersion(V3_ID, MATRIX_ID, 'Mx_V3', null, false, 'Completed')
            }
        };
        ProgramSetupMatrixService.testUpdates = new List<CalculationMatrixVersion>();
        Integer rank = ProgramSetupMatrixService.activate('Mx', 'Mx_V3');
        Assert.areEqual(4, rank, 'Inactive versions do not count');
        Assert.areEqual(2, ProgramSetupMatrixService.testUpdates.size());
        Assert.areEqual(4, ProgramSetupMatrixService.testUpdates[0].Rank, 'Rank is set first');
        Assert.areEqual(true, ProgramSetupMatrixService.testUpdates[1].IsEnabled);

        // Already active: nothing changes
        ProgramSetupMatrixService.testUpdates.clear();
        Assert.areEqual(3, ProgramSetupMatrixService.activate('Mx', 'Mx_V1'));
        Assert.areEqual(0, ProgramSetupMatrixService.testUpdates.size());
    }

    @isTest
    static void unrankedActiveVersionsGetARankBelowTheRest() {
        // V1 has no rank (as every version made before the wizard), V2 has rank 2: V1 gets 1, the new V3 gets 3.
        ProgramSetupMatrixService.testCalcVersions = new Map<String, List<ProgramSetupMatrixService.MatrixVersion>>{
            'Mx' => new List<ProgramSetupMatrixService.MatrixVersion>{
                new ProgramSetupMatrixService.MatrixVersion(V1_ID, MATRIX_ID, 'Mx_V1', null, true, 'Completed'),
                new ProgramSetupMatrixService.MatrixVersion(V2_ID, MATRIX_ID, 'Mx_V2', 2, true, 'Completed'),
                new ProgramSetupMatrixService.MatrixVersion(V3_ID, MATRIX_ID, 'Mx_V3', null, false, 'Completed')
            }
        };
        ProgramSetupMatrixService.testUpdates = new List<CalculationMatrixVersion>();
        Assert.areEqual(3, ProgramSetupMatrixService.activate('Mx', 'Mx_V3'));
        List<CalculationMatrixVersion> u = ProgramSetupMatrixService.testUpdates;
        Assert.areEqual(5, u.size());
        // The new version first: rank, on
        Assert.areEqual(V3_ID, u[0].Id);
        Assert.areEqual(3, u[0].Rank);
        Assert.areEqual(true, u[1].IsEnabled);
        // Then the old one: off, rank 1, on (an enabled version can't be updated)
        Assert.areEqual(V1_ID, u[2].Id);
        Assert.areEqual(false, u[2].IsEnabled);
        Assert.areEqual(1, u[3].Rank);
        Assert.areEqual(true, u[4].IsEnabled);
    }

    @isTest
    static void onlyUnrankedVersionsGetOneAndTheNewOneTwo() {
        ProgramSetupMatrixService.testCalcVersions = new Map<String, List<ProgramSetupMatrixService.MatrixVersion>>{
            'Mx' => new List<ProgramSetupMatrixService.MatrixVersion>{
                new ProgramSetupMatrixService.MatrixVersion(V1_ID, MATRIX_ID, 'Mx_V1', null, true, 'Completed'),
                new ProgramSetupMatrixService.MatrixVersion(V2_ID, MATRIX_ID, 'Mx_V2', null, false, 'Completed')
            }
        };
        ProgramSetupMatrixService.testUpdates = new List<CalculationMatrixVersion>();
        Assert.areEqual(2, ProgramSetupMatrixService.activate('Mx', 'Mx_V2'));
        Assert.areEqual(2, ProgramSetupMatrixService.testUpdates[0].Rank);
        Assert.areEqual(V1_ID, ProgramSetupMatrixService.testUpdates[3].Id);
        Assert.areEqual(1, ProgramSetupMatrixService.testUpdates[3].Rank);
    }

    @isTest
    static void noRoomBelowTheRankedVersionsStopsTheStep() {
        ProgramSetupMatrixService.testCalcVersions = new Map<String, List<ProgramSetupMatrixService.MatrixVersion>>{
            'Mx' => new List<ProgramSetupMatrixService.MatrixVersion>{
                new ProgramSetupMatrixService.MatrixVersion(V1_ID, MATRIX_ID, 'Mx_V1', null, true, 'Completed'),
                new ProgramSetupMatrixService.MatrixVersion(V2_ID, MATRIX_ID, 'Mx_V2', 0, true, 'Completed'),
                new ProgramSetupMatrixService.MatrixVersion(V3_ID, MATRIX_ID, 'Mx_V3', null, false, 'Completed')
            }
        };
        ProgramSetupMatrixService.testUpdates = new List<CalculationMatrixVersion>();
        try {
            ProgramSetupMatrixService.activate('Mx', 'Mx_V3');
            Assert.fail('Expected an error');
        } catch (ProgramSetupMatrixService.MatrixException e) {
            Assert.isTrue(e.getMessage().contains('Mx_V1'), e.getMessage());
        }
        Assert.areEqual(0, ProgramSetupMatrixService.testUpdates.size(), 'Nothing changes');
    }

    @isTest
    static void comparesCsvHeaderWithColumns() {
        Map<String, Set<String>> diff = ProgramSetupMatrixService.compareHeader(
            new Set<String>{ 'CoverageName', 'TermMonths', 'BaseReserve' }, '"CoverageName", TermMonths,Extra');
        Assert.areEqual(new Set<String>{ 'Extra' }, diff.get('unknown'));
        Assert.areEqual(new Set<String>{ 'BaseReserve' }, diff.get('missing'));
    }

    @isTest
    static void versionWithoutStartDateIsRefused() {
        try {
            ProgramSetupMatrixService.versionXml('<fullName>A</fullName>', 'B', 'M', System.now(), 1);
            Assert.fail('Expected an exception');
        } catch (ProgramSetupMatrixService.MatrixException e) {
            Assert.isTrue(e.getMessage().contains('start date'));
        }
    }

    @isTest
    static void partialSkipsKindsNotChosen() {
        Program_Setup__c ps = new Program_Setup__c(Setup_Type__c = 'Partial', Matrix_Types__c = 'Rate;Surcharge');
        Assert.isFalse(ProgramSetupMatricesStep.kindNotChosen(ps, 'Rate'));
        Assert.isTrue(ProgramSetupMatricesStep.kindNotChosen(ps, 'Option'));
        Assert.isFalse(ProgramSetupMatricesStep.kindNotChosen(ps, 'Surcharge'));
        Assert.isFalse(ProgramSetupMatricesStep.kindNotChosen(new Program_Setup__c(Setup_Type__c = 'Partial'), 'Option'),
            'No Matrix Types (older setups): nothing skipped here');
        Assert.isFalse(ProgramSetupMatricesStep.kindNotChosen(
            new Program_Setup__c(Setup_Type__c = 'New_Program', Matrix_Types__c = 'Rate'), 'Option'),
            'Only New Matrix Versions setups use Matrix Types');
    }
}