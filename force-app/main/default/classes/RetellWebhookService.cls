/**
 * MIB-177: the one public entry point for Retell. Design: decisions/2026-12-retell-call-notes.md.
 *
 * Reached through the dedicated public Salesforce Site "Retell Webhooks", so it runs as that
 * Site's guest user. Every request must carry a valid X-Retell-Signature header
 * ("v=<epoch ms>,d=<hex HMAC-SHA256 of raw body + v>", keyed with the Retell webhook API key
 * in the custom setting Retell_Setting__c.Webhook_Key__c, sent within 5 minutes). Retell signs
 * both its post-call webhooks and its in-call custom function requests this way. Nothing is
 * read before the check passes.
 *
 * Routes (under <Site URL>/services/apexrest):
 *   POST /retell/webhook                 Retell agent webhook (webhook_url). call_analyzed ->
 *                                        RetellCallNotePublisher (MIB-177 contract notes).
 *   POST /retell/function/create_claim   In-call custom function (MIB-179). The guest user can't
 *                                        read contracts or claims, so RetellClaimForwarder passes
 *                                        the request on, logged in as the Retell user, to
 *                                        RetellClaimIntakeService; its answer ({"status": ...},
 *                                        HTTP 200) goes back to the bot unchanged.
 *   POST /retell/function/<other>        Reserved for more in-call functions: 404.
 *
 * Responses: JSON {"status": ...}. 200 handled, ignored or skipped (so Retell doesn't retry);
 * 401 invalid signature; 404 unknown route; 500 error (logged with QDX_Log; Retell retries).
 */
@RestResource(urlMapping='/retell/*')
global without sharing class RetellWebhookService {

    @TestVisible
    private static final Long MAX_AGE_MS = 5 * 60 * 1000;
    private static final String SIGNATURE_HEADER = 'x-retell-signature';

    @HttpPost
    global static void receive() {
        RestRequest req = RestContext.request;
        String body = req.requestBody == null ? '' : req.requestBody.toString();
        Integer statusCode;
        Map<String, Object> response;
        String rawResponse;
        if (!signatureIsValid(body, header(req, SIGNATURE_HEADER))) {
            statusCode = 401;
            response = status('invalid signature');
        } else {
            String route = route(req.requestURI);
            try {
                if (route == 'webhook') {
                    response = status(RetellCallNotePublisher.handle(body));
                    statusCode = 200;
                } else if (route == 'function/create_claim') {
                    RetellClaimForwarder.Result forwarded =
                        RetellClaimForwarder.forward(body, header(req, SIGNATURE_HEADER));
                    statusCode = forwarded.statusCode;
                    rawResponse = forwarded.body;
                } else {
                    response = status('unknown route');
                    statusCode = 404;
                }
            } catch (Exception e) {
                QDX_Log.error('Retell request on ' + route + ' failed: ' + e.getMessage() + ' | ' + e.getStackTraceString());
                QDX_Log.publish();
                statusCode = 500;
                response = status('error');
            }
        }
        RestResponse res = RestContext.response;
        res.statusCode = statusCode;
        res.addHeader('Content-Type', 'application/json');
        res.responseBody = Blob.valueOf(rawResponse != null ? rawResponse : JSON.serialize(response));
    }

    private static Map<String, Object> status(String outcome) {
        return new Map<String, Object>{ 'status' => outcome };
    }

    // "/retell/webhook" -> "webhook"; "/retell/function/create_claim/" -> "function/create_claim"
    @TestVisible
    private static String route(String requestUri) {
        String path = requestUri == null ? '' : requestUri.substringBefore('?');
        String tail = path.contains('/retell/') ? path.substringAfter('/retell/') : '';
        tail = tail.removeEnd('/');
        return tail.toLowerCase();
    }

    // ---------------------------------------------------------------------------------
    // Signature
    // ---------------------------------------------------------------------------------

    /** Also used by RetellClaimIntakeService, which checks the forwarded request again. */
    public static Boolean signatureIsValid(String body, String signature) {
        String key = webhookKey();
        if (String.isBlank(key) || String.isBlank(signature)) {
            return false;
        }
        String sentAt;
        String digest;
        for (String part : signature.split(',')) {
            String trimmed = part.trim();
            if (trimmed.startsWith('v=')) {
                sentAt = trimmed.substring(2);
            } else if (trimmed.startsWith('d=')) {
                digest = trimmed.substring(2);
            }
        }
        if (String.isBlank(sentAt) || String.isBlank(digest) || !sentAt.isNumeric() || sentAt.length() > 15) {
            return false;
        }
        if (Math.abs(Datetime.now().getTime() - Long.valueOf(sentAt)) > MAX_AGE_MS) {
            return false;
        }
        return constantTimeEquals(sign(body, sentAt, key), digest.toLowerCase());
    }

    @TestVisible
    private static String sign(String body, String sentAt, String key) {
        return EncodingUtil.convertToHex(
            Crypto.generateMac('hmacSHA256', Blob.valueOf(body + sentAt), Blob.valueOf(key)));
    }

    private static Boolean constantTimeEquals(String expected, String given) {
        if (expected == null || given == null || expected.length() != given.length()) {
            return false;
        }
        Integer diff = 0;
        for (Integer i = 0; i < expected.length(); i++) {
            diff |= expected.charAt(i) ^ given.charAt(i);
        }
        return diff == 0;
    }

    private static String webhookKey() {
        Retell_Setting__c setting = Retell_Setting__c.getOrgDefaults();
        return setting == null ? null : setting.Webhook_Key__c;
    }

    private static String header(RestRequest req, String name) {
        if (req.headers == null) {
            return null;
        }
        for (String key : req.headers.keySet()) {
            if (key != null && key.equalsIgnoreCase(name)) {
                return req.headers.get(key);
            }
        }
        return null;
    }
}