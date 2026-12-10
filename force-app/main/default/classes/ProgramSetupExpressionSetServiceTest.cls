@isTest
private class ProgramSetupExpressionSetServiceTest {
    private static final Id ES_V2 = '9QM000000000002';
    private static final Id ES_V1 = '9QM000000000001';

    private static ProgramSetupTestMock setUp() {
        ProgramSetupTestMock mock = new ProgramSetupTestMock();
        mock.components.put('Set_A', ProgramSetupTestMock.expressionSet('Set_A', 'Set_A_V20'));
        Test.setMock(HttpCalloutMock.class, mock);
        ProgramSetupExpressionSetService.testVersions = new List<ProgramSetupExpressionSetService.SetVersion>{
            new ProgramSetupExpressionSetService.SetVersion(ES_V1, 'Set_A_V1', 1, false, Datetime.newInstanceGmt(2024, 1, 1), null),
            new ProgramSetupExpressionSetService.SetVersion(ES_V2, 'Set_A_V20', 2, true, Datetime.newInstanceGmt(2024, 12, 4), null)
        };
        return mock;
    }

    @isTest
    static void addsTheProgramAsANewActiveVersion() {
        ProgramSetupTestMock mock = setUp();
        Test.startTest();
        ProgramSetupExpressionSetService.Result r = ProgramSetupExpressionSetService.addProgram('Set_A',
            new List<ProgramSetupExpressionSetService.StepCopy>{
                new ProgramSetupExpressionSetService.StepCopy('Prog A', 'Elite', 'Prog B', 'Elite New', 'Mx_Elite_New')
            }, 'PS0001');
        Test.stopTest();

        Assert.areEqual('Set_A_V20', r.oldVersion);
        Assert.areEqual('Set_A_V30', r.newVersion);
        Assert.areEqual(1, r.added);
        String saved = mock.bodiesContaining('<updateMetadata>')[0];
        String newVersion = saved.substring(saved.indexOf('<fullName>Set_A_V30</fullName>'));
        newVersion = newVersion.substring(0, newVersion.indexOf('</versions>'));

        Assert.isTrue(saved.contains('<fullName>Set_A_V20</fullName>'), 'The old version is kept in the update');
        Assert.isTrue(newVersion.contains('<versionNumber>3</versionNumber>'));
        Assert.isTrue(newVersion.contains('<status>Active</status>'));
        Assert.isTrue(newVersion.contains('<startDate>2024-12-04T08:11:16.000Z</startDate>'), 'Same start as the version it replaces');
        Assert.isTrue(newVersion.contains('<name>Branch_PS0001</name>'));
        Assert.isTrue(newVersion.contains('<sequenceNumber>2</sequenceNumber>'), 'New branch after the existing ones');
        Assert.isTrue(newVersion.contains('<name>Condition_PS0001_1</name>'));
        Assert.isTrue(newVersion.contains('<parentStep>Branch_PS0001</parentStep>'));
        Assert.isTrue(newVersion.contains('&apos;Prog B&apos;'));
        Assert.isTrue(newVersion.contains('&apos;Elite New&apos;'));
        Assert.isTrue(newVersion.contains('<resultParameter>condition_output__2</resultParameter>'));
        Assert.isTrue(newVersion.contains('<name>condition_output__2</name>'), 'Condition variable added');
        Assert.isTrue(newVersion.contains('<resultStep>Condition_PS0001_1</resultStep>'));
        Assert.isTrue(newVersion.contains('<decisionTableName>Mx_Elite_New</decisionTableName>'));
        Assert.isTrue(newVersion.contains('<name>Mx_Elite_New</name><parentStep>Condition_PS0001_1</parentStep>'));
        Assert.isTrue(newVersion.contains('<name>CoverageName</name>'), 'Matrix mappings copied');
        Assert.isTrue(newVersion.contains('&apos;Prog A&apos;'), 'Existing routing kept');
    }

