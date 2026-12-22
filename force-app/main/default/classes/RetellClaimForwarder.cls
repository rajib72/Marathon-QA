/**
 * MIB-179: hands a signed create_claim request from the Retell Site's guest user to
 * RetellClaimIntakeService, logged in as the Retell integration user.
 *
 * The guest user can't read Policy Contracts or Claims (FSC insurance objects need the FSC
 * Insurance licence). So, after RetellWebhookService has checked the signature, this class gets
 * a token for the Retell user (OAuth client credentials of the External Client App
 * "API Client - Retell", run as the Retell user) and posts the unchanged body and
 * X-Retell-Signature to <this org>/services/apexrest/RetellClaim/. That endpoint checks the
 * signature again and does the work; its answer is passed back to Retell as is.
 *
 * The app's client ID and secret are in the protected custom setting Retell_Setting__c
 * (Client_Id__c, Client_Secret__c), entered by hand per org, never in Git, tracked in
 * admin/token-rotation.md. Callouts go to this org's My Domain (Remote Site Setting Retell_Self).
 */
public without sharing class RetellClaimForwarder {

    @TestVisible
    private static final String CLAIM_PATH = '/services/apexrest/RetellClaim/';
    private static final Integer TIMEOUT_MS = 20000;

    public class Result {
        public Integer statusCode;
        public String body;
    }

    public static Result forward(String body, String signature) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint(baseUrl() + CLAIM_PATH);
        req.setMethod('POST');
        req.setTimeout(TIMEOUT_MS);
        req.setHeader('Authorization', 'Bearer ' + accessToken());
        req.setHeader('Content-Type', 'application/json');
        req.setHeader('X-Retell-Signature', signature);
        req.setBody(body);
        HttpResponse res = new Http().send(req);

        Result result = new Result();
        result.statusCode = res.getStatusCode();
        result.body = res.getBody();
        if (result.statusCode != 200 && result.statusCode != 401) {
            throw new ForwardException('RetellClaim endpoint answered HTTP ' + result.statusCode + ': '
                + String.valueOf(result.body).left(500));
        }
        return result;
    }

    /** Token for the Retell user (client credentials). */
    @TestVisible
    private static String accessToken() {
        Retell_Setting__c setting = Retell_Setting__c.getOrgDefaults();
        if (setting == null || String.isBlank(setting.Client_Id__c) || String.isBlank(setting.Client_Secret__c)) {
            throw new ForwardException('Retell Setting has no Client Id / Client Secret');
        }
        HttpRequest req = new HttpRequest();
        req.setEndpoint(baseUrl() + '/services/oauth2/token');
        req.setMethod('POST');
        req.setTimeout(TIMEOUT_MS);
        req.setHeader('Content-Type', 'application/x-www-form-urlencoded');
        req.setBody('grant_type=client_credentials'
            + '&client_id=' + EncodingUtil.urlEncode(setting.Client_Id__c, 'UTF-8')
            + '&client_secret=' + EncodingUtil.urlEncode(setting.Client_Secret__c, 'UTF-8'));
        HttpResponse res = new Http().send(req);
        if (res.getStatusCode() != 200) {
            throw new ForwardException('Retell user login failed (HTTP ' + res.getStatusCode() + '): '
                + String.valueOf(res.getBody()).left(300));
        }
        Object token = ((Map<String, Object>) JSON.deserializeUntyped(res.getBody())).get('access_token');
        if (token == null) {
            throw new ForwardException('Retell user login returned no access token');
        }
        return String.valueOf(token);
    }

    @TestVisible
    private static String baseUrl() {
        return URL.getOrgDomainUrl().toExternalForm();
    }

    public class ForwardException extends Exception {}
}