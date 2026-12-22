/**
 * MIB-177: tests for RetellWebhookService (signature check, routes), RetellCallNotePublisher
 * (post-call notes) and RetellCallNoteTriggerHandler (saves the note).
 */
@isTest
private class RetellWebhookServiceTest {

    private static final String KEY = 'test-webhook-key';
    private static final String WEBHOOK_URI = '/retell/webhook';
    // 2026-12-15 18:30 UTC = 1:30 PM Eastern
    private static final Long CALL_START_MS = 1797359400000L;
    private static final String EXPECTED_TITLE = 'AI Call Summary - 2026-12-15 1:30 PM ET';
    private static final String NOTE = 'Verified. Cust asked if water pump & <hoses> covered.\nTold covered; CB# given.';

    @TestSetup
    static void setup() {
        insert new Retell_Setting__c(SetupOwnerId = UserInfo.getOrganizationId(), Webhook_Key__c = KEY);
        // Sold_Contract_Validation needs a phone or email on the customer and Sale_Date__c
        // on a new contract; TestDataFactory leaves both blank, so they are set here.
        Account acc = TestDataFactory.createAccount(false);
        acc.Phone = '5555550100';
        insert acc;
        InsurancePolicy contract = TestDataFactory.createInsurancePolicy(false, acc.Id);
        contract.Sale_Date__c = Date.today();
        insert contract;
    }

    @isTest
    static void verifiedCallSavesNoteOnContract() {
        Id contractId = contractId();
        String body = payload('call_analyzed', contractId, 'call_abc123', NOTE);

        Test.startTest();
        Map<String, Object> result = post(WEBHOOK_URI, body, signed(body));
        Test.stopTest(); // delivers the event

        System.assertEquals(200, result.get('httpStatus'), 'Accepted');
        System.assertEquals('queued', result.get('status'), 'Event queued');

        List<ContentDocumentLink> links = [
            SELECT ContentDocumentId, ShareType, Visibility FROM ContentDocumentLink
            WHERE LinkedEntityId = :contractId AND ContentDocument.FileType = 'SNOTE'
        ];
        System.assertEquals(1, links.size(), 'One note on the contract');
        System.assertEquals('I', links[0].ShareType, 'Access follows the contract');
        System.assertEquals('AllUsers', links[0].Visibility, 'Visible to everyone who can see the contract');

        Id noteId = links[0].ContentDocumentId;
        ContentNote note = [SELECT Title, Content FROM ContentNote WHERE Id = :noteId];
        System.assertEquals(EXPECTED_TITLE, note.Title, 'Title uses the call start time in Eastern time');
        System.assert(note.Content.toString().contains('CB# given.'), 'Note text saved');
        ContentVersion version = [SELECT Retell_Call_Id__c FROM ContentVersion WHERE ContentDocumentId = :noteId AND IsLatest = true];
        System.assertEquals('call_abc123', version.Retell_Call_Id__c, 'Call ID stored');
    }

    @isTest
    static void sameCallSavesOneNote() {
        Id contractId = contractId();
        String body = payload('call_analyzed', contractId, 'call_repeat', NOTE);

        Test.startTest();
        post(WEBHOOK_URI, body, signed(body));
        post(WEBHOOK_URI, body, signed(body)); // retry in the same batch
        Test.stopTest();
        post(WEBHOOK_URI, body, signed(body)); // retry after the note was saved
        Test.getEventBus().deliver();

        System.assertEquals(1, noteCount(contractId), 'Only one note per call');
    }

    @isTest
    static void differentCallsSaveSeparateNotes() {
        Id contractId = contractId();
        String first = payload('call_analyzed', contractId, 'call_one', 'Verified. First call.');
        String second = payload('call_analyzed', contractId, 'call_two', 'Verified. Second call.');

        Test.startTest();
        post(WEBHOOK_URI, first, signed(first));
        post(WEBHOOK_URI, second, signed(second));
        Test.stopTest();

        System.assertEquals(2, noteCount(contractId), 'One note per call');
    }