    @isTest
    static void reRunAddsNothingTwice() {
        ProgramSetupTestMock mock = setUp();
        Test.startTest();
        ProgramSetupExpressionSetService.Result r = ProgramSetupExpressionSetService.addProgram('Set_A',
            new List<ProgramSetupExpressionSetService.StepCopy>{
                new ProgramSetupExpressionSetService.StepCopy('Prog A', 'Elite', 'Prog B', 'Elite', 'Mx_Elite')
            }, 'PS0001');
        Test.stopTest();
        Assert.isNull(r, 'The matrix step already exists, so no new version');
        Assert.areEqual(0, mock.bodiesContaining('<updateMetadata>').size());
    }

    @isTest
    static void unknownSourceRoutingIsReported() {
        setUp();
        try {
            ProgramSetupExpressionSetService.addProgram('Set_A',
                new List<ProgramSetupExpressionSetService.StepCopy>{
                    new ProgramSetupExpressionSetService.StepCopy('Prog Z', 'Elite', 'Prog B', 'Elite', 'Mx_New')
                }, 'PS0001');
            Assert.fail('Expected an exception');
        } catch (ProgramSetupExpressionSetService.ExpressionSetException e) {
            Assert.isTrue(e.getMessage().contains('Prog Z'));
        }
    }

    @isTest
    static void needsAnOpenEndedActiveVersion() {
        setUp();
        ProgramSetupExpressionSetService.testVersions[1].endAt = Datetime.newInstanceGmt(2025, 1, 1);
        try {
            ProgramSetupExpressionSetService.addProgram('Set_A', new List<ProgramSetupExpressionSetService.StepCopy>(), 'X');
            Assert.fail('Expected an exception');
        } catch (ProgramSetupExpressionSetService.ExpressionSetException e) {
            Assert.isTrue(e.getMessage().contains('open-ended'));
        }
    }

    @isTest
    static void switchesVersionsOffAndOn() {
        setUp();
        ProgramSetupExpressionSetService.testUpdates = new List<ExpressionSetVersion>();
        ProgramSetupExpressionSetService.switchOff('Set_A', 'Set_A_V20');
        ProgramSetupExpressionSetService.switchOn('Set_A', 'Set_A_V1');
        Assert.areEqual(ES_V2, ProgramSetupExpressionSetService.testUpdates[0].Id);
        Assert.areEqual(false, ProgramSetupExpressionSetService.testUpdates[0].IsActive);
        Assert.areEqual(true, ProgramSetupExpressionSetService.testUpdates[1].IsActive);
        try {
            ProgramSetupExpressionSetService.switchOff('Set_A', 'Nope');
            Assert.fail('Expected an exception');
        } catch (ProgramSetupExpressionSetService.ExpressionSetException e) {
            Assert.isTrue(e.getMessage().contains('Nope'));
        }
    }

    @isTest
    static void runsTheSetLikeAQuote() {
        ProgramSetupTestMock mock = setUp();
        mock.restAnswers.put('/expressionSet/Set_A',
            '{"outputs":[{"results":{"SurchargeCostOutput":150.0}}]}');
        Test.startTest();
        Map<String, Object> results = ProgramSetupExpressionSetService.run('Set_A',
            new Map<String, Object>{ 'SetInput' => 'Prog A' }, Date.newInstance(2026, 12, 8));
        Test.stopTest();
        Assert.areEqual(150.0, results.get('SurchargeCostOutput'));
        Assert.areEqual(1, mock.bodiesContaining('"effectiveDate":"2026-12-08T18:00:00.000Z"').size());
    }

    @isTest
    static void helpers() {
        Assert.areEqual('&apos;A &amp; B&apos;', ProgramSetupExpressionSetService.literal('A & B'));
        String bkm = '<steps><decisionTable><mappings><name>Col</name></mappings></decisionTable><label>M</label><name>M</name></steps>';
        Assert.areEqual('M', ProgramSetupExpressionSetService.stepName(bkm), 'Step name, not the mapping name');
    }
}