/**
 * MIB-100 Program Setup wizard: calls this org's own APIs (Metadata API over SOAP, Connect REST API)
 * as the Program Setup integration user.
 *
 * The wizard's steps run in the background, where Apex has no session that can call the APIs.
 * So the access token comes from the OAuth client credentials flow, through the Named Credential
 * Program_Setup_Token. The client ID and secret are parameters of the External Credential
 * Program_Setup_Self (principal Program_Setup_Principal), entered by hand in each org, never in Git.
 *
 * Also holds the small XML and date helpers the services share.
 */
public with sharing class ProgramSetupApi {
    public static final String API_VERSION = '62.0';
    public static final String ORG_TIME_ZONE = 'America/Chicago';

    @TestVisible private static String cachedToken;

    public class ApiException extends Exception {}

    // ------------------------------------------------------------------ login

    /** Access token for the Program Setup integration user (cached for the transaction). */
    public static String accessToken() {
        if (cachedToken != null) {
            return cachedToken;
        }
        HttpRequest req = new HttpRequest();
        req.setEndpoint('callout:Program_Setup_Token/services/oauth2/token');
        req.setMethod('POST');
        req.setTimeout(60000);
        req.setHeader('Content-Type', 'application/x-www-form-urlencoded');
        req.setBody('grant_type=client_credentials'
            + '&client_id={!$Credential.Program_Setup_Self.ClientId}'
            + '&client_secret={!$Credential.Program_Setup_Self.ClientSecret}');
        HttpResponse res = new Http().send(req);
        if (res.getStatusCode() != 200) {
            throw new ApiException('Program Setup login failed (HTTP ' + res.getStatusCode() + '): '
                + String.valueOf(res.getBody()).left(500));
        }
        Map<String, Object> m = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
        cachedToken = (String) m.get('access_token');
        return cachedToken;
    }

    public static String baseUrl() {
        return URL.getOrgDomainUrl().toExternalForm();
    }

    // ------------------------------------------------------------------ Metadata API (SOAP)

    /** Sends one Metadata API call; returns the raw response. */
    public static String soap(String operationXml) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint(baseUrl() + '/services/Soap/m/' + API_VERSION);
        req.setMethod('POST');
        req.setTimeout(120000);
        req.setHeader('Content-Type', 'text/xml; charset=UTF-8');
        req.setHeader('SOAPAction', '""');
        req.setBody('<?xml version="1.0" encoding="UTF-8"?>'
            + '<soapenv:Envelope xmlns:soapenv="http://schemas.xmlsoap.org/soap/envelope/"'
            + ' xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"'
            + ' xmlns="http://soap.sforce.com/2006/04/metadata">'
            + '<soapenv:Header><SessionHeader><sessionId>' + accessToken()
            + '</sessionId></SessionHeader></soapenv:Header>'
            + '<soapenv:Body>' + operationXml + '</soapenv:Body></soapenv:Envelope>');
        HttpResponse res = new Http().send(req);
        String body = String.valueOf(res.getBody());
        if (res.getStatusCode() != 200) {
            throw new ApiException('Metadata API error (HTTP ' + res.getStatusCode() + '): '
                + firstValue(body, 'faultstring', body.left(500)));
        }
        return body;
    }

    /**
     * The XML of one metadata component (everything inside its records element), or null when it
     * doesn't exist.
     */
    public static String readMetadata(String mdType, String fullName) {
        String body = soap('<readMetadata><type>' + mdType + '</type><fullNames>' + fullName.escapeXml()
            + '</fullNames></readMetadata>');
        Integer s = body.indexOf('<records');
        if (s < 0) {
            return null;
        }
        Integer gt = body.indexOf('>', s);
        if (body.substring(s, gt).endsWith('/')) {
            return null;
        }
        Integer e = body.lastIndexOf('</records>');
        if (e < gt) {
            return null;
        }
        String rec = body.substring(gt + 1, e);
        return rec.contains('<fullName>') ? rec : null;
    }

    public static void createMetadata(String mdType, String componentXml) {
        save('createMetadata', mdType, componentXml);
    }

    public static void updateMetadata(String mdType, String componentXml) {
        save('updateMetadata', mdType, componentXml);
    }

    /** Deletes one component. Returns false (no exception) when Salesforce says it failed. */
    public static Boolean deleteMetadata(String mdType, String fullName) {
        String body = soap('<deleteMetadata><type>' + mdType + '</type><fullNames>' + fullName.escapeXml()
            + '</fullNames></deleteMetadata>');
        return body.contains('<success>true</success>');
    }

    private static void save(String operation, String mdType, String componentXml) {
        String body = soap('<' + operation + '><metadata xsi:type="' + mdType + '">' + componentXml
            + '</metadata></' + operation + '>');
        if (!body.contains('<success>true</success>')) {
            throw new ApiException(operation + ' of ' + mdType + ' failed: '
                + firstValue(body, 'message', body.left(500)));
        }
    }

    // ------------------------------------------------------------------ Connect REST API

    /** POSTs JSON to /services/data/vXX.X + path; returns the parsed response (null when empty). */
    public static Object postJson(String path, Object payload) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint(baseUrl() + '/services/data/v' + API_VERSION + path);
        req.setMethod('POST');
        req.setTimeout(120000);
        req.setHeader('Authorization', 'Bearer ' + accessToken());
        req.setHeader('Content-Type', 'application/json');
        req.setBody(JSON.serialize(payload));
        HttpResponse res = new Http().send(req);
        String body = String.valueOf(res.getBody());
        if (res.getStatusCode() >= 300) {
            throw new ApiException('API error on ' + path + ' (HTTP ' + res.getStatusCode() + '): ' + body.left(500));
        }
        return String.isBlank(body) ? null : JSON.deserializeUntyped(body);
    }

    // ------------------------------------------------------------------ XML helpers

    /** Value of the first <tag>...</tag>, or fallback. */
    public static String firstValue(String xml, String tag, String fallback) {
        String v = xml == null ? null : xml.substringBetween('<' + tag + '>', '</' + tag + '>');
        return v == null ? fallback : v;
    }

    /** Replaces the value of the first <tag>...</tag> (adds nothing if the tag is missing). */
    public static String setFirst(String xml, String tag, String value) {
        String open = '<' + tag + '>';
        String close = '</' + tag + '>';
        Integer s = xml.indexOf(open);
        if (s < 0) {
            return xml;
        }
        Integer e = xml.indexOf(close, s);
        return xml.substring(0, s + open.length()) + value + xml.substring(e);
    }

    /** Replaces the value of every <tag>...</tag>. */
    public static String setAll(String xml, String tag, String value) {
        return xml.replaceAll('<' + tag + '>[^<]*</' + tag + '>',
            '<' + tag + '>' + value.replace('\\', '\\\\').replace('$', '\\$') + '</' + tag + '>');
    }

    /** Removes every <tag>...</tag> block (non-nested). */
    public static String removeAll(String xml, String tag) {
        String open = '<' + tag + '>';
        String close = '</' + tag + '>';
        Integer s = xml.indexOf(open);
        while (s >= 0) {
            Integer e = xml.indexOf(close, s) + close.length();
            xml = xml.substring(0, s) + xml.substring(e);
            s = xml.indexOf(open);
        }
        return xml;
    }

    /** All <tag>...</tag> blocks, tags included (non-nested). */
    public static List<String> blocks(String xml, String tag) {
        List<String> out = new List<String>();
        String open = '<' + tag + '>';
        String close = '</' + tag + '>';
        Integer s = xml.indexOf(open);
        while (s >= 0) {
            Integer e = xml.indexOf(close, s) + close.length();
            out.add(xml.substring(s, e));
            s = xml.indexOf(open, e);
        }
        return out;
    }

    /** First <tag>...</tag> block containing mustContain, or null. */
    public static String findBlock(String xml, String tag, String mustContain) {
        for (String b : blocks(xml, tag)) {
            if (b.contains(mustContain)) {
                return b;
            }
        }
        return null;
    }

    // ------------------------------------------------------------------ dates

    /** Midnight, org time (Central), at the start of the given date. */
    public static Datetime startOfDay(Date d) {
        Datetime gmtMidnight = Datetime.newInstanceGmt(d, Time.newInstance(0, 0, 0, 0));
        Integer offsetMs = TimeZone.getTimeZone(ORG_TIME_ZONE).getOffset(gmtMidnight);
        return gmtMidnight.addSeconds(-offsetMs / 1000);
    }

    /** Metadata API date-time format, e.g. 2027-01-01T06:00:00.000Z. */
    public static String isoGmt(Datetime dt) {
        return dt.formatGmt('yyyy-MM-dd\'T\'HH:mm:ss.SSS\'Z\'');
    }
}