    @isTest
    static void unverifiedOrIncompleteCallsAreSkipped() {
        Id contractId = contractId();
        String notVerified = payload('call_analyzed', 'none', 'call_x1', 'NOT verified. Caller hung up.');
        String noNote = payload('call_analyzed', contractId, 'call_x2', '   ');
        String noCallId = payload('call_analyzed', contractId, null, NOTE);
        String accountId = payload('call_analyzed', [SELECT Id FROM Account LIMIT 1].Id, 'call_x3', NOTE);

        Test.startTest();
        Map<String, Object> r1 = post(WEBHOOK_URI, notVerified, signed(notVerified));
        Map<String, Object> r2 = post(WEBHOOK_URI, noNote, signed(noNote));
        Map<String, Object> r3 = post(WEBHOOK_URI, noCallId, signed(noCallId));
        Map<String, Object> r4 = post(WEBHOOK_URI, accountId, signed(accountId));
        Test.stopTest();

        System.assertEquals('skipped: no verified contract', r1.get('status'), 'Unverified caller');
        System.assertEquals('skipped: no contract_note', r2.get('status'), 'No note text');
        System.assertEquals('skipped: no call_id', r3.get('status'), 'No call ID');
        System.assertEquals('skipped: no verified contract', r4.get('status'), 'Not a Policy Contract Id');
        for (Map<String, Object> r : new List<Map<String, Object>>{ r1, r2, r3, r4 }) {
            System.assertEquals(200, r.get('httpStatus'), 'Acknowledged so Retell does not retry');
        }
        System.assertEquals(0, noteCount(contractId), 'Nothing saved');
    }

    @isTest
    static void otherEventsAreIgnored() {
        Id contractId = contractId();
        String started = payload('call_started', contractId, 'call_y1', NOTE);
        String ended = payload('call_ended', contractId, 'call_y2', NOTE);
        String notJson = 'not json';

        Test.startTest();
        Map<String, Object> r1 = post(WEBHOOK_URI, started, signed(started));
        Map<String, Object> r2 = post(WEBHOOK_URI, ended, signed(ended));
        Map<String, Object> r3 = post(WEBHOOK_URI, notJson, signed(notJson));
        Test.stopTest();

        System.assertEquals('ignored', r1.get('status'), 'call_started ignored');
        System.assertEquals('ignored', r2.get('status'), 'call_ended ignored');
        System.assertEquals('ignored', r3.get('status'), 'Signed but not JSON');
        System.assertEquals(0, noteCount(contractId), 'Nothing saved');
    }

    @isTest
    static void routesAreMatched() {
        String body = payload('call_started', contractId(), 'call_r1', NOTE);

        Test.startTest();
        Map<String, Object> trailingSlash = post('/retell/webhook/', body, signed(body));
        Map<String, Object> unknownFunction = post('/retell/function/update_claim', body, signed(body));
        Map<String, Object> unknownRoute = post('/retell/other', body, signed(body));
        Map<String, Object> unsignedUnknown = post('/retell/other', body, null);
        Test.stopTest();

        System.assertEquals(200, trailingSlash.get('httpStatus'), 'Trailing slash still the webhook');
        System.assertEquals(404, unknownFunction.get('httpStatus'), 'Only create_claim exists (MIB-179)');
        System.assertEquals('unknown route', unknownRoute.get('status'), 'Unknown route');
        System.assertEquals(401, unsignedUnknown.get('httpStatus'), 'Signature is checked before the route');
        System.assertEquals('function/create_claim', RetellWebhookService.route('/retell/function/Create_Claim/?x=1'), 'Route parsing');
        System.assertEquals('', RetellWebhookService.route(null), 'No URI');
    }

