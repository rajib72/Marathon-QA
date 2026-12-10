/**
 * MIB-108 (task 9): one-off job that flags S3 File records whose S3 address (URL) is shared
 * with another S3 File record. Before MIB-108, files with the same name on the same record got
 * the same S3 address, so later uploads replaced earlier ones. Bucket versioning is off
 * (confirmed 2026-12), so the older copies can't be recovered: the records are flagged
 * "Content May Have Been Replaced" so users know, and the flagged list goes to the claims team.
 *
 * Run once per org, after the MIB-108 release (Setup > Developer Console > Execute Anonymous):
 *     Database.executeBatch(new S3SharedAddressFlagBatch(), 2000);
 * Safe to re-run: it only sets the flag, never clears it.
 */
// without sharing: an admin runs it once and it must see every S3 File record
public without sharing class S3SharedAddressFlagBatch implements Database.Batchable<sObject>, Database.Stateful {

    // Carried between chunks, because records with the same URL can straddle two chunks
    @TestVisible private String previousUrl;
    @TestVisible private Id previousId;
    @TestVisible private Boolean previousFlagged = false;
    @TestVisible private Integer flaggedCount = 0;

    public Database.QueryLocator start(Database.BatchableContext bc) {
        return Database.getQueryLocator([
            SELECT Id, V2_AWS3__File_URL__c, Content_May_Have_Been_Replaced__c
            FROM V2_AWS3__File__c
            WHERE V2_AWS3__File_URL__c != null
            ORDER BY V2_AWS3__File_URL__c, CreatedDate
        ]);
    }

    public void execute(Database.BatchableContext bc, List<V2_AWS3__File__c> scope) {
        Map<Id, V2_AWS3__File__c> toFlag = new Map<Id, V2_AWS3__File__c>();
        for (V2_AWS3__File__c file : scope) {
            if (file.V2_AWS3__File_URL__c == previousUrl) {
                if (!previousFlagged) {
                    toFlag.put(previousId, new V2_AWS3__File__c(Id = previousId, Content_May_Have_Been_Replaced__c = true));
                }
                if (!file.Content_May_Have_Been_Replaced__c) {
                    toFlag.put(file.Id, new V2_AWS3__File__c(Id = file.Id, Content_May_Have_Been_Replaced__c = true));
                }
                previousFlagged = true;
            } else {
                previousFlagged = file.Content_May_Have_Been_Replaced__c;
            }
            previousUrl = file.V2_AWS3__File_URL__c;
            previousId = file.Id;
        }
        if (!toFlag.isEmpty()) {
            List<Database.SaveResult> results = Database.update(toFlag.values(), false);
            for (Database.SaveResult result : results) {
                if (result.isSuccess()) {
                    flaggedCount++;
                } else {
                    QDX_Log.error('S3 shared address flag: ' + result.getId() + ' not updated: ' + result.getErrors()[0].getMessage());
                }
            }
            QDX_Log.publish();
        }
    }

    public void finish(Database.BatchableContext bc) {
        System.debug(LoggingLevel.INFO, 'S3SharedAddressFlagBatch flagged ' + flaggedCount + ' S3 File records');
    }
}