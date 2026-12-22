/**
 * MIB-179: tests for the guest-to-Retell-user hop: RetellWebhookService (/retell/function/create_claim)
 * -> RetellClaimForwarder (login as the Retell user, post to /services/apexrest/RetellClaim/).
 * The callouts are mocked; the endpoint itself is tested in RetellClaimIntakeServiceTest.
 * The client ID and secret here are dummy test values.
 */
@isTest
private class RetellClaimForwarderTest {

    private static final String KEY = 'test-webhook-key';
    private static final String URI = '/retell/function/create_claim';
    private static final String BODY = '{"name":"create_claim","call":{"call_id":"call_x"},"args":{}}';
    private static final String DUMMY_ID = 'dummy-id';
    private static final String DUMMY_SECRET = 'dummy value/with slash';

    @TestSetup
    static void setup() {
        insert new Retell_Setting__c(SetupOwnerId = UserInfo.getOrganizationId(), Webhook_Key__c = KEY,
            Client_Id__c = DUMMY_ID, Client_Secret__c = DUMMY_SECRET);
    }

    /** Stands in for this org's token endpoint and RetellClaim endpoint. */
    private class OrgMock implements HttpCalloutMock {
        Integer tokenStatus = 200;
        Integer claimStatus = 200;
        String claimBody = '{"status":"created","claim_number":"CL-2612.0000001"}';
        List<HttpRequest> requests = new List<HttpRequest>();

        public HttpResponse respond(HttpRequest req) {
            requests.add(req);
            HttpResponse res = new HttpResponse();
            if (req.getEndpoint().endsWith('/services/oauth2/token')) {
                res.setStatusCode(tokenStatus);
                res.setBody(tokenStatus == 200 ? '{"access_token":"mock-token"}' : '{"error":"invalid_client"}');
            } else {
                res.setStatusCode(claimStatus);
                res.setBody(claimBody);
            }
            return res;
        }
    }

    @isTest
    static void answerIsPassedBackUnchanged() {
        OrgMock mock = new OrgMock();
        Test.setMock(HttpCalloutMock.class, mock);
        String signature = signed(BODY);

        Test.startTest();
        Map<String, Object> result = post(URI, BODY, signature);
        Test.stopTest();

        System.assertEquals(200, result.get('httpStatus'), 'Status passed back');
        System.assertEquals('created', result.get('status'), 'Answer passed back');
        System.assertEquals('CL-2612.0000001', result.get('claim_number'), 'Claim number passed back');
        System.assertEquals(2, mock.requests.size(), 'Login, then the claim request');

        HttpRequest login = mock.requests[0];
        System.assert(login.getBody().contains('grant_type=client_credentials'), 'Client credentials');
        System.assert(login.getBody().contains('client_secret=' + EncodingUtil.urlEncode(DUMMY_SECRET, 'UTF-8')), 'Secret URL-encoded');

        HttpRequest forwarded = mock.requests[1];
        System.assert(forwarded.getEndpoint().endsWith(RetellClaimForwarder.CLAIM_PATH), 'RetellClaim endpoint');
        System.assertEquals('Bearer mock-token', forwarded.getHeader('Authorization'), 'As the Retell user');
        System.assertEquals(signature, forwarded.getHeader('X-Retell-Signature'), 'Original signature forwarded');
        System.assertEquals(BODY, forwarded.getBody(), 'Original body forwarded');
    }

    @isTest
    static void endpointRefusalIsPassedBack() {
        OrgMock mock = new OrgMock();
        mock.claimStatus = 401;
        mock.claimBody = '{"status":"invalid signature"}';
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        Map<String, Object> result = post(URI, BODY, signed(BODY));
        Test.stopTest();

        System.assertEquals(401, result.get('httpStatus'), '401 passed back');
    }

    @isTest
    static void loginProblemsAreErrors() {
        OrgMock mock = new OrgMock();
        mock.tokenStatus = 400;
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        Map<String, Object> badLogin = post(URI, BODY, signed(BODY));
        Retell_Setting__c setting = Retell_Setting__c.getOrgDefaults();
        setting.Client_Secret__c = null;
        update setting;
        Map<String, Object> noSecret = post(URI, BODY, signed(BODY));
        Test.stopTest();

        System.assertEquals(500, badLogin.get('httpStatus'), 'Login refused');
        System.assertEquals('error', badLogin.get('status'), 'Status');
        System.assertEquals(500, noSecret.get('httpStatus'), 'No secret set');
    }

    @isTest
    static void endpointFailureIsAnError() {
        OrgMock mock = new OrgMock();
        mock.claimStatus = 500;
        mock.claimBody = '[{"errorCode":"APEX_ERROR"}]';
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        Map<String, Object> result = post(URI, BODY, signed(BODY));
        Test.stopTest();

        System.assertEquals(500, result.get('httpStatus'), 'Error');
        System.assertEquals('error', result.get('status'), 'Status');
    }

    @isTest
    static void badSignatureNeverCallsOut() {
        OrgMock mock = new OrgMock();
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        Map<String, Object> result = post(URI, BODY, 'v=1,d=00');
        Test.stopTest();

        System.assertEquals(401, result.get('httpStatus'), 'Rejected by the guest-side check');
        System.assertEquals(0, mock.requests.size(), 'No login, no forward');
    }

    // ---------------------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------------------

    private static String signed(String body) {
        Long sentAt = Datetime.now().getTime();
        String digest = EncodingUtil.convertToHex(
            Crypto.generateMac('hmacSHA256', Blob.valueOf(body + String.valueOf(sentAt)), Blob.valueOf(KEY)));
        return 'v=' + sentAt + ',d=' + digest;
    }

    private static Map<String, Object> post(String uri, String body, String signature) {
        RestRequest req = new RestRequest();
        req.requestURI = uri;
        req.httpMethod = 'POST';
        req.requestBody = Blob.valueOf(body);
        if (signature != null) {
            req.addHeader('X-Retell-Signature', signature);
        }
        RestContext.request = req;
        RestContext.response = new RestResponse();
        RetellWebhookService.receive();
        Map<String, Object> result = (Map<String, Object>) JSON.deserializeUntyped(
            RestContext.response.responseBody.toString());
        result.put('httpStatus', RestContext.response.statusCode);
        return result;
    }
}