    @isTest
    static void badSignaturesAreRejected() {
        Id contractId = contractId();
        String body = payload('call_analyzed', contractId, 'call_z1', NOTE);
        Long now = Datetime.now().getTime();

        Test.startTest();
        List<Map<String, Object>> results = new List<Map<String, Object>>{
            post(WEBHOOK_URI, body, null),                                                  // no header
            post(WEBHOOK_URI, body, 'garbage'),                                             // malformed
            post(WEBHOOK_URI, body, signature(body, now, 'wrong-key')),                      // wrong key
            post(WEBHOOK_URI, body, signature(body, now - (10 * 60 * 1000), KEY)),           // too old
            post(WEBHOOK_URI, body, signature(body, now + (10 * 60 * 1000), KEY)),           // from the future
            post(WEBHOOK_URI, body.replace('call_z1', 'call_z2'), signature(body, now, KEY)) // body changed after signing
        };
        Test.stopTest();

        for (Map<String, Object> r : results) {
            System.assertEquals(401, r.get('httpStatus'), 'Rejected');
            System.assertEquals('invalid signature', r.get('status'), 'Status');
        }
        System.assertEquals(0, noteCount(contractId), 'Nothing saved');
    }

    @isTest
    static void noKeyConfiguredRejectsEverything() {
        delete [SELECT Id FROM Retell_Setting__c];
        String body = payload('call_analyzed', contractId(), 'call_k1', NOTE);

        Test.startTest();
        Map<String, Object> r = post(WEBHOOK_URI, body, signed(body));
        Test.stopTest();

        System.assertEquals(401, r.get('httpStatus'), 'No key, no access');
    }

    @isTest
    static void handlerSkipsMissingContract() {
        String missingId = InsurancePolicy.SObjectType.getDescribe().getKeyPrefix() + '000000000001';

        Test.startTest();
        RetellCallNoteTriggerHandler.handleAfterInsert(new List<Retell_Call_Note__e>{
            new Retell_Call_Note__e(Contract_Id__c = missingId, Retell_Call_Id__c = 'call_m1', Note_Text__c = NOTE),
            new Retell_Call_Note__e(Contract_Id__c = 'not-an-id', Retell_Call_Id__c = 'call_m2', Note_Text__c = NOTE)
        });
        Test.stopTest();

        System.assertEquals(0, [SELECT COUNT() FROM ContentVersion WHERE Retell_Call_Id__c IN ('call_m1', 'call_m2')], 'No notes saved');
    }

    @isTest
    static void noteTextIsEscapedAndTitleFormatted() {
        System.assertEquals('<p>Pump &amp; &lt;hoses&gt; &quot;ok&quot;</p><p>Second line</p>',
            RetellCallNoteTriggerHandler.toHtml('Pump & <hoses> "ok"\r\n\r\nSecond line '),
            'Escaped, blank lines dropped, one paragraph per line');
        System.assertEquals(EXPECTED_TITLE, RetellCallNoteTriggerHandler.title(Datetime.newInstance(CALL_START_MS)), 'Title');
        System.assert(RetellCallNoteTriggerHandler.title(null).startsWith('AI Call Summary - '), 'Current time when none is sent');
    }

    // ---------------------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------------------

    private static Id contractId() {
        return [SELECT Id FROM InsurancePolicy LIMIT 1].Id;
    }

    private static Integer noteCount(Id contractId) {
        return [
            SELECT COUNT() FROM ContentDocumentLink
            WHERE LinkedEntityId = :contractId AND ContentDocument.FileType = 'SNOTE'
        ];
    }

    // Shape of Retell's webhook: event + call (with collected variables and post-call analysis)
    private static String payload(String event, Object verifiedContractId, String callId, String note) {
        return JSON.serialize(new Map<String, Object>{
            'event' => event,
            'call' => new Map<String, Object>{
                'call_id' => callId,
                'start_timestamp' => CALL_START_MS,
                'collected_dynamic_variables' => new Map<String, Object>{
                    'verified_contract_id' => verifiedContractId,
                    'candidate_contract_id' => verifiedContractId
                },
                'call_analysis' => new Map<String, Object>{
                    'custom_analysis_data' => new Map<String, Object>{ 'contract_note' => note }
                }
            }
        });
    }

    private static String signed(String body) {
        return signature(body, Datetime.now().getTime(), KEY);
    }

    // Retell's format: v=<epoch ms>,d=<hex HMAC-SHA256 of body + v>
    private static String signature(String body, Long sentAt, String key) {
        String digest = EncodingUtil.convertToHex(
            Crypto.generateMac('hmacSHA256', Blob.valueOf(body + String.valueOf(sentAt)), Blob.valueOf(key)));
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