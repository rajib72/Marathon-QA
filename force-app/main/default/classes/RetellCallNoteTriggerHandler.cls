/**
 * MIB-177: saves Retell call notes queued by RetellCallNotePublisher.
 * Runs from RetellCallNoteTrigger as the Retell integration user (see the
 * PlatformEventSubscriberConfig RetellCallNoteTriggerConfig), so each note is owned by
 * that user. One ContentNote per Retell call ID, linked to the Policy Contract
 * (ShareType I, AllUsers); the call ID is stored on ContentVersion.Retell_Call_Id__c.
 * A contract that no longer exists, or a call that already has a note, is skipped.
 */
public without sharing class RetellCallNoteTriggerHandler {

    @TestVisible
    private static final String TITLE_PREFIX = 'AI Call Summary - ';
    private static final String TIME_ZONE = 'America/New_York';

    public static void handleAfterInsert(List<Retell_Call_Note__e> events) {
        Set<Id> contractIds = new Set<Id>();
        Set<String> callIds = new Set<String>();
        for (Retell_Call_Note__e event : events) {
            Id contractId = toContractId(event.Contract_Id__c);
            if (contractId != null && String.isNotBlank(event.Retell_Call_Id__c)) {
                contractIds.add(contractId);
                callIds.add(event.Retell_Call_Id__c);
            }
        }
        if (contractIds.isEmpty()) {
            return;
        }
        Set<Id> existingContracts = new Map<Id, InsurancePolicy>(
            [SELECT Id FROM InsurancePolicy WHERE Id IN :contractIds]).keySet();
        Set<String> savedCallIds = savedCallIds(contractIds, callIds);

        for (Retell_Call_Note__e event : events) {
            Id contractId = toContractId(event.Contract_Id__c);
            String callId = event.Retell_Call_Id__c;
            if (contractId == null || String.isBlank(callId) || String.isBlank(event.Note_Text__c)
                || savedCallIds.contains(callId)) {
                continue;
            }
            if (!existingContracts.contains(contractId)) {
                QDX_Log.error('MIB-177 Retell call ' + callId + ': Policy Contract ' + contractId + ' not found; no note saved.');
                continue;
            }
            Savepoint sp = Database.setSavepoint();
            try {
                saveNote(contractId, callId, event.Call_Started_At__c, event.Note_Text__c);
                savedCallIds.add(callId);
            } catch (Exception e) {
                Database.rollback(sp);
                QDX_Log.error('MIB-177 Retell call ' + callId + ': note not saved on ' + contractId + ': ' + e.getMessage());
            }
        }
        QDX_Log.publish();
    }

    // Call IDs that already have a note on these contracts (Retell retries, repeated events)
    private static Set<String> savedCallIds(Set<Id> contractIds, Set<String> callIds) {
        Set<Id> noteIds = new Set<Id>();
        for (ContentDocumentLink link : [
            SELECT ContentDocumentId FROM ContentDocumentLink
            WHERE LinkedEntityId IN :contractIds AND ContentDocument.FileType = 'SNOTE'
        ]) {
            noteIds.add(link.ContentDocumentId);
        }
        Set<String> found = new Set<String>();
        if (noteIds.isEmpty()) {
            return found;
        }
        for (ContentVersion version : [
            SELECT Retell_Call_Id__c FROM ContentVersion
            WHERE ContentDocumentId IN :noteIds AND Retell_Call_Id__c IN :callIds
        ]) {
            found.add(version.Retell_Call_Id__c);
        }
        return found;
    }

    private static void saveNote(Id contractId, String callId, Datetime startedAt, String noteText) {
        ContentNote note = new ContentNote(Title = title(startedAt), Content = Blob.valueOf(toHtml(noteText)));
        insert note;
        insert new ContentDocumentLink(
            ContentDocumentId = note.Id,
            LinkedEntityId = contractId,
            ShareType = 'I',
            Visibility = 'AllUsers'
        );
        ContentVersion version = [
            SELECT Id FROM ContentVersion WHERE ContentDocumentId = :note.Id AND IsLatest = true LIMIT 1
        ];
        version.Retell_Call_Id__c = callId;
        update version;
    }

    private static Id toContractId(String value) {
        if (String.isBlank(value)) {
            return null;
        }
        try {
            Id candidate = Id.valueOf(value);
            return candidate.getSobjectType() == InsurancePolicy.SObjectType ? candidate : null;
        } catch (Exception e) {
            return null;
        }
    }

    // "AI Call Summary - 2026-12-15 1:30 PM ET"
    @TestVisible
    private static String title(Datetime startedAt) {
        Datetime callTime = startedAt == null ? Datetime.now() : startedAt;
        return TITLE_PREFIX + callTime.format('yyyy-MM-dd h:mm a', TIME_ZONE) + ' ET';
    }

    // Note body: escaped as Salesforce asks for ContentNote, one paragraph per line
    @TestVisible
    private static String toHtml(String noteText) {
        List<String> paragraphs = new List<String>();
        for (String line : noteText.replace('\r\n', '\n').replace('\r', '\n').split('\n')) {
            if (String.isNotBlank(line)) {
                paragraphs.add('<p>' + line.trim().escapeXml() + '</p>');
            }
        }
        return String.join(paragraphs, '');
    }
}