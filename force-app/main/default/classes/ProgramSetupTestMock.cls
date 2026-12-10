/**
 * MIB-100: fake Salesforce APIs for the Program Setup tests. Answers the login, Metadata API
 * (read, create, update, delete) and Connect API calls, and records every request so tests can
 * check what was sent.
 */
@isTest
public class ProgramSetupTestMock implements HttpCalloutMock {
    /** readMetadata answers, by component full name. Missing names come back as "doesn't exist". */
    public Map<String, String> components = new Map<String, String>();
    /** Connect API answers, by path ending (e.g. '/rows'). */
    public Map<String, String> restAnswers = new Map<String, String>();
    /** Set to make every save (create/update) fail with this message. */
    public String saveError;
    public Integer loginStatus = 200;

    public List<HttpRequest> requests = new List<HttpRequest>();

    public List<String> bodiesContaining(String text) {
        List<String> out = new List<String>();
        for (HttpRequest r : requests) {
            if (r.getBody() != null && r.getBody().contains(text)) {
                out.add(r.getBody());
            }
        }
        return out;
    }

    public HttpResponse respond(HttpRequest req) {
        requests.add(req);
        HttpResponse res = new HttpResponse();
        res.setStatusCode(200);
        String endpoint = req.getEndpoint();
        String body = req.getBody() == null ? '' : req.getBody();

        if (endpoint.contains('/services/oauth2/token')) {
            res.setStatusCode(loginStatus);
            res.setBody(loginStatus == 200 ? '{"access_token":"TEST_TOKEN"}' : '{"error":"invalid_client"}');
        } else if (endpoint.contains('/services/Soap/m/')) {
            res.setBody(soapAnswer(body));
        } else {
            res.setStatusCode(201);
            String answer = '{}';
            for (String key : restAnswers.keySet()) {
                if (endpoint.endsWith(key) || endpoint.contains(key)) {
                    answer = restAnswers.get(key);
                }
            }
            res.setBody(answer);
        }
        return res;
    }

    private String soapAnswer(String body) {
        String head = '<?xml version="1.0" encoding="UTF-8"?><soapenv:Envelope xmlns:soapenv="http://schemas.xmlsoap.org/soap/envelope/" xmlns="http://soap.sforce.com/2006/04/metadata"><soapenv:Body>';
        String tail = '</soapenv:Body></soapenv:Envelope>';
        if (body.contains('<readMetadata>')) {
            String name = body.substringBetween('<fullNames>', '</fullNames>');
            String rec = components.containsKey(name)
                ? '<records xsi:type="X">' + components.get(name) + '</records>'
                : '<records xsi:nil="true"/>';
            return head + '<readMetadataResponse><result>' + rec + '</result></readMetadataResponse>' + tail;
        }
        if (body.contains('<deleteMetadata>')) {
            return head + '<deleteMetadataResponse><result><success>true</success></result></deleteMetadataResponse>' + tail;
        }
        if (saveError != null) {
            return head + '<result><errors><message>' + saveError + '</message></errors><success>false</success></result>' + tail;
        }
        return head + '<result><fullName>x</fullName><success>true</success></result>' + tail;
    }

    // ---------------------------------------------------------------- sample metadata

    public static String matrixDefinition(String name) {
        return '<fullName>' + name + '</fullName>'
            + '<columns><columnName>DealerProgramId</columnName><columnType>Input</columnType><dataType>Text</dataType></columns>'
            + '<label>' + name + '</label>'
            + '<versions><fullName>' + name + '_V1</fullName></versions>';
    }

    public static String matrixVersion(String matrix, String apiName) {
        return '<fullName>' + apiName + '</fullName>'
            + '<decisionMatrixDefinition>' + matrix + '</decisionMatrixDefinition>'
            + '<endDate>2026-01-01T06:00:00.000Z</endDate>'
            + '<label>' + apiName + '</label>'
            + '<rank>1</rank>'
            + '<startDate>2025-01-01T06:00:00.000Z</startDate>'
            + '<status>Active</status>'
            + '<versionNumber>1</versionNumber>';
    }

    /** An expression set with one active version routing ('Prog A', 'Elite') to matrix Mx_Elite. */
    public static String expressionSet(String setName, String versionName) {
        return '<fullName>' + setName + '</fullName><label>' + setName + '</label><processType>Bre</processType>'
            + '<versions>'
            + '<fullName>' + versionName + '</fullName>'
            + '<expressionSetDefinition>' + setName + '</expressionSetDefinition>'
            + '<label>Set V2</label>'
            + '<startDate>2024-12-04T08:11:16.000Z</startDate>'
            + '<status>Active</status>'
            + '<steps><label>Branch</label><name>Branch</name><resultIncluded>false</resultIncluded>'
            + '<sequenceNumber>1</sequenceNumber><stepType>Branch</stepType></steps>'
            + '<steps><advancedCondition><conditionLogic>1 AND 2</conditionLogic>'
            + '<criteria><operator>Equals</operator><sequenceNumber>1</sequenceNumber><sourceFieldName>SetInput</sourceFieldName>'
            + '<value>&apos;Prog A&apos;</value><valueType>Literal</valueType></criteria>'
            + '<criteria><operator>Equals</operator><sequenceNumber>2</sequenceNumber><sourceFieldName>CoverageNameInput</sourceFieldName>'
            + '<value>&apos;Elite&apos;</value><valueType>Literal</valueType></criteria>'
            + '<resultParameter>condition_output__1</resultParameter></advancedCondition>'
            + '<label>Condition</label><name>Condition</name><parentStep>Branch</parentStep>'
            + '<resultIncluded>false</resultIncluded><sequenceNumber>1</sequenceNumber><stepType>AdvancedCondition</stepType></steps>'
            + '<steps><actionType>GetOutputsFromDecisionMatrix</actionType><decisionTable>'
            + '<decisionTableName>Mx_Elite</decisionTableName>'
            + '<mappings><input>true</input><name>CoverageName</name><output>false</output><type>Parameter</type><value>CoverageNameInput</value></mappings>'
            + '<type>DecisionMatrix</type></decisionTable>'
            + '<label>Mx_Elite</label><name>Mx_Elite</name><parentStep>Condition</parentStep>'
            + '<resultIncluded>true</resultIncluded><sequenceNumber>1</sequenceNumber><stepType>BusinessKnowledgeModel</stepType></steps>'
            + '<variables><collection>false</collection><dataType>Boolean</dataType><description>condition_output__1</description>'
            + '<input>false</input><name>condition_output__1</name><output>false</output><resultStep>Condition</resultStep>'
            + '<type>Variable</type><value>False</value></variables>'
            + '<variables><collection>false</collection><dataType>Text</dataType><description>CoverageNameInput</description>'
            + '<input>true</input><name>CoverageNameInput</name><output>false</output><type>Variable</type></variables>'
            + '<versionNumber>2</versionNumber>'
            + '</versions>';
    }
}