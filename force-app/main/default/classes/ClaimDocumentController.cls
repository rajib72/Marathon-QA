/*******************************************************************************************
* @File Name          : ClaimDocumentController.cls
* @Description        : MRT3-46 Document Upload Tags. Apex for the claimDocumentUpload and
*                       claimDocumentList LWCs on the Claim record page.
*                       - Saves tags/description on files right after they are uploaded
*                         (ContentVersion.Document_Tags__c / ContentVersion.Description).
*                       - Lists a Claim's files from both places they can live: Salesforce
*                         Files (waiting for S3FileMigrationBatch) and V2_AWS3__File__c (in S3).
*                       - Edits tags/description on either kind of record.
*                       - MIB-99: renames files still in Salesforce. Files already in S3 keep
*                         their name (the AWS Files component pairs S3 files by name).
*
*                       Access rules
*                       - Viewing: the user must be able to read the Claim.
*                       - Tagging/editing: the user needs the Edit_Document_Tags custom
*                         permission (Claims_DocumentTagging permission set) AND edit access
*                         to the Claim. Updates then run in system mode so a user can tag a
*                         file someone else uploaded to a Claim they can edit.
*                       - Renaming (MIB-99): the Rename_Claim_Documents custom permission
*                         (Claims_RenameDocuments permission set) AND edit access to the Claim.
* Change History:
* DATE         AUTHOR                      Change Description
* ----------   --------------------        ---------------------------------------------
* 2026-11-04   (developer)                 MRT3-46 Initial version
* 2026-12-07   (developer)                 MIB-99 Rename Claim files; original name kept
* 2026-12-09   (developer)                 MIB-99 Rename only files still in Salesforce
* 2026-12-07   (developer)                 MIB-108 Test-only Claim access switch (no Claim inserts in tests)
******************************************************************************************/
public with sharing class ClaimDocumentController {

    public static final String CUSTOM_PERMISSION = 'Edit_Document_Tags';
    public static final String RENAME_PERMISSION = 'Rename_Claim_Documents';
    public static final String SOURCE_SALESFORCE = 'Salesforce';
    public static final String SOURCE_S3 = 'S3';
    @TestVisible private static final String NOTE_EXTENSION = 'snote';
    @TestVisible private static final Integer DESCRIPTION_MAX = 1000;
    @TestVisible private static final Integer NAME_MAX = 255;
    // Characters that break the S3 move for files not yet migrated (MIB-99)
    @TestVisible private static final String BLOCKED_NAME_CHARS = '/ \\ : * ? " < > | # %';
    private static final Pattern BLOCKED_NAME_PATTERN = Pattern.compile('[/\\\\:*?"<>|#%]');

    @TestVisible private static final String ERR_NO_PERMISSION =
        'You need the Claims Document Tagging permission set to tag documents.';
    @TestVisible private static final String ERR_NO_CLAIM_ACCESS =
        'You do not have access to this Claim.';
    @TestVisible private static final String ERR_NO_TAGS =
        'Choose at least one document tag.';
    @TestVisible private static final String ERR_BAD_TAG =
        'One or more tags are not on the Document Tags list: ';
    @TestVisible private static final String ERR_NOT_ON_CLAIM =
        'This file is not attached to this Claim.';
    @TestVisible private static final String ERR_FILE_MOVED =
        'This file was just moved to S3. Refresh the list and try again.';
    @TestVisible private static final String ERR_NO_RENAME =
        'You do not have permission to rename Claim documents.';
    @TestVisible private static final String ERR_NAME_REQUIRED =
        'Enter a file name.';
    @TestVisible private static final String ERR_NAME_TOO_LONG =
        'The file name is too long. Use 255 characters or fewer, including the extension.';
    @TestVisible private static final String ERR_RENAME_S3 =
        'This file has already moved to S3 and can\'t be renamed.';
    @TestVisible private static final String ERR_NAME_BAD_CHARS =
        'The file name can\'t contain these characters: ' + BLOCKED_NAME_CHARS;

    // =========================================================
    // DTOs
    // =========================================================
    public class DocumentRow implements Comparable {
        @AuraEnabled public Id recordId;            // ContentVersion Id or V2_AWS3__File__c Id
        @AuraEnabled public Id contentDocumentId;   // Salesforce files only (for preview)
        @AuraEnabled public String source;          // 'Salesforce' or 'S3'
        @AuraEnabled public String fileName;
        @AuraEnabled public String fileType;
        @AuraEnabled public List<String> tags;
        @AuraEnabled public String description;
        @AuraEnabled public Datetime addedDate;
        @AuraEnabled public String originalFileName; // MIB-99: set once the file is renamed

        public Integer compareTo(Object other) {
            DocumentRow o = (DocumentRow) other;
            Long mine = addedDate == null ? 0 : addedDate.getTime();
            Long theirs = o.addedDate == null ? 0 : o.addedDate.getTime();
            if (mine == theirs) { return 0; }
            return mine > theirs ? -1 : 1; // newest first
        }
    }

    public class DocumentsResult {
        @AuraEnabled public Boolean canEdit;
        @AuraEnabled public Boolean canRename;      // MIB-99
        @AuraEnabled public List<DocumentRow> documents;
    }

    public class TagOption {
        @AuraEnabled public String label;
        @AuraEnabled public String value;
        TagOption(String label, String value) {
            this.label = label;
            this.value = value;
        }
    }

    // =========================================================
    // AURA-ENABLED METHODS
    // =========================================================

    /** Active values of the Document Tags global value set, in set order. */
    @AuraEnabled(cacheable=true)
    public static List<TagOption> getTagOptions() {
        List<TagOption> options = new List<TagOption>();
        for (Schema.PicklistEntry entry :
                ContentVersion.Document_Tags__c.getDescribe().getPicklistValues()) {
            if (entry.isActive()) {
                options.add(new TagOption(entry.getLabel(), entry.getValue()));
            }
        }
        return options;
    }

    /** True when the running user has the Edit_Document_Tags custom permission. */
    @AuraEnabled(cacheable=true)
    public static Boolean canEditTags() {
        return FeatureManagement.checkPermission(CUSTOM_PERMISSION);
    }

    /** MIB-99: true when the running user has the Rename_Claim_Documents custom permission. */
    @AuraEnabled(cacheable=true)
    public static Boolean canRenameDocuments() {
        return FeatureManagement.checkPermission(RENAME_PERMISSION);
    }

    /**
     * Called by claimDocumentUpload right after lightning-file-upload finishes.
     * Only files actually linked to the Claim are updated.
     * @return number of files tagged (can be lower than requested if the S3 batch
     *         moved a file in the seconds between upload and save)
     */
    @AuraEnabled
    public static Integer saveUploadedFileTags(Id claimId, List<Id> contentDocumentIds,
                                               List<String> tags, String description) {
        try {
            assertCanEdit(claimId);
            String tagValue = validateTags(tags);
            String cleanDescription = cleanDescription(description);

            if (contentDocumentIds == null || contentDocumentIds.isEmpty()) {
                return 0;
            }
            Set<Id> linkedIds = linkedDocumentIds(claimId, new Set<Id>(contentDocumentIds));
            if (linkedIds.isEmpty()) {
                return 0;
            }

            List<ContentVersion> versions = [
                SELECT Id
                FROM ContentVersion
                WHERE ContentDocumentId IN :linkedIds
                AND IsLatest = true
            ];
            for (ContentVersion version : versions) {
                version.Document_Tags__c = tagValue;
                version.Description = cleanDescription;
            }
            update versions;
            return versions.size();
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            logError('saveUploadedFileTags', e);
            throw fail(e.getMessage());
        }
    }

    /** All documents on a Claim: Salesforce files still waiting to move, plus S3 files. */
    @AuraEnabled
    public static DocumentsResult getClaimDocuments(Id claimId) {
        try {
            assertCanRead(claimId);

            List<DocumentRow> rows = new List<DocumentRow>();

            // ---- Salesforce files (not yet moved by S3FileMigrationBatch) ----
            Set<Id> documentIds = new Set<Id>();
            for (ContentDocumentLink link : [
                    SELECT ContentDocumentId
                    FROM ContentDocumentLink
                    WHERE LinkedEntityId = :claimId]) {
                documentIds.add(link.ContentDocumentId);
            }
            if (!documentIds.isEmpty()) {
                for (ContentVersion version : [
                        SELECT Id, ContentDocumentId, Title, FileExtension,
                               Document_Tags__c, Description, CreatedDate, Original_File_Name__c
                        FROM ContentVersion
                        WHERE ContentDocumentId IN :documentIds
                        AND IsLatest = true]) {
                    if (version.FileExtension == NOTE_EXTENSION) {
                        continue; // Notes are not documents
                    }
                    DocumentRow row = new DocumentRow();
                    row.recordId = version.Id;
                    row.contentDocumentId = version.ContentDocumentId;
                    row.source = SOURCE_SALESFORCE;
                    row.fileName = version.Title;
                    row.fileType = version.FileExtension;
                    row.tags = splitTags(version.Document_Tags__c);
                    row.description = version.Description;
                    row.addedDate = version.CreatedDate;
                    row.originalFileName = version.Original_File_Name__c;
                    rows.add(row);
                }
            }

            // ---- S3 files ----
            List<String> relatedKeys = relatedToKeys(claimId);
            for (V2_AWS3__File__c s3File : [
                    SELECT Id, V2_AWS3__File_Name__c, V2_AWS3__File_Type__c,
                           Document_Tags__c, Document_Description__c, CreatedDate, Original_File_Name__c
                    FROM V2_AWS3__File__c
                    WHERE V2_AWS3__Related_To__c IN :relatedKeys]) {
                DocumentRow row = new DocumentRow();
                row.recordId = s3File.Id;
                row.source = SOURCE_S3;
                row.fileName = s3File.V2_AWS3__File_Name__c;
                row.fileType = s3File.V2_AWS3__File_Type__c;
                row.tags = splitTags(s3File.Document_Tags__c);
                row.description = s3File.Document_Description__c;
                row.addedDate = s3File.CreatedDate;
                row.originalFileName = s3File.Original_File_Name__c;
                rows.add(row);
            }

            rows.sort();

            Boolean claimEdit = hasAccess(claimId, true);
            DocumentsResult result = new DocumentsResult();
            result.canEdit = canEditTags() && claimEdit;
            result.canRename = canRenameDocuments() && claimEdit;
            result.documents = rows;
            return result;
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            logError('getClaimDocuments', e);
            throw fail(e.getMessage());
        }
    }

    /**
     * Edit tags/description on one document from claimDocumentList.
     * @param recordId ContentVersion Id (Salesforce file) or V2_AWS3__File__c Id (S3 file)
     */
    @AuraEnabled
    public static void updateDocumentTags(Id claimId, Id recordId,
                                          List<String> tags, String description) {
        try {
            assertCanEdit(claimId);
            String tagValue = validateTags(tags);
            String cleanDescription = cleanDescription(description);

            if (recordId == null) {
                throw fail(ERR_NOT_ON_CLAIM);
            }
            Schema.SObjectType recordType = recordId.getSObjectType();

            if (recordType == ContentVersion.SObjectType) {
                ContentVersion version = claimVersion(claimId, recordId);
                version.Document_Tags__c = tagValue;
                version.Description = cleanDescription;
                update version;

            } else if (recordType == V2_AWS3__File__c.SObjectType) {
                V2_AWS3__File__c s3File = claimS3File(claimId, recordId);
                s3File.Document_Tags__c = tagValue;
                s3File.Document_Description__c = cleanDescription;
                update s3File;

            } else {
                throw fail(ERR_NOT_ON_CLAIM);
            }
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            logError('updateDocumentTags', e);
            throw fail(e.getMessage());
        }
    }

    /**
     * MIB-99: rename one document from claimDocumentList.
     * Only files still in Salesforce (the latest ContentVersion Title). Files already in S3
     * are refused: the AWS Files component pairs S3 files with their records by name.
     * The extension is kept automatically, and the first name is saved in Original_File_Name__c.
     * @param newName the new name, with or without the extension
     * @return the saved name, as the list shows it
     */
    @AuraEnabled
    public static String renameDocument(Id claimId, Id recordId, String newName) {
        try {
            if (!canRenameDocuments()) {
                throw fail(ERR_NO_RENAME);
            }
            if (!hasAccess(claimId, true)) {
                throw fail(ERR_NO_CLAIM_ACCESS);
            }
            if (recordId == null) {
                throw fail(ERR_NOT_ON_CLAIM);
            }
            Schema.SObjectType recordType = recordId.getSObjectType();

            if (recordType == ContentVersion.SObjectType) {
                ContentVersion version = claimVersion(claimId, recordId);
                String baseName = cleanFileName(newName, version.FileExtension);
                // Salesforce shows the extension separately, so the Title has none
                if (baseName == version.Title) {
                    return version.Title;
                }
                if (String.isBlank(version.Original_File_Name__c)) {
                    version.Original_File_Name__c = withExtension(version.Title, version.FileExtension).left(NAME_MAX);
                }
                version.Title = baseName;
                update version;
                return version.Title;

            } else if (recordType == V2_AWS3__File__c.SObjectType) {
                // Files in S3 keep their name: the AWS Files component finds them by it
                claimS3File(claimId, recordId);
                throw fail(ERR_RENAME_S3);

            } else {
                throw fail(ERR_NOT_ON_CLAIM);
            }
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            logError('renameDocument', e);
            throw fail(e.getMessage());
        }
    }

    // =========================================================
    // HELPERS
    // =========================================================

    private static void assertCanRead(Id claimId) {
        if (!hasAccess(claimId, false)) {
            throw fail(ERR_NO_CLAIM_ACCESS);
        }
    }

    private static void assertCanEdit(Id claimId) {
        if (!canEditTags()) {
            throw fail(ERR_NO_PERMISSION);
        }
        if (!hasAccess(claimId, true)) {
            throw fail(ERR_NO_CLAIM_ACCESS);
        }
    }

    /**
     * Tests only: Claim access without inserting a Claim. Since 2026-12-03 QA's Claim trigger
     * can't run inside Apex tests, so these tests link files to another record and set the
     * access result here. Ignored outside tests.
     */
    @TestVisible private static Boolean testReadAccess;
    @TestVisible private static Boolean testEditAccess;

    /** Uses UserRecordAccess so Claim sharing (Private OWD) is respected. */
    @TestVisible
    private static Boolean hasAccess(Id claimId, Boolean needEdit) {
        if (Test.isRunningTest() && testReadAccess != null) {
            return claimId != null && (needEdit ? testEditAccess == true : testReadAccess);
        }
        if (claimId == null || claimId.getSObjectType() != Claim.SObjectType) {
            return false;
        }
        List<UserRecordAccess> access = [
            SELECT RecordId, HasReadAccess, HasEditAccess
            FROM UserRecordAccess
            WHERE UserId = :UserInfo.getUserId()
            AND RecordId = :claimId
            LIMIT 1
        ];
        if (access.isEmpty()) {
            return false;
        }
        return needEdit ? access[0].HasEditAccess : access[0].HasReadAccess;
    }

    /** The Salesforce file version, if it is still in Salesforce and linked to the Claim. */
    private static ContentVersion claimVersion(Id claimId, Id versionId) {
        List<ContentVersion> versions = [
            SELECT Id, ContentDocumentId, Title, FileExtension, Original_File_Name__c
            FROM ContentVersion
            WHERE Id = :versionId
            LIMIT 1
        ];
        if (versions.isEmpty()) {
            throw fail(ERR_FILE_MOVED);
        }
        if (linkedDocumentIds(claimId, new Set<Id>{ versions[0].ContentDocumentId }).isEmpty()) {
            throw fail(ERR_NOT_ON_CLAIM);
        }
        return versions[0];
    }

    /** The S3 File record, if it belongs to the Claim. */
    private static V2_AWS3__File__c claimS3File(Id claimId, Id s3FileId) {
        List<String> relatedKeys = relatedToKeys(claimId);
        List<V2_AWS3__File__c> s3Files = [
            SELECT Id, V2_AWS3__File_Name__c, V2_AWS3__File_Type__c, Original_File_Name__c
            FROM V2_AWS3__File__c
            WHERE Id = :s3FileId
            AND V2_AWS3__Related_To__c IN :relatedKeys
            LIMIT 1
        ];
        if (s3Files.isEmpty()) {
            throw fail(ERR_NOT_ON_CLAIM);
        }
        return s3Files[0];
    }

    /** Of the given documents, the ones linked to the Claim. */
    private static Set<Id> linkedDocumentIds(Id claimId, Set<Id> documentIds) {
        Set<Id> linked = new Set<Id>();
        for (ContentDocumentLink link : [
                SELECT ContentDocumentId
                FROM ContentDocumentLink
                WHERE LinkedEntityId = :claimId
                AND ContentDocumentId IN :documentIds]) {
            linked.add(link.ContentDocumentId);
        }
        return linked;
    }

    /**
     * MIB-99: checks a new file name and returns it without the extension.
     * Required; no characters that break the S3 move; 255 characters or fewer with the extension.
     */
    @TestVisible
    private static String cleanFileName(String newName, String extension) {
        String name = newName == null ? '' : newName.trim();
        if (String.isNotBlank(extension) && name.toLowerCase().endsWith('.' + extension.toLowerCase())) {
            name = name.left(name.length() - extension.length() - 1).trim();
        }
        if (String.isBlank(name)) {
            throw fail(ERR_NAME_REQUIRED);
        }
        if (BLOCKED_NAME_PATTERN.matcher(name).find()) {
            throw fail(ERR_NAME_BAD_CHARS);
        }
        if (withExtension(name, extension).length() > NAME_MAX) {
            throw fail(ERR_NAME_TOO_LONG);
        }
        return name;
    }

    /** Name plus ".extension", unless it already ends with it or there is no extension. */
    @TestVisible
    private static String withExtension(String name, String extension) {
        String value = name == null ? '' : name;
        if (String.isBlank(extension) || value.toLowerCase().endsWith('.' + extension.toLowerCase())) {
            return value;
        }
        return value + '.' + extension;
    }

    /**
     * S3FileMigrationBatch stores the Claim Id as text in V2_AWS3__Related_To__c
     * (18-character today). Match the 15-character form too, to be safe.
     */
    private static List<String> relatedToKeys(Id claimId) {
        String fullId = String.valueOf(claimId);
        return new List<String>{ fullId, fullId.left(15) };
    }

    /** Checks tags against the value set, removes duplicates, returns 'A;B;C'. */
    @TestVisible
    private static String validateTags(List<String> tags) {
        if (tags == null || tags.isEmpty()) {
            throw fail(ERR_NO_TAGS);
        }
        Set<String> allowed = new Set<String>();
        for (TagOption option : getTagOptions()) {
            allowed.add(option.value);
        }
        List<String> clean = new List<String>();
        List<String> invalid = new List<String>();
        for (String tag : tags) {
            if (String.isBlank(tag) || clean.contains(tag)) {
                continue;
            }
            if (allowed.contains(tag)) {
                clean.add(tag);
            } else {
                invalid.add(tag);
            }
        }
        if (!invalid.isEmpty()) {
            throw fail(ERR_BAD_TAG + String.join(invalid, ', '));
        }
        if (clean.isEmpty()) {
            throw fail(ERR_NO_TAGS);
        }
        return String.join(clean, ';');
    }

    private static String cleanDescription(String description) {
        if (String.isBlank(description)) {
            return null;
        }
        return description.trim().abbreviate(DESCRIPTION_MAX);
    }

    private static List<String> splitTags(String value) {
        return String.isBlank(value) ? new List<String>() : value.split(';');
    }

    private static AuraHandledException fail(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message); // so getMessage() returns it in tests and logs
        return e;
    }

    private static void logError(String method, Exception e) {
        QDX_Log.error('ClaimDocumentController.' + method + ': ' + e.getMessage()
            + ' Line Number: ' + e.getLineNumber());
        QDX_Log.publish();
    }
}