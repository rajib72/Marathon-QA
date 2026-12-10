/*******************************************************************************************
* @File Name          : S3FileMigrationBatch.cls
* @Author             : Abhishek Jain
* @Description        : This Batch Class used to Upload Files FRom salesforce to AmazonAWS3. 
And Creates V2_AWS3__File__c object record to display files in salesforce from AmazonAWS3.
* Change History:

* DATE         AUTHOR                      Change Description
----------    --------------------         ---------------------------------------------
05/09/2025     Abhishek jain               MRT-628 This Batch Class used to Upload Files FRom salesforce to AmazonAWS3. 
And Creates V2_AWS3__File__c object record to display files in salesforce from AmazonAWS3
11/04/2026     (developer)                 MRT3-46 Copy Document Tags and Description from the
                                           ContentVersion to the new V2_AWS3__File__c record
                                           before the Salesforce file is deleted.
12/07/2026     (developer)                 MIB-108 Rebuilt: skips Notes and files marked too
                                           large, moves one file per batch (heap fix from
                                           MIB-109), leaves files over the size limit in
                                           Salesforce, unique S3 key per file, Content-Type by
                                           extension, one upload per file with an S3 File
                                           record for every linked Claim/Contract, failures
                                           recorded on the file.
12/07/2026     (developer)                 MIB-99 Copy Original_File_Name__c (set when a
                                           Claim file is renamed) to the S3 File record.
12/09/2026     (developer)                 MIB-108 Optional list of Claims/Contracts to limit
                                           a run to (test runs in QA).
12/09/2026     (developer)                 MIB-108 S3 base URL read once per transaction
                                           (files linked to hundreds of records).
12/09/2026     (developer)                 MIB-108 S3 names follow the original pattern again
                                           (<object>/<record>/<name>.<ext>, stored name =
                                           name in S3) so the AWS Files component finds them;
                                           a number is added when the name is taken; one copy
                                           per linked record; files on more than 10 records
                                           stay in Salesforce (Too Many Records).
******************************************************************************************/
global class S3FileMigrationBatch implements Database.Batchable<sObject>, Database.AllowsCallouts, Schedulable {

    // MIB-108: one file per execute, so only one file's contents are in the heap
    public static final Integer BATCH_SIZE = 1;

    public static final String STATUS_TOO_LARGE = 'Too Large';
    public static final String STATUS_FAILED = 'Failed';
    public static final String STATUS_TOO_MANY_RECORDS = 'Too Many Records';

    // A file gets one copy in each linked record's folder (where the AWS Files component
    // looks), so a file on more records than this stays in Salesforce. Keeps each run within
    // Salesforce's 100 callouts per transaction.
    @TestVisible
    private static Integer maxRecordsPerFile = 10;

    // "Name.pdf", then "Name (2).pdf" ... "Name (5).pdf", then "Name (<file Id>).pdf"
    private static final Integer MAX_NAME_TRIES = 5;

    // S3 names used earlier in this transaction (S3 may not report them yet)
    private static Set<String> keysUsedThisRun = new Set<String>();

    // Default when the S3 File Migration Setting record is missing
    private static final Decimal DEFAULT_MAX_FILE_SIZE_MB = 10;

    // Longest V2_AWS3__File_URL__c / V2_AWS3__File_Name__c the S3 File record can hold
    private static final Integer MAX_TEXT_LENGTH = 255;

    private static final Set<String> LINKED_TYPES = new Set<String>{ 'InsurancePolicy', 'Claim' };

    @TestVisible
    private static Decimal maxFileSizeMbOverride;

    private static final Map<String, String> CONTENT_TYPES = new Map<String, String>{
        'pdf' => 'application/pdf',
        'jpg' => 'image/jpeg',
        'jpeg' => 'image/jpeg',
        'png' => 'image/png',
        'gif' => 'image/gif',
        'bmp' => 'image/bmp',
        'tif' => 'image/tiff',
        'tiff' => 'image/tiff',
        'heic' => 'image/heic',
        'webp' => 'image/webp',
        'mp4' => 'video/mp4',
        'mov' => 'video/quicktime',
        'avi' => 'video/x-msvideo',
        'mp3' => 'audio/mpeg',
        'wav' => 'audio/wav',
        'zip' => 'application/zip',
        'msg' => 'application/vnd.ms-outlook',
        'eml' => 'message/rfc822',
        'txt' => 'text/plain',
        'csv' => 'text/csv',
        'htm' => 'text/html',
        'html' => 'text/html',
        'xml' => 'application/xml',
        'doc' => 'application/msword',
        'docx' => 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
        'xls' => 'application/vnd.ms-excel',
        'xlsx' => 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        'ppt' => 'application/vnd.ms-powerpoint',
        'pptx' => 'application/vnd.openxmlformats-officedocument.presentationml.presentation'
    };

    // MIB-108: optional list of Claims/Contracts to limit a run to (for testing one or two
    // records in QA). Empty or null = every file, as the scheduled job does.
    private Set<Id> onlyRecordIds;

    public S3FileMigrationBatch() {}

    /**
     * Moves only the files on these Claims/Contracts. For a test run, from Execute Anonymous:
     *   Database.executeBatch(new S3FileMigrationBatch(new Set<Id>{ '<Claim Id>' }), 1);
     */
    public S3FileMigrationBatch(Set<Id> recordIds) {
        this.onlyRecordIds = recordIds;
    }

    // Files linked to a Claim or Contract, except Notes and files already marked Too Large
    // or Too Many Records
    global Database.QueryLocator start(Database.BatchableContext bc) {
        if (onlyRecordIds != null && !onlyRecordIds.isEmpty()) {
            Set<Id> recordIds = onlyRecordIds;
            return Database.getQueryLocator([
                SELECT
                ContentDocumentId,
                LinkedEntityId,
                LinkedEntity.Type,
                LinkedEntity.Name
                FROM ContentDocumentLink
                WHERE LinkedEntityId IN :recordIds
                AND LinkedEntity.Type IN ('InsurancePolicy', 'Claim')
                AND ContentDocument.FileType != 'SNOTE'
                AND ContentDocument.LatestPublishedVersion.S3_Migration_Status__c != :STATUS_TOO_LARGE
                AND ContentDocument.LatestPublishedVersion.S3_Migration_Status__c != :STATUS_TOO_MANY_RECORDS
                ORDER BY ContentDocument.LastModifiedDate
            ]);
        }
        return Database.getQueryLocator([
            SELECT
            ContentDocumentId,
            LinkedEntityId,
            LinkedEntity.Type,
            LinkedEntity.Name
            FROM ContentDocumentLink
            WHERE LinkedEntity.Type IN ('InsurancePolicy', 'Claim')
            AND ContentDocument.FileType != 'SNOTE'
            AND ContentDocument.LatestPublishedVersion.S3_Migration_Status__c != :STATUS_TOO_LARGE
            AND ContentDocument.LatestPublishedVersion.S3_Migration_Status__c != :STATUS_TOO_MANY_RECORDS
            ORDER BY ContentDocument.LastModifiedDate
        ]);
    }

    global void execute(Database.BatchableContext bc, List<ContentDocumentLink> scope) {
        // A file linked to several records appears once per link; handle each file once.
        // All uploads happen before any DML (Salesforce allows no callout after DML).
        List<FileResult> results = new List<FileResult>();
        Set<Id> seen = new Set<Id>();
        for (ContentDocumentLink link : scope) {
            if (seen.add(link.ContentDocumentId)) {
                FileResult result = uploadFile(link.ContentDocumentId);
                if (result != null) {
                    results.add(result);
                }
            }
        }
        for (FileResult result : results) {
            saveResult(result);
        }
        QDX_Log.publish();
    }

    global void finish(Database.BatchableContext bc) {}

    public void execute(SchedulableContext sc) {
        // A test may run only one batch chunk, so tests use a larger scope
        Database.executeBatch(new S3FileMigrationBatch(), Test.isRunningTest() ? 200 : BATCH_SIZE);
    }

    // ---------------------------------------------------------------------------------
    // One file
    // ---------------------------------------------------------------------------------

    @TestVisible
    private class FileResult {
        ContentVersion version;
        List<ContentDocumentLink> links = new List<ContentDocumentLink>();
        Map<String, String> keyByFolder = new Map<String, String>();  // folder -> S3 name
        String status;      // null = uploaded
        String error;
    }

    // Checks the file and uploads it. Does no DML.
    private FileResult uploadFile(Id contentDocumentId) {
        List<ContentVersion> versions = [
            SELECT Id, Title, FileExtension, FileType, ContentSize, ContentDocumentId,
                Description, Document_Tags__c, S3_Migration_Status__c, Original_File_Name__c
            FROM ContentVersion
            WHERE ContentDocumentId = :contentDocumentId AND IsLatest = true
            LIMIT 1
        ];
        // Already moved by an earlier link in this run, or deleted
        if (versions.isEmpty() || versions[0].FileType == 'SNOTE') {
            return null;
        }

        FileResult result = new FileResult();
        result.version = versions[0];
        for (ContentDocumentLink link : [
            SELECT ContentDocumentId, LinkedEntityId, LinkedEntity.Type, LinkedEntity.Name
            FROM ContentDocumentLink
            WHERE ContentDocumentId = :contentDocumentId
        ]) {
            if (LINKED_TYPES.contains(link.LinkedEntity.Type)) {
                result.links.add(link);
            }
        }
        if (result.links.isEmpty()) {
            return null;
        }

        // Too large to send: leave it in Salesforce and mark it, so later runs skip it
        Decimal maxBytes = maxFileSizeMb() * 1024 * 1024;
        if (result.version.ContentSize != null && result.version.ContentSize > maxBytes) {
            result.status = STATUS_TOO_LARGE;
            result.error = 'File is ' + (result.version.ContentSize / 1024 / 1024) + ' MB; the limit is ' + maxFileSizeMb() + ' MB.';
            return result;
        }

        // One copy per record folder: Claim/<claim number> or InsurancePolicy/<contract number>
        Set<String> folders = new Set<String>();
        for (ContentDocumentLink link : result.links) {
            folders.add(folderFor(link));
        }
        if (folders.size() > maxRecordsPerFile) {
            result.status = STATUS_TOO_MANY_RECORDS;
            result.error = 'File is on ' + folders.size() + ' Claims/Contracts; the limit is ' + maxRecordsPerFile + '.';
            return result;
        }

        try {
            // Only this one file's contents are loaded
            Blob body = [SELECT VersionData FROM ContentVersion WHERE Id = :result.version.Id].VersionData;
            String contentType = contentTypeFor(result.version.FileExtension);
            for (String folder : folders) {
                String key = freeKey(folder, result.version.Title, result.version.FileExtension, contentDocumentId);
                uploadToS3(key, body, contentType);
                keysUsedThisRun.add(key);
                result.keyByFolder.put(folder, key);
            }
        } catch (Exception e) {
            result.status = STATUS_FAILED;
            result.error = 'Upload failed: ' + e.getMessage();
        }
        return result;
    }

    // Saves the S3 File records and deletes the Salesforce file, or records why it stayed.
    private void saveResult(FileResult result) {
        String fileLabel = result.version.ContentDocumentId + ' (' + result.version.Title + ')';

        if (result.status == null) {
            List<V2_AWS3__File__c> s3Files = new List<V2_AWS3__File__c>();
            for (ContentDocumentLink link : result.links) {
                V2_AWS3__File__c awsFile = createAWSFileRecord(result.version, link.LinkedEntityId,
                    result.keyByFolder.get(folderFor(link)));
                //MRT3-46: carry the document tags and description over to the S3 file record
                copyDocumentDetails(result.version, awsFile);
                s3Files.add(awsFile);
            }
            Savepoint sp = Database.setSavepoint();
            try {
                // All or nothing: the Salesforce file is deleted only when every S3 File record saved
                insert s3Files;
            } catch (Exception e) {
                Database.rollback(sp);
                result.status = STATUS_FAILED;
                result.error = 'S3 File record not saved (file is in S3 at ' + String.join(result.keyByFolder.values(), ', ') + '): ' + e.getMessage();
            }
            if (result.status == null) {
                List<Database.DeleteResult> deleted = Database.delete(new List<Id>{ result.version.ContentDocumentId }, false);
                if (!deleted[0].isSuccess()) {
                    QDX_Log.error('S3 migration: file ' + fileLabel + ' moved to S3 but the Salesforce file was not deleted: '
                        + deleted[0].getErrors()[0].getMessage());
                }
                return;
            }
        }

        // Too large, too many records or failed: keep the Salesforce file and record why
        String linkedTo = '';
        for (ContentDocumentLink link : result.links) {
            linkedTo += (linkedTo == '' ? '' : ', ') + link.LinkedEntity.Type + ' ' + link.LinkedEntityId;
        }
        String message = result.error + ' Linked to: ' + linkedTo;
        try {
            update new ContentVersion(
                Id = result.version.Id,
                S3_Migration_Status__c = result.status,
                S3_Migration_Error__c = message.abbreviate(5000)
            );
        } catch (Exception e) {
            QDX_Log.error('S3 migration: could not save the status on file ' + fileLabel + ': ' + e.getMessage());
        }
        if (result.status == STATUS_FAILED) {
            QDX_Log.error('S3 migration failed for file ' + fileLabel + ': ' + message);
        }
    }

    // ---------------------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------------------

    @TestVisible
    private static Decimal maxFileSizeMb() {
        if (maxFileSizeMbOverride != null) {
            return maxFileSizeMbOverride;
        }
        S3_File_Migration_Setting__mdt setting = S3_File_Migration_Setting__mdt.getInstance('Default');
        return setting != null && setting.Max_File_Size_MB__c != null ? setting.Max_File_Size_MB__c : DEFAULT_MAX_FILE_SIZE_MB;
    }

    // Read once per transaction: each lookup is a query, and a file linked to hundreds of
    // records needs the URL once per S3 File record (MIB-108: QA hit "Too many SOQL queries")
    private static String cachedBaseUrl;

    @TestVisible
    private static String baseUrl() {
        if (cachedBaseUrl == null) {
            String url = QDX_Property.propValueForLabel('Marathon AWS3 URL');
            cachedBaseUrl = url == null ? '' : url;
        }
        return cachedBaseUrl;
    }

    // Folder in S3 for a linked record: <object>/<record name>, as the AWS Files component expects
    @TestVisible
    private static String folderFor(ContentDocumentLink link) {
        String recordName = String.isBlank(link.LinkedEntity.Name) ? 'unnamed' : link.LinkedEntity.Name;
        return link.LinkedEntity.Type + '/' + recordName.replace('/', '-');
    }

    // First free S3 name in the folder: "Name.ext", "Name (2).ext" ... then "Name (<file Id>).ext".
    // Free = not used earlier in this run and not already in S3.
    private String freeKey(String folder, String title, String extension, Id contentDocumentId) {
        for (Integer n = 1; n <= MAX_NAME_TRIES; n++) {
            String key = buildS3Key(folder, title, extension, n == 1 ? null : '(' + n + ')', baseUrl());
            if (!keysUsedThisRun.contains(key) && !existsInS3(key)) {
                return key;
            }
        }
        return buildS3Key(folder, title, extension, '(' + contentDocumentId + ')', baseUrl());
    }

    // S3 name (not URL-encoded): <folder>/<name>[ <suffix>].<extension>
    // Same name rule as the original job: extension, dots and # removed, / becomes -.
    // The name is shortened if needed so the full URL fits the S3 File record.
    @TestVisible
    private static String buildS3Key(String folder, String title, String extension, String suffix, String baseUrl) {
        String ext = cleanExtension(extension);
        String extPart = String.isBlank(ext) ? '' : '.' + ext;
        String suffixPart = String.isBlank(suffix) ? '' : ' ' + suffix;
        String name = cleanFileName(title, extension);
        Integer room = MAX_TEXT_LENGTH - (baseUrl == null ? 0 : baseUrl.length()) - 1
            - folder.length() - 1 - suffixPart.length() - extPart.length();
        if (room < 1) {
            name = 'file';
        } else if (name.length() > room) {
            name = name.left(room).trim();
        }
        return folder + '/' + name + suffixPart + extPart;
    }

    // Each part URL-encoded (space as %20) for the request; the slashes stay
    @TestVisible
    private static String encodeKey(String key) {
        List<String> parts = new List<String>();
        for (String part : key.split('/')) {
            parts.add(EncodingUtil.urlEncode(part, 'UTF-8').replace('+', '%20'));
        }
        return String.join(parts, '/');
    }

    // File name part of an S3 name: what the S3 File record stores as File Name
    @TestVisible
    private static String fileNameOf(String key) {
        return key.substringAfterLast('/');
    }

    // Original job's rule: a trailing ".<extension>" removed, then all dots and # removed and
    // / or \ turned into -
    @TestVisible
    private static String cleanFileName(String title, String extension) {
        String name = title == null ? '' : title.trim();
        if (String.isNotBlank(extension) && name.toLowerCase().endsWith('.' + extension.toLowerCase())) {
            name = name.left(name.length() - extension.length() - 1);
        }
        name = name.replace('.', '').replace('#', '').replace('/', '-').replace('\\', '-').normalizeSpace();
        return String.isBlank(name) ? 'file' : name;
    }

    private static String cleanExtension(String extension) {
        return extension == null ? '' : extension.replaceAll('[^A-Za-z0-9]', '').toLowerCase();
    }

    @TestVisible
    private static String contentTypeFor(String extension) {
        String type = CONTENT_TYPES.get(cleanExtension(extension));
        return type == null ? 'application/octet-stream' : type;
    }

    // S3 File record. File Name is the name in S3, which is how the AWS Files component pairs them.
    private V2_AWS3__File__c createAWSFileRecord(ContentVersion version, Id recordId, String s3Key) {
        V2_AWS3__File__c aws = new V2_AWS3__File__c();
        aws.V2_AWS3__File_Name__c = fileNameOf(s3Key);
        aws.V2_AWS3__File_Type__c = version.FileExtension;
        //getting AWS3 URL from QdxProperty metadata
        aws.V2_AWS3__File_URL__c = (baseUrl() + '/' + s3Key).left(MAX_TEXT_LENGTH);
        aws.V2_AWS3__File_Version__c = 0;
        aws.V2_AWS3__Related_To__c = recordId;
        aws.V2_AWS3__Package_Type__c = 'AwsS3';
        return aws;
    }

    //MRT3-46: copy Document Tags and Description from the Salesforce file to the S3 file record
    @TestVisible
    private static void copyDocumentDetails(ContentVersion version, V2_AWS3__File__c aws) {
        if (version == null || aws == null) {
            return;
        }
        aws.Document_Tags__c = version.Document_Tags__c;
        aws.Document_Description__c = version.Description;
        //MIB-99: name before the file was first renamed
        aws.Original_File_Name__c = version.Original_File_Name__c;
    }

    // True when S3 already has a file at this name (HEAD returns 200). 404, or 403 when the
    // credential can't list the bucket, both mean it isn't there.
    private Boolean existsInS3(String key) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint('callout:AmazonS3FileMigration/' + encodeKey(key)); // named credential
        req.setMethod('HEAD');
        req.setTimeout(20000);
        HttpResponse res = new Http().send(req);
        return res.getStatusCode() == 200;
    }

    //make a callout to AmazonAWS3 to upload file
    private void uploadToS3(String key, Blob fileBody, String contentType) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint('callout:AmazonS3FileMigration/' + encodeKey(key)); // named credential
        req.setMethod('PUT');
        req.setHeader('Content-Type', contentType);
        req.setBodyAsBlob(fileBody);
        req.setTimeout(120000);
        HttpResponse res = new Http().send(req);

        if (res.getStatusCode() != 200 && res.getStatusCode() != 201) {
            throw new CalloutException('S3 returned ' + res.getStatusCode() + ': ' + res.getBody().abbreviate(500));
        }
    }
}