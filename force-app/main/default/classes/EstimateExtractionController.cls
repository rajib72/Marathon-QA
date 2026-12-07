/*******************************************************************************************
* @File Name          : EstimateExtractionController.cls
* @Description        : Apex for the estimateExtractionPanel LWC (inside "Claim Documents
*                       (with Tags)" on the Claim page).
*                       - startExtraction: called right after files tagged "Estimate" are
*                         saved; creates one Estimate_Extraction__c per file and queues
*                         EstimateExtractionJob.
*                       - getExtractions: the Claim's extractions and their proposed lines.
*                       - getCoverageOption: coverage check when the adjuster picks a
*                         different coverage level detail for a line.
*                       - createClaimItems: creates the Claim Items the adjuster confirmed.
*                       - dismissExtraction: hides an extraction without creating items.
*
*                       Access: the user needs edit access to the Claim (read access to view).
*                       Claim Items are inserted in user mode, so the adjuster's own object
*                       and field permissions apply, and the existing Claim Item flows run.
* Change History:
* DATE         AUTHOR                      Change Description
* ----------   --------------------        ---------------------------------------------
* 2026-11-23   (developer)                 MIB-93 Estimate line-item reading, initial version
******************************************************************************************/
public with sharing class EstimateExtractionController {

    @TestVisible private static final String ERR_NO_CLAIM_ACCESS = 'You do not have access to this Claim.';
    @TestVisible private static final String ERR_DISABLED = 'Estimate reading is turned off.';
    @TestVisible private static final String ERR_NOT_READY = 'This estimate is not ready for review.';
    @TestVisible private static final String ERR_NO_LINES = 'Pick at least one line to create.';
    @TestVisible private static final String ERR_BAD_JOB = 'Job numbers must be between 1 and 10.';
    @TestVisible private static final String ERR_BAD_TYPE = 'Unknown line type: ';
    @TestVisible private static final Integer MAX_LINES = 200;
    @TestVisible private static final Set<String> SUPPORTED = new Set<String>{ 'pdf', 'png', 'jpg', 'jpeg', 'gif', 'webp' };

    public class StartResult {
        @AuraEnabled public Integer queued = 0;
        @AuraEnabled public List<String> tooLarge = new List<String>();   // file names over the size limit
        @AuraEnabled public Decimal maxFileSizeMb;
    }

    public class ExtractionRow {
        @AuraEnabled public Id id;
        @AuraEnabled public String name;
        @AuraEnabled public String fileName;
        @AuraEnabled public String status;
        @AuraEnabled public Datetime createdDate;
        @AuraEnabled public String errorMessage;
        @AuraEnabled public Decimal itemsCreated;
        @AuraEnabled public EstimateExtractionService.Result result;
    }

    // =========================================================
    // AURA-ENABLED METHODS
    // =========================================================

    /** True when the feature is on; the panel hides itself otherwise. */
    @AuraEnabled(cacheable=true)
    public static Boolean isEnabled() {
        return EstimateExtractionService.getSettings().enabled;
    }

    /** The tag that starts reading (default "Estimate"). */
    @AuraEnabled(cacheable=true)
    public static String getTriggerTag() {
        return EstimateExtractionService.getSettings().triggerTag;
    }

    /**
     * Queues reading for the given files on the Claim.
     * Files not linked to the Claim, or not PDF/image, are skipped. Files over the size limit
     * are not sent: they get a Failed record with a plain message (shown in the panel) and
     * are listed in tooLarge so the component can warn the adjuster straight away.
     */
    @AuraEnabled
    public static StartResult startExtraction(Id claimId, List<Id> contentDocumentIds) {
        try {
            assertAccess(claimId, true);
            EstimateExtractionService.Settings settings = EstimateExtractionService.getSettings();
            if (!settings.enabled) {
                throw fail(ERR_DISABLED);
            }
            StartResult started = new StartResult();
            started.maxFileSizeMb = settings.maxFileSizeMb;
            if (contentDocumentIds == null || contentDocumentIds.isEmpty()) {
                return started;
            }
            Set<Id> linked = new Set<Id>();
            for (ContentDocumentLink link : [
                    SELECT ContentDocumentId FROM ContentDocumentLink
                    WHERE LinkedEntityId = :claimId AND ContentDocumentId IN :contentDocumentIds
                    WITH SYSTEM_MODE]) {
                linked.add(link.ContentDocumentId);
            }
            List<Estimate_Extraction__c> toRead = new List<Estimate_Extraction__c>();
            List<Estimate_Extraction__c> oversized = new List<Estimate_Extraction__c>();
            for (ContentVersion v : [
                    SELECT ContentDocumentId, Title, FileExtension, ContentSize FROM ContentVersion
                    WHERE ContentDocumentId IN :linked AND IsLatest = true
                    WITH SYSTEM_MODE]) {
                if (v.FileExtension == null || !SUPPORTED.contains(v.FileExtension.toLowerCase())) {
                    continue;
                }
                String fileName = (v.Title + '.' + v.FileExtension).abbreviate(255);
                Estimate_Extraction__c record = new Estimate_Extraction__c(
                    Claim__c = claimId,
                    Content_Document_Id__c = v.ContentDocumentId,
                    File_Name__c = fileName,
                    Status__c = EstimateExtractionService.STATUS_QUEUED,
                    OwnerId = UserInfo.getUserId()
                );
                Decimal sizeMb = EstimateExtractionService.sizeInMb(v.ContentSize);
                if (sizeMb > settings.maxFileSizeMb) {
                    record.Status__c = EstimateExtractionService.STATUS_FAILED;
                    record.Error_Message__c = EstimateExtractionService.tooLargeMessage(sizeMb, settings);
                    oversized.add(record);
                    started.tooLarge.add(fileName + ' (' + sizeMb.setScale(1) + ' MB)');
                } else {
                    toRead.add(record);
                }
            }
            List<Estimate_Extraction__c> records = new List<Estimate_Extraction__c>(toRead);
            records.addAll(oversized);
            if (records.isEmpty()) {
                return started;
            }
            insert as system records;
            if (!toRead.isEmpty()) {
                List<Id> ids = new List<Id>();
                for (Estimate_Extraction__c r : toRead) {
                    ids.add(r.Id);
                }
                System.enqueueJob(new EstimateExtractionJob(ids));
            }
            started.queued = toRead.size();
            return started;
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            logError('startExtraction', e);
            throw fail(e.getMessage());
        }
    }

    /** The Claim's extractions, newest first. Dismissed ones are left out. */
    @AuraEnabled
    public static List<ExtractionRow> getExtractions(Id claimId) {
        try {
            assertAccess(claimId, false);
            List<ExtractionRow> rows = new List<ExtractionRow>();
            for (Estimate_Extraction__c ex : [
                    SELECT Id, Name, File_Name__c, Status__c, CreatedDate, Error_Message__c,
                           Claim_Items_Created__c, Result__c
                    FROM Estimate_Extraction__c
                    WHERE Claim__c = :claimId
                    AND Status__c != :EstimateExtractionService.STATUS_DISMISSED
                    WITH SYSTEM_MODE
                    ORDER BY CreatedDate DESC
                    LIMIT 20]) {
                ExtractionRow row = new ExtractionRow();
                row.id = ex.Id;
                row.name = ex.Name;
                row.fileName = ex.File_Name__c;
                row.status = ex.Status__c;
                row.createdDate = ex.CreatedDate;
                row.errorMessage = ex.Error_Message__c;
                row.itemsCreated = ex.Claim_Items_Created__c;
                if (ex.Status__c == EstimateExtractionService.STATUS_READY && String.isNotBlank(ex.Result__c)) {
                    row.result = (EstimateExtractionService.Result) JSON.deserialize(
                        ex.Result__c, EstimateExtractionService.Result.class);
                }
                rows.add(row);
            }
            return rows;
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            logError('getExtractions', e);
            throw fail(e.getMessage());
        }
    }

    /**
     * Coverage for one coverage level detail picked by the adjuster.
     * Returns a Line with only the coverage fields filled; "No match" if the detail
     * isn't on this Claim's coverage level.
     */
    @AuraEnabled
    public static EstimateExtractionService.Line getCoverageOption(Id claimId, Id coverageLevelDetailId) {
        try {
            assertAccess(claimId, false);
            EstimateExtractionService.Line line = new EstimateExtractionService.Line();
            EstimateExtractionService.applyCoverage(line, optionFor(claimId, coverageLevelDetailId));
            return line;
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            logError('getCoverageOption', e);
            throw fail(e.getMessage());
        }
    }

    /**
     * Creates the confirmed lines as Claim Items.
     * @param linesJson JSON list of EstimateExtractionService.Line (as edited in the review)
     * @return number of Claim Items created
     */
    @AuraEnabled
    public static Integer createClaimItems(Id extractionId, String linesJson) {
        try {
            Estimate_Extraction__c ex = loadExtraction(extractionId);
            assertAccess(ex.Claim__c, true);
            if (ex.Status__c != EstimateExtractionService.STATUS_READY) {
                throw fail(ERR_NOT_READY);
            }
            EstimateExtractionService.Result stored = (EstimateExtractionService.Result) JSON.deserialize(
                ex.Result__c, EstimateExtractionService.Result.class);

            List<EstimateExtractionService.Line> lines = (List<EstimateExtractionService.Line>) JSON.deserialize(
                linesJson, List<EstimateExtractionService.Line>.class);
            List<EstimateExtractionService.Line> chosen = new List<EstimateExtractionService.Line>();
            for (EstimateExtractionService.Line l : lines) {
                if (l.include == true) {
                    chosen.add(l);
                }
            }
            if (chosen.isEmpty()) {
                throw fail(ERR_NO_LINES);
            }
            if (chosen.size() > MAX_LINES) {
                throw fail('No more than ' + MAX_LINES + ' lines at a time.');
            }

            // Only coverage level details on this Claim's coverage level are accepted
            Map<Id, Id> detailToComponent = new Map<Id, Id>();
            Map<Id, String> detailToComponentName = new Map<Id, String>();
            for (EstimateExtractionService.CoverageOption o : EstimateExtractionService.loadCoverageOptions(stored.coverageLevelId)) {
                detailToComponent.put(o.detailId, o.lossComponentId);
                detailToComponentName.put(o.detailId, String.isNotBlank(o.component) ? o.component : o.category);
            }
            Set<Id> validDetails = detailToComponent.keySet();

            Map<String, Schema.SObjectField> fieldMap = Schema.SObjectType.ClaimItem.fields.getMap();
            String source = ('Read from estimate ' + ex.Name + ' (' + ex.File_Name__c + ')').abbreviate(255);
            List<ClaimItem> items = new List<ClaimItem>();
            for (EstimateExtractionService.Line l : chosen) {
                if (l.jobNumber == null || l.jobNumber < 1 || l.jobNumber > 10) {
                    throw fail(ERR_BAD_JOB);
                }
                if (!EstimateExtractionService.DETAIL_TYPES.contains(l.detailType)) {
                    throw fail(ERR_BAD_TYPE + l.detailType);
                }
                Decimal qty = l.quantity == null ? 1 : l.quantity;
                Decimal total = l.lineTotal;
                Decimal rate = l.unitPrice;
                if (rate == null && total != null) {
                    rate = qty == 0 ? total : (total / qty).setScale(2);
                }
                if (total == null && rate != null) {
                    total = (qty * rate).setScale(2);
                }
                // Subtotal fields are formulas (quantity x rate), so the rate must carry an edited total
                if (total != null && rate != null && qty != 0 && (qty * rate).setScale(2) != total.setScale(2)) {
                    rate = (total / qty).setScale(2);
                }
                Id detailId = validDetails.contains(l.coverageLevelDetailId) ? l.coverageLevelDetailId : null;

                ClaimItem item = new ClaimItem(ClaimId = ex.Claim__c);
                // Name = the Loss Component, as adjusters name Claim Items today; the shop's text goes in Description
                String itemName = detailId == null ? null : detailToComponentName.get(detailId);
                if (String.isBlank(itemName)) {
                    itemName = String.isBlank(l.description) ? 'Estimate line' : l.description;
                }
                put(item, fieldMap, 'Name', itemName.abbreviate(255));
                put(item, fieldMap, 'Description', l.description);
                put(item, fieldMap, 'Status__c', 'Requested');
                put(item, fieldMap, 'Job_Number__c', String.valueOf(l.jobNumber));
                put(item, fieldMap, 'Detail_Type__c', l.detailType);
                put(item, fieldMap, 'Loss_Type__c', l.detailType == 'Inspection' ? 'Inspection' : 'Repair');
                put(item, fieldMap, 'Part_Number__c', String.isBlank(l.partNumber) ? null : l.partNumber.abbreviate(255));
                // Gross = what the shop asked for; adjusted fields start equal and the adjuster changes them
                put(item, fieldMap, 'Gross_Quantity__c', qty);
                put(item, fieldMap, 'Processed_Parts__c', rate);       // label "Gross Rate"
                put(item, fieldMap, 'Gross_Subtotal__c', total);
                put(item, fieldMap, 'Quantity__c', qty);
                put(item, fieldMap, 'Rate__c', rate);                  // label "Adjusted Rate"
                put(item, fieldMap, 'Subtotal__c', total);
                put(item, fieldMap, 'Coverage_Level_Detail__c', detailId);
                put(item, fieldMap, 'Loss_Description__c', detailId == null ? null : detailToComponent.get(detailId));
                put(item, fieldMap, 'Detail_Comments__c', source);
                items.add(item);
            }

            insert as user items;

            ex.Status__c = EstimateExtractionService.STATUS_CREATED;
            ex.Claim_Items_Created__c = items.size();
            update as system ex;
            return items.size();
        } catch (AuraHandledException e) {
            throw e;
        } catch (DmlException e) {
            logError('createClaimItems', e);
            throw fail('Claim Items not created: ' + e.getDmlMessage(0));
        } catch (Exception e) {
            logError('createClaimItems', e);
            throw fail(e.getMessage());
        }
    }

    /** Hides an extraction (for example a wrong file) without creating anything. */
    @AuraEnabled
    public static void dismissExtraction(Id extractionId) {
        try {
            Estimate_Extraction__c ex = loadExtraction(extractionId);
            assertAccess(ex.Claim__c, true);
            ex.Status__c = EstimateExtractionService.STATUS_DISMISSED;
            update as system ex;
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            logError('dismissExtraction', e);
            throw fail(e.getMessage());
        }
    }

    // =========================================================
    // HELPERS
    // =========================================================

    private static Estimate_Extraction__c loadExtraction(Id extractionId) {
        List<Estimate_Extraction__c> found = [
            SELECT Id, Name, Claim__c, Status__c, Result__c, File_Name__c
            FROM Estimate_Extraction__c WHERE Id = :extractionId
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        if (found.isEmpty()) {
            throw fail(ERR_NOT_READY);
        }
        return found[0];
    }

    private static EstimateExtractionService.CoverageOption optionFor(Id claimId, Id detailId) {
        if (detailId == null) {
            return null;
        }
        Claim c = [
            SELECT PolicyNumber.Coverage_Level__c, Contract_s_Coverage_Level__c
            FROM Claim WHERE Id = :claimId WITH SYSTEM_MODE LIMIT 1
        ];
        Id levelId = c.PolicyNumber != null && c.PolicyNumber.Coverage_Level__c != null
            ? c.PolicyNumber.Coverage_Level__c : c.Contract_s_Coverage_Level__c;
        for (EstimateExtractionService.CoverageOption o : EstimateExtractionService.loadCoverageOptions(levelId)) {
            if (o.detailId == detailId) {
                return o;
            }
        }
        return null;
    }

    /** Sets a field only if it exists and the running user can write it. */
    private static void put(SObject record, Map<String, Schema.SObjectField> fieldMap, String name, Object value) {
        Schema.SObjectField field = fieldMap.get(name);
        if (field == null || value == null) {
            return;
        }
        Schema.DescribeFieldResult d = field.getDescribe();
        if (d.isCreateable() && !d.isCalculated()) {
            record.put(name, value);
        }
    }

    private static void assertAccess(Id claimId, Boolean needEdit) {
        if (claimId == null || claimId.getSObjectType() != Claim.SObjectType) {
            throw fail(ERR_NO_CLAIM_ACCESS);
        }
        List<UserRecordAccess> access = [
            SELECT RecordId, HasReadAccess, HasEditAccess
            FROM UserRecordAccess
            WHERE UserId = :UserInfo.getUserId() AND RecordId = :claimId
            LIMIT 1
        ];
        Boolean ok = !access.isEmpty() && (needEdit ? access[0].HasEditAccess : access[0].HasReadAccess);
        if (!ok) {
            throw fail(ERR_NO_CLAIM_ACCESS);
        }
    }

    private static AuraHandledException fail(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }

    private static void logError(String method, Exception e) {
        QDX_Log.error('EstimateExtractionController.' + method + ': ' + e.getMessage()
            + ' Line Number: ' + e.getLineNumber());
        QDX_Log.publish();
    }
}