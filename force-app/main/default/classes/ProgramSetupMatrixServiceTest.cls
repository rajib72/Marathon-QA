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
}