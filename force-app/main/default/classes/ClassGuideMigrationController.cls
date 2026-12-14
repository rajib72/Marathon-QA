/**
 * @description MIB-150 Stage 3. "Differences Report" action on a Class Guide: starts the dry-run differences
 * report (ClassGuideDifferencesBatch) and lists the guide's latest report and migration log files.
 */
public with sharing class ClassGuideMigrationController {

    static final Integer FILE_ROWS = 10;

    public class FileRow {
        @AuraEnabled public Id documentId;
        @AuraEnabled public String title;
        @AuraEnabled public Datetime created;
        @AuraEnabled public String description;
    }

    public class Info {
        @AuraEnabled public String guideName;
        @AuraEnabled public Boolean active;
        @AuraEnabled public Integer activeRuleCount;
        @AuraEnabled public Boolean running;
        @AuraEnabled public List<FileRow> files = new List<FileRow>();
    }

    @AuraEnabled
    public static Info getInfo(Id guideId) {
        try {
            Class_Guide__c g = [SELECT Id, Name, Active__c, (SELECT Id FROM Class_Rules__r WHERE Active__c = true)
                                FROM Class_Guide__c WHERE Id = :guideId];
            Info i = new Info();
            i.guideName = g.Name;
            i.active = g.Active__c;
            i.activeRuleCount = g.Class_Rules__r.size();
            i.running = reportRunning();
            for (ContentDocumentLink l : [
                    SELECT ContentDocumentId, ContentDocument.Title, ContentDocument.CreatedDate, ContentDocument.Description
                    FROM ContentDocumentLink WHERE LinkedEntityId = :guideId]) {
                FileRow f = new FileRow();
                f.documentId = l.ContentDocumentId;
                f.title = l.ContentDocument.Title;
                f.created = l.ContentDocument.CreatedDate;
                f.description = l.ContentDocument.Description;
                i.files.add(f);
            }
            i.files = newestFirst(i.files);
            return i;
        } catch (Exception e) {
            throw auraError(e);
        }
    }

    @AuraEnabled
    public static String runReport(Id guideId) {
        try {
            Class_Guide__c g = [SELECT Id, Name, (SELECT Id FROM Class_Rules__r WHERE Active__c = true LIMIT 1)
                                FROM Class_Guide__c WHERE Id = :guideId];
            if (g.Class_Rules__r.isEmpty()) {
                throw new ReportException('This guide has no active rules to compare.');
            }
            if (reportRunning()) {
                throw new ReportException('A differences report is already running. Wait for it to finish (its file appears here).');
            }
            Database.executeBatch(new ClassGuideDifferencesBatch(g.Id), ClassGuideDifferencesBatch.SCOPE_SIZE);
            return 'Differences report started for ' + g.Name + '. It checks every VIN (about 15 to 45 minutes); '
                + 'the CSV file appears in this action and under Files on the guide.';
        } catch (Exception e) {
            throw auraError(e);
        }
    }

    static List<FileRow> newestFirst(List<FileRow> rows) {
        Map<String, FileRow> byKey = new Map<String, FileRow>();
        List<String> keys = new List<String>();
        for (FileRow f : rows) {
            String k = f.created.formatGmt('yyyyMMddHHmmss') + String.valueOf(f.documentId);
            keys.add(k);
            byKey.put(k, f);
        }
        keys.sort();
        List<FileRow> out = new List<FileRow>();
        for (Integer i = keys.size() - 1; i >= 0 && out.size() < FILE_ROWS; i--) {
            out.add(byKey.get(keys[i]));
        }
        return out;
    }

    static Boolean reportRunning() {
        return [SELECT COUNT() FROM AsyncApexJob
                WHERE ApexClass.Name = 'ClassGuideDifferencesBatch' AND JobType = 'BatchApex'
                  AND Status IN ('Holding', 'Queued', 'Preparing', 'Processing')] > 0;
    }

    static AuraHandledException auraError(Exception e) {
        String msg = e instanceof ReportException ? e.getMessage() : 'Something went wrong: ' + e.getMessage();
        AuraHandledException ae = new AuraHandledException(msg);
        ae.setMessage(msg);
        return ae;
    }

    public class ReportException extends Exception {}
}