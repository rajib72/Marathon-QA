@isTest
private class ProgramSetupApiTest {
    @isTest
    static void logsInOnceAndCachesTheToken() {
        ProgramSetupTestMock mock = new ProgramSetupTestMock();
        Test.setMock(HttpCalloutMock.class, mock);
        Test.startTest();
        String t1 = ProgramSetupApi.accessToken();
        String t2 = ProgramSetupApi.accessToken();
        Test.stopTest();
        Assert.areEqual('TEST_TOKEN', t1);
        Assert.areEqual(t1, t2);
        Assert.areEqual(1, mock.requests.size(), 'The token is fetched once per transaction');
        Assert.isTrue(mock.requests[0].getBody().contains('grant_type=client_credentials'));
    }

    @isTest
    static void failedLoginSaysSo() {
        ProgramSetupTestMock mock = new ProgramSetupTestMock();
        mock.loginStatus = 400;
        Test.setMock(HttpCalloutMock.class, mock);
        try {
            ProgramSetupApi.accessToken();
            Assert.fail('Expected an exception');
        } catch (ProgramSetupApi.ApiException e) {
            Assert.isTrue(e.getMessage().contains('login failed'), e.getMessage());
        }
    }

    @isTest
    static void readsExistingAndMissingComponents() {
        ProgramSetupTestMock mock = new ProgramSetupTestMock();
        mock.components.put('M1', ProgramSetupTestMock.matrixDefinition('M1'));
        Test.setMock(HttpCalloutMock.class, mock);
        Test.startTest();
        String found = ProgramSetupApi.readMetadata('DecisionMatrixDefinition', 'M1');
        String missing = ProgramSetupApi.readMetadata('DecisionMatrixDefinition', 'Nope');
        Test.stopTest();
        Assert.isTrue(found.contains('<fullName>M1</fullName>'));
        Assert.isNull(missing);
        Assert.isTrue(mock.requests[1].getBody().contains('<sessionId>TEST_TOKEN</sessionId>'), 'SOAP calls carry the token');
    }

    @isTest
    static void saveFailureRaisesTheSalesforceMessage() {
        ProgramSetupTestMock mock = new ProgramSetupTestMock();
        mock.saveError = 'duplicate value found';
        Test.setMock(HttpCalloutMock.class, mock);
        try {
            ProgramSetupApi.createMetadata('DecisionMatrixDefinition', '<fullName>M1</fullName>');
            Assert.fail('Expected an exception');
        } catch (ProgramSetupApi.ApiException e) {
            Assert.isTrue(e.getMessage().contains('duplicate value found'), e.getMessage());
        }
        Assert.isTrue(ProgramSetupApi.deleteMetadata('DecisionMatrixDefinition', 'M1'));
    }

    @isTest
    static void postsJsonWithBearerToken() {
        ProgramSetupTestMock mock = new ProgramSetupTestMock();
        mock.restAnswers.put('/thing', '{"ok":true}');
        Test.setMock(HttpCalloutMock.class, mock);
        Test.startTest();
        Map<String, Object> res = (Map<String, Object>) ProgramSetupApi.postJson('/thing', new Map<String, Object>{ 'a' => 1 });
        Test.stopTest();
        Assert.areEqual(true, res.get('ok'));
        Assert.areEqual('Bearer TEST_TOKEN', mock.requests[1].getHeader('Authorization'));
    }

    @isTest
    static void xmlHelpers() {
        String xml = '<a>1</a><b>x</b><a>2</a><c><d>q</d></c>';
        Assert.areEqual('1', ProgramSetupApi.firstValue(xml, 'a', null));
        Assert.areEqual('fb', ProgramSetupApi.firstValue(xml, 'z', 'fb'));
        Assert.areEqual('<a>9</a><b>x</b><a>2</a><c><d>q</d></c>', ProgramSetupApi.setFirst(xml, 'a', '9'));
        Assert.areEqual(xml, ProgramSetupApi.setFirst(xml, 'z', '9'));
        Assert.areEqual('<a>$5</a><b>x</b><a>$5</a><c><d>q</d></c>', ProgramSetupApi.setAll(xml, 'a', '$5'));
        Assert.areEqual('<b>x</b><c><d>q</d></c>', ProgramSetupApi.removeAll(xml, 'a'));
        Assert.areEqual(2, ProgramSetupApi.blocks(xml, 'a').size());
        Assert.areEqual('<a>2</a>', ProgramSetupApi.findBlock(xml, 'a', '2'));
        Assert.isNull(ProgramSetupApi.findBlock(xml, 'a', '7'));
    }

    @isTest
    static void startOfDayIsCentralMidnight() {
        // Winter (CST, UTC-6) and summer (CDT, UTC-5)
        Assert.areEqual('2027-01-01T06:00:00.000Z', ProgramSetupApi.isoGmt(ProgramSetupApi.startOfDay(Date.newInstance(2027, 1, 1))));
        Assert.areEqual('2027-07-01T05:00:00.000Z', ProgramSetupApi.isoGmt(ProgramSetupApi.startOfDay(Date.newInstance(2027, 7, 1))));
    }
}