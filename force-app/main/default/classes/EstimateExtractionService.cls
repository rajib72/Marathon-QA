/*******************************************************************************************
* @File Name          : EstimateExtractionService.cls
* @Description        : Reads a repair estimate (PDF or image) uploaded to a Claim and turns
*                       it into proposed Claim Items for the adjuster to review.
*                       - Sends the file to the Claude API (Anthropic) through the
*                         Anthropic_API Named Credential. The API key lives only in the
*                         External Credential principal (entered in Setup, never in code).
*                       - Gives Claude the Claim's coverage level details (category and
*                         component names, no customer data) so it can suggest the matching
*                         loss component for each line.
*                       - Coverage is decided here in Apex from Coverage_Level_Detail__c
*                         (Is_Covered__c, Max_Component_Coverage_Amt__c), not by Claude.
*                       - Nothing is written to ClaimItem here. Items are created only when
*                         the adjuster confirms them (EstimateExtractionController).
*                       - Home warranty Claims (contract record type Home_Warranty):
*                         lines with no parts/labor designation default to Detail Type
*                         "Flat Rate" (when the org has that value; otherwise "Other"), and
*                         the estimate's customer and job site addresses are compared with
*                         the contract holder's address and the contract's Residence Address
*                         (EstimateExtractionAddressCheck). A mismatch is an alert on the
*                         review; a missing address is a note in the warnings.
*
*                       Data handling
*                       - The file is sent inline (base64) to the Messages API only: no Files
*                         API and no Batch API, so the request stays inside the org's
*                         zero-data-retention arrangement with Anthropic.
*                       - Claude is told not to return names, phone numbers or emails, and no
*                         addresses except in the two address fields asked for on home Claims.
*                         Those addresses are compared in memory and never stored; only the
*                         outcome (and which parts differ) goes into the result. No contract
*                         or customer address is sent to Claude.
* Change History:
* DATE         AUTHOR                      Change Description
* ----------   --------------------        ---------------------------------------------
* 2026-11-23   (developer)                 MIB-93 Estimate line-item reading, initial version
* 2026-12-15   (developer)                 MIB-94 Home warranty: Flat Rate default, address check
******************************************************************************************/
public with sharing class EstimateExtractionService {

    public static final String STATUS_QUEUED = 'Queued';
    public static final String STATUS_READY = 'Ready for Review';
    public static final String STATUS_CREATED = 'Items Created';
    public static final String STATUS_DISMISSED = 'Dismissed';
    public static final String STATUS_FAILED = 'Failed';

    public static final String COVERED = 'Covered';
    public static final String NOT_COVERED = 'Not covered';
    public static final String NO_MATCH = 'No match';

    public static final String FLAT_RATE = 'Flat Rate';
    public static final String OTHER = 'Other';
    public static final String HOME_RECORD_TYPE = 'Home_Warranty';

    @TestVisible private static final String NAMED_CREDENTIAL = 'callout:Anthropic_API';
    @TestVisible private static final String API_VERSION = '2023-06-01';
    @TestVisible private static final String TOOL_NAME = 'record_estimate';
    @TestVisible private static final Integer CALLOUT_TIMEOUT_MS = 120000;
    @TestVisible private static final Integer MAX_ERROR = 5000;

    @TestVisible private static final Map<String, String> MEDIA_TYPES = new Map<String, String>{
        'pdf' => 'application/pdf',
        'png' => 'image/png',
        'jpg' => 'image/jpeg',
        'jpeg' => 'image/jpeg',
        'gif' => 'image/gif',
        'webp' => 'image/webp'
    };

    /** Line types Claude may return on any Claim. */
    @TestVisible private static final List<String> BASE_TYPES = new List<String>{
        'Part', 'Labor', 'Sublet', 'Towing', 'Rental', 'Inspection', 'Other'
    };

    /** Every Detail Type a reviewed line may be created with (Flat Rate only where the org has it). */
    public static final Set<String> DETAIL_TYPES = new Set<String>{
        'Part', 'Labor', 'Sublet', 'Towing', 'Rental', 'Inspection', 'Other', 'Flat Rate'
    };

    @TestVisible
    private static final String MSG_FLAT_RATE_MISSING = 'Flat Rate is not a Detail Type in this org yet, so lines read as '
        + 'Flat Rate were set to Other. Change them before creating the Claim Items if needed.';

    public class ExtractionException extends Exception {}

    // =========================================================
    // SETTINGS (Estimate_Extraction_Setting__mdt, record "Default")
    // =========================================================
    public class Settings {
        public Boolean enabled = false;
        public String model = 'claude-sonnet-4-6';
        public Integer maxOutputTokens = 8000;
        public Decimal maxFileSizeMb = 4;
        public String triggerTag = 'Estimate';
    }

    @TestVisible private static Settings cachedSettings;

    public static Settings getSettings() {
        if (cachedSettings != null) {
            return cachedSettings;
        }
        Settings s = new Settings();
        Estimate_Extraction_Setting__mdt record = Estimate_Extraction_Setting__mdt.getInstance('Default');
        if (record != null) {
            s.enabled = record.Enabled__c;
            if (String.isNotBlank(record.Model__c)) { s.model = record.Model__c; }
            if (record.Max_Output_Tokens__c != null) { s.maxOutputTokens = record.Max_Output_Tokens__c.intValue(); }
            if (record.Max_File_Size_MB__c != null) { s.maxFileSizeMb = record.Max_File_Size_MB__c; }
            if (String.isNotBlank(record.Trigger_Tag__c)) { s.triggerTag = record.Trigger_Tag__c; }
        }
        cachedSettings = s;
        return s;
    }

    // =========================================================
    // DETAIL TYPES
    // =========================================================

    @TestVisible private static Boolean cachedFlatRate;

    /** True when ClaimItem.Detail_Type__c has an active "Flat Rate" value in this org. */
    public static Boolean flatRateAvailable() {
        if (cachedFlatRate == null) {
            cachedFlatRate = false;
            for (Schema.PicklistEntry e : ClaimItem.Detail_Type__c.getDescribe().getPicklistValues()) {
                if (e.isActive() && e.getValue() == FLAT_RATE) {
                    cachedFlatRate = true;
                }
            }
        }
        return cachedFlatRate;
    }

    /** Types offered in the review's Type list. */
    public static List<String> detailTypeOptions() {
        List<String> types = new List<String>(BASE_TYPES);
        if (flatRateAvailable()) {
            types.add(FLAT_RATE);
        }
        return types;
    }

    /**
     * Detail Type for a line Claude read.
     * Home Claims: Flat Rate is the default when the line has no recognised type.
     * Flat Rate becomes Other where the org has no Flat Rate value.
     */
    @TestVisible
    private static String detailTypeFor(String lineType, Boolean isHome) {
        String type = DETAIL_TYPES.contains(lineType) ? lineType : (isHome ? FLAT_RATE : OTHER);
        if (type == FLAT_RATE && !flatRateAvailable()) {
            type = OTHER;
        }
        return type;
    }

    // =========================================================
    // RESULT SHAPE (stored as JSON in Estimate_Extraction__c.Result__c)
    // =========================================================
    public class Result {
        @AuraEnabled public String documentKind;
        @AuraEnabled public String shopName;
        @AuraEnabled public String estimateNumber;
        @AuraEnabled public String estimateDate;
        @AuraEnabled public Decimal mileage;
        @AuraEnabled public String vinLast8;
        @AuraEnabled public Decimal partsTotal;
        @AuraEnabled public Decimal laborTotal;
        @AuraEnabled public Decimal otherTotal;
        @AuraEnabled public Decimal taxTotal;
        @AuraEnabled public Decimal grandTotal;
        @AuraEnabled public Decimal linesTotal;      // computed: sum of line totals
        @AuraEnabled public Boolean totalsMatch;     // computed: lines + tax = grand total (within 1.00)
        @AuraEnabled public Id coverageLevelId;
        @AuraEnabled public String coverageLevelName;
        @AuraEnabled public Boolean isHomeWarranty = false;
        @AuraEnabled public List<String> detailTypes = new List<String>();   // review Type list
        @AuraEnabled public List<String> addressAlerts = new List<String>(); // home: address mismatches
        @AuraEnabled public List<String> warnings = new List<String>();
        @AuraEnabled public List<String> ignoredContent = new List<String>();
        @AuraEnabled public List<Line> lines = new List<Line>();
    }

    public class Line {
        @AuraEnabled public String key;              // stable id for the review table
        @AuraEnabled public Boolean include = true;
        @AuraEnabled public Integer jobNumber;       // job number on the Claim (1-10)
        @AuraEnabled public String jobTitle;
        @AuraEnabled public String detailType;       // ClaimItem.Detail_Type__c value
        @AuraEnabled public String description;
        @AuraEnabled public String partNumber;
        @AuraEnabled public Decimal quantity;
        @AuraEnabled public Decimal unitPrice;
        @AuraEnabled public Decimal lineTotal;
        @AuraEnabled public String matchConfidence;  // high / medium / low / none
        @AuraEnabled public String notes;
        @AuraEnabled public Id coverageLevelDetailId;
        @AuraEnabled public Id lossComponentId;
        @AuraEnabled public String componentLabel;
        @AuraEnabled public String coverageStatus;   // Covered / Not covered / No match
        @AuraEnabled public Decimal maxCoverageAmount;
        @AuraEnabled public String limitApplication;
    }

    /** One coverage level detail, as given to Claude (index) and used for the coverage check. */
    public class CoverageOption {
        public Integer index;
        public Id detailId;
        public Id lossComponentId;
        public String category;
        public String component;
        public Boolean covered;
        public Decimal maxAmount;
        public String limitApplication;
        public String label() {
            return category + ' -- ' + (String.isBlank(component) ? '(whole category)' : component);
        }
    }

    // =========================================================
    // MAIN ENTRY (called from EstimateExtractionJob)
    // =========================================================

    /** Reads one extraction record's file and stores the proposed lines on it. */
    public static void run(Id extractionId) {
        // If this run is stopped by a limit Apex can't catch (for example memory on a large
        // file), EstimateExtractionFinalizer marks the record Failed so it doesn't stay Queued.
        Estimate_Extraction__c ex = [
            SELECT Id, Claim__c, Content_Document_Id__c, File_Name__c, Status__c
            FROM Estimate_Extraction__c WHERE Id = :extractionId
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        // No DML before the callout (Salesforce blocks callouts after uncommitted work).
        // The record stays "Queued" while the file is read; the panel shows it as "Reading".
        Long started = System.currentTimeMillis();

        try {
            Settings settings = getSettings();
            if (!settings.enabled) {
                throw new ExtractionException('Estimate reading is turned off (Estimate Extraction Setting "Default").');
            }

            ContentVersion version = loadFile(ex.Content_Document_Id__c, settings);
            String mediaType = MEDIA_TYPES.get(version.FileExtension == null ? '' : version.FileExtension.toLowerCase());
            if (mediaType == null) {
                throw new ExtractionException('Only PDF and image files (png, jpg, gif, webp) can be read. This file is "'
                    + version.FileExtension + '".');
            }

            Claim claimRecord = loadClaim(ex.Claim__c);
            Boolean isHome = isHomeWarranty(claimRecord);
            Id coverageLevelId = coverageLevelFor(claimRecord);
            List<CoverageOption> options = loadCoverageOptions(coverageLevelId);

            // Keep as few copies of the file in memory as possible (Apex heap is 12 MB here):
            // encode, drop the original, then build the request around the encoded text once.
            String fileData = EncodingUtil.base64Encode(version.VersionData);
            version = null;
            String body = buildRequestBody(settings, fileData, mediaType, options, isHome);
            fileData = null;
            ex.Heap_Used_MB__c = (Decimal.valueOf(Limits.getHeapSize()) / (1024 * 1024)).setScale(1);

            HttpResponse response = callClaude(body);
            body = null;

            Map<String, Object> parsed = (Map<String, Object>) JSON.deserializeUntyped(response.getBody());
            Map<String, Object> toolInput = toolInput(parsed);
            Result result = toResult(toolInput, options, nextJobNumber(ex.Claim__c), isHome);
            result.coverageLevelId = coverageLevelId;
            result.coverageLevelName = coverageLevelId == null ? null : claimCoverageName(claimRecord);
            if (coverageLevelId == null) {
                result.warnings.add('This Claim\'s contract has no coverage level, so coverage could not be checked.');
            }
            if (isHome) {
                checkAddresses(result, toolInput, claimRecord);
            }
            toolInput = null; // the estimate's addresses are not kept

            Map<String, Object> usage = (Map<String, Object>) parsed.get('usage');
            ex.Status__c = STATUS_READY;
            ex.Result__c = JSON.serialize(result);
            ex.Error_Message__c = null;
            ex.Model__c = settings.model;
            if (usage != null) {
                ex.Input_Tokens__c = toDecimal(usage.get('input_tokens'));
                ex.Output_Tokens__c = toDecimal(usage.get('output_tokens'));
            }
        } catch (Exception e) {
            ex.Status__c = STATUS_FAILED;
            ex.Error_Message__c = String.valueOf(e.getMessage()).abbreviate(MAX_ERROR);
            QDX_Log.error('EstimateExtractionService.run ' + extractionId + ': ' + e.getMessage()
                + ' Line Number: ' + e.getLineNumber());
            QDX_Log.publish();
        }
        ex.Processing_Seconds__c = (System.currentTimeMillis() - started) / 1000;
        update as system ex;
    }

    // =========================================================
    // DATA LOADING
    // =========================================================

    @TestVisible
    private static ContentVersion loadFile(String contentDocumentId, Settings settings) {
        List<ContentVersion> meta = [
            SELECT Id, ContentSize, FileExtension
            FROM ContentVersion
            WHERE ContentDocumentId = :contentDocumentId AND IsLatest = true
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        if (meta.isEmpty()) {
            throw new ExtractionException('The file is no longer in Salesforce (it may already have moved to S3).');
        }
        Decimal sizeMb = sizeInMb(meta[0].ContentSize);
        if (sizeMb > settings.maxFileSizeMb) {
            throw new ExtractionException(tooLargeMessage(sizeMb, settings));
        }
        return [
            SELECT Id, VersionData, FileExtension
            FROM ContentVersion
            WHERE Id = :meta[0].Id
            WITH SYSTEM_MODE
            LIMIT 1
        ];
    }

    private static Claim loadClaim(Id claimId) {
        return [
            SELECT Id, PolicyNumberId, PolicyNumber.Coverage_Level__c, PolicyNumber.Coverage_Level__r.Name,
                   Contract_s_Coverage_Level__c, Contract_s_Coverage_Level__r.Name,
                   PolicyNumber.RecordType.DeveloperName,
                   PolicyNumber.Address_1__c, PolicyNumber.Address_2__c, PolicyNumber.City__c,
                   PolicyNumber.State__c, PolicyNumber.Postal_Code__c,
                   PolicyNumber.NameInsured.BillingStreet, PolicyNumber.NameInsured.BillingCity,
                   PolicyNumber.NameInsured.BillingState, PolicyNumber.NameInsured.BillingPostalCode
            FROM Claim WHERE Id = :claimId
            WITH SYSTEM_MODE
            LIMIT 1
        ];
    }

    /** True when the Claim's contract is a Home Warranty contract. */
    @TestVisible
    private static Boolean isHomeWarranty(Claim c) {
        return c != null && c.PolicyNumber != null && c.PolicyNumber.RecordType != null
            && c.PolicyNumber.RecordType.DeveloperName == HOME_RECORD_TYPE;
    }

    /** The contract's coverage level; falls back to the Claim's own copy of it. */
    @TestVisible
    private static Id coverageLevelFor(Claim c) {
        if (c.PolicyNumber != null && c.PolicyNumber.Coverage_Level__c != null) {
            return c.PolicyNumber.Coverage_Level__c;
        }
        return c.Contract_s_Coverage_Level__c;
    }

    private static String claimCoverageName(Claim c) {
        if (c.PolicyNumber != null && c.PolicyNumber.Coverage_Level__r != null) {
            return c.PolicyNumber.Coverage_Level__r.Name;
        }
        return c.Contract_s_Coverage_Level__r == null ? null : c.Contract_s_Coverage_Level__r.Name;
    }

    public static List<CoverageOption> loadCoverageOptions(Id coverageLevelId) {
        List<CoverageOption> options = new List<CoverageOption>();
        if (coverageLevelId == null) {
            return options;
        }
        Integer i = 0;
        for (Coverage_Level_Detail__c d : [
                SELECT Id, Loss_Component__c, Loss_Component__r.Name, Loss_Category__c,
                       Loss_Category_lu__r.Name, Is_Covered__c, Max_Component_Coverage_Amt__c,
                       Limit_Application__c
                FROM Coverage_Level_Detail__c
                WHERE Coverage_Level__c = :coverageLevelId
                WITH SYSTEM_MODE
                ORDER BY Loss_Category__c, Loss_Component__r.Name
                LIMIT 3000]) {
            CoverageOption o = new CoverageOption();
            o.index = i++;
            o.detailId = d.Id;
            o.lossComponentId = d.Loss_Component__c;
            o.category = String.isNotBlank(d.Loss_Category__c) ? d.Loss_Category__c
                : (d.Loss_Category_lu__r == null ? '' : d.Loss_Category_lu__r.Name);
            o.component = d.Loss_Component__r == null ? null : d.Loss_Component__r.Name;
            o.covered = d.Is_Covered__c == true;
            o.maxAmount = d.Max_Component_Coverage_Amt__c;
            o.limitApplication = d.Limit_Application__c;
            options.add(o);
        }
        return options;
    }

    /** Next free job number on the Claim, so new lines don't mix with existing jobs. */
    @TestVisible
    private static Integer nextJobNumber(Id claimId) {
        Integer highest = 0;
        for (ClaimItem item : [
                SELECT Job_Number__c FROM ClaimItem
                WHERE ClaimId = :claimId AND Job_Number__c != null
                WITH SYSTEM_MODE]) {
            if (item.Job_Number__c.isNumeric()) {
                highest = Math.max(highest, Integer.valueOf(item.Job_Number__c));
            }
        }
        return highest + 1;
    }

    // =========================================================
    // CLAUDE REQUEST
    // =========================================================

    @TestVisible private static final String FILE_PLACEHOLDER = '__ESTIMATE_FILE_BASE64__';

    @TestVisible
    private static String buildRequestBody(Settings settings, String base64Data, String mediaType,
                                           List<CoverageOption> options) {
        return buildRequestBody(settings, base64Data, mediaType, options, false);
    }

    /**
     * @param base64Data the file, already base64-encoded. It is placed into the JSON with one
     *        String.join so the request needs only one more copy of it in memory.
     * @param isHome     home warranty Claim: adds Flat Rate and the two address fields.
     */
    @TestVisible
    private static String buildRequestBody(Settings settings, String base64Data, String mediaType,
                                           List<CoverageOption> options, Boolean isHome) {
        Map<String, Object> fileBlock = new Map<String, Object>{
            'type' => mediaType == 'application/pdf' ? 'document' : 'image',
            'source' => new Map<String, Object>{
                'type' => 'base64',
                'media_type' => mediaType,
                'data' => FILE_PLACEHOLDER
            }
        };

        List<String> optionLines = new List<String>();
        for (CoverageOption o : options) {
            optionLines.add(o.index + '|' + o.category + '|' + (o.component == null ? '(whole category)' : o.component));
        }
        String componentText = options.isEmpty()
            ? 'No coverage components are available for this claim. Set component_index to null on every line.'
            : 'Coverage components for this claim (index|category|component):\n' + String.join(optionLines, '\n');

        Map<String, Object> textBlock = new Map<String, Object>{
            'type' => 'text',
            'text' => (isHome ? HOME_INSTRUCTIONS + '\n\n' : '') + componentText
                + '\n\nRead the attached repair estimate and call ' + TOOL_NAME + '.'
        };

        Map<String, Object> request = new Map<String, Object>{
            'model' => settings.model,
            'max_tokens' => settings.maxOutputTokens,
            'system' => SYSTEM_PROMPT,
            'tools' => new List<Object>{ toolDefinition(isHome) },
            'tool_choice' => new Map<String, Object>{ 'type' => 'tool', 'name' => TOOL_NAME },
            'messages' => new List<Object>{
                new Map<String, Object>{
                    'role' => 'user',
                    'content' => new List<Object>{ fileBlock, textBlock }
                }
            }
        };
        String shell = JSON.serialize(request);
        Integer at = shell.indexOf(FILE_PLACEHOLDER);
        return String.join(new List<String>{
            shell.left(at), base64Data, shell.substring(at + FILE_PLACEHOLDER.length())
        }, '');
    }

    @TestVisible
    private static final String SYSTEM_PROMPT = String.join(new List<String>{
        'You read repair estimates for a warranty claims adjuster at a vehicle service contract and home warranty administrator.',
        'Estimates come in many formats: shop system printouts, dealer parts quotes, emails, scans and phone photos.',
        'Extract every billable line of the CURRENT estimate exactly as written. Never invent or "correct" a number.',
        'Rules:',
        '- If the file holds several documents (for example older invoices or maintenance records), extract only the current estimate or repair order and list the others in ignored_content.',
        '- Group lines into jobs: one job per repair (for example "Transmission" and "A/C condenser"). Use the shop\'s own job sections when it has them.',
        '- line_type: Part, Labor, Sublet, Towing, Rental, Inspection or Other (and Flat Rate when the tool offers it). Diagnosis and testing are Labor. Shop supplies, hazmat, disposal and fees are Other.',
        '- Labor: quantity = hours and unit_price = hourly rate when shown; for flat-priced labor use quantity 1 and unit_price = the amount.',
        '- line_total is the amount printed for the line. If the shop shows no amount (n/c, no charge), use 0.',
        '- Do not add tax as a line; put it in tax_total.',
        '- For each line choose the best matching coverage component by index. Labor, fluids, gaskets and small parts for a repair use the component of the main failed part in that job unless a more specific component fits. Use null when nothing fits, and say why in notes.',
        '- match_confidence: high when the component is clearly the part named, medium when it is the likely system, low when it is a guess, none when null.',
        '- Add a warning when: the document is a final invoice or paid receipt rather than an estimate, numbers are hard to read, lines do not add up to the totals, the estimate mentions a deductible, prior authorization or a customer-paid amount, or parts look used or rebuilt.',
        '- Do not return any person\'s name, phone number or email address anywhere in your answer. Do not return any address, except in the customer_address and job_site_address fields when the tool has them (never in notes, warnings or descriptions). Shop name is allowed.',
        '- Dates as YYYY-MM-DD.'
    }, '\n');

    /** Extra instructions for estimates on home warranty Claims. */
    @TestVisible
    private static final String HOME_INSTRUCTIONS = String.join(new List<String>{
        'This claim is on a HOME WARRANTY contract (home systems and appliances, not a vehicle).',
        '- line_type on this estimate: use Part only when the estimate itself shows the line as a part or material (a parts or materials section or column, a part number, or the word part or material on the line). Use Labor only when the estimate itself shows the line as labor (a labor section or column, hours, or the word labor on the line).',
        '- When a repair or replacement is priced as one amount with no parts or labor designation (for example "Replace 50 gal water heater 1,450.00"), use Flat Rate. Do not split a Flat Rate line into parts and labor yourself.',
        '- Fees that are not repair work (permits, disposal, haul-away, trip or service call charges not marked as labor) stay Other.',
        '- Fill customer_address with the customer, homeowner or bill-to address and job_site_address with the service, job, work or install location, exactly as printed. Use null for an address the estimate does not show. Do not copy one address into the other unless the estimate says they are the same.'
    }, '\n');

    @TestVisible
    private static Map<String, Object> toolDefinition() {
        return toolDefinition(false);
    }

    @TestVisible
    private static Map<String, Object> toolDefinition(Boolean isHome) {
        Map<String, Object> num = new Map<String, Object>{ 'type' => new List<String>{ 'number', 'null' } };
        Map<String, Object> str = new Map<String, Object>{ 'type' => new List<String>{ 'string', 'null' } };

        List<String> lineTypes = new List<String>(BASE_TYPES);
        if (isHome) {
            lineTypes.add(FLAT_RATE);
        }
        Map<String, Object> line = new Map<String, Object>{
            'type' => 'object',
            'properties' => new Map<String, Object>{
                'line_type' => new Map<String, Object>{ 'type' => 'string', 'enum' => lineTypes },
                'description' => new Map<String, Object>{ 'type' => 'string' },
                'part_number' => str,
                'quantity' => num,
                'unit_price' => num,
                'line_total' => num,
                'component_index' => new Map<String, Object>{ 'type' => new List<String>{ 'integer', 'null' } },
                'match_confidence' => new Map<String, Object>{ 'type' => 'string',
                    'enum' => new List<String>{ 'high', 'medium', 'low', 'none' } },
                'notes' => str
            },
            'required' => new List<String>{ 'line_type', 'description', 'quantity', 'unit_price', 'line_total',
                'component_index', 'match_confidence' }
        };
        Map<String, Object> job = new Map<String, Object>{
            'type' => 'object',
            'properties' => new Map<String, Object>{
                'title' => new Map<String, Object>{ 'type' => 'string' },
                'lines' => new Map<String, Object>{ 'type' => 'array', 'items' => line }
            },
            'required' => new List<String>{ 'title', 'lines' }
        };
        Map<String, Object> properties = new Map<String, Object>{
            'document_kind' => new Map<String, Object>{ 'type' => 'string',
                'enum' => new List<String>{ 'estimate', 'repair_order', 'final_invoice', 'parts_quote', 'email_quote', 'other' } },
            'shop_name' => str,
            'estimate_number' => str,
            'estimate_date' => str,
            'mileage' => num,
            'vin_last8' => str,
            'jobs' => new Map<String, Object>{ 'type' => 'array', 'items' => job },
            'parts_total' => num,
            'labor_total' => num,
            'other_total' => num,
            'tax_total' => num,
            'grand_total' => num,
            'ignored_content' => new Map<String, Object>{ 'type' => 'array', 'items' => new Map<String, Object>{ 'type' => 'string' } },
            'warnings' => new Map<String, Object>{ 'type' => 'array', 'items' => new Map<String, Object>{ 'type' => 'string' } }
        };
        if (isHome) {
            Map<String, Object> address = new Map<String, Object>{
                'type' => new List<String>{ 'object', 'null' },
                'properties' => new Map<String, Object>{
                    'street' => str,
                    'unit' => str,
                    'city' => str,
                    'state' => str,
                    'postal_code' => str
                }
            };
            properties.put('customer_address', address);
            properties.put('job_site_address', address);
        }
        return new Map<String, Object>{
            'name' => TOOL_NAME,
            'description' => 'Record the line items and totals read from one repair estimate.',
            'input_schema' => new Map<String, Object>{
                'type' => 'object',
                'properties' => properties,
                'required' => new List<String>{ 'document_kind', 'jobs', 'grand_total', 'warnings' }
            }
        };
    }

    @TestVisible
    private static HttpResponse callClaude(String body) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint(NAMED_CREDENTIAL + '/v1/messages');
        req.setMethod('POST');
        req.setTimeout(CALLOUT_TIMEOUT_MS);
        req.setHeader('content-type', 'application/json');
        req.setHeader('anthropic-version', API_VERSION);
        req.setBody(body);
        HttpResponse res = new Http().send(req);
        if (res.getStatusCode() != 200) {
            throw new ExtractionException(apiErrorMessage(res));
        }
        return res;
    }

    @TestVisible
    private static String apiErrorMessage(HttpResponse res) {
        String detail = '';
        try {
            Map<String, Object> err = (Map<String, Object>) ((Map<String, Object>) JSON.deserializeUntyped(res.getBody())).get('error');
            detail = err == null ? '' : String.valueOf(err.get('message'));
        } catch (Exception ignore) {
            detail = String.valueOf(res.getBody()).abbreviate(300);
        }
        Integer code = res.getStatusCode();
        String advice = code == 401 ? ' Check the API key on the Anthropic API external credential.'
            : code == 429 || code == 529 ? ' The service is busy; try again in a minute.'
            : code == 413 ? ' The file is too large.' : '';
        return 'Claude API error ' + code + ': ' + detail + advice;
    }

    @TestVisible
    private static Map<String, Object> toolInput(Map<String, Object> response) {
        for (Object block : (List<Object>) response.get('content')) {
            Map<String, Object> b = (Map<String, Object>) block;
            if (String.valueOf(b.get('type')) == 'tool_use' && String.valueOf(b.get('name')) == TOOL_NAME) {
                return (Map<String, Object>) b.get('input');
            }
        }
        String stop = String.valueOf(response.get('stop_reason'));
        throw new ExtractionException('Claude did not return the estimate lines (stop reason: ' + stop + ').'
            + (stop == 'max_tokens' ? ' The estimate is very long; raise Max Output Tokens in the setting.' : ''));
    }

    // =========================================================
    // RESULT BUILDING + COVERAGE CHECK
    // =========================================================

    @TestVisible
    private static Result toResult(Map<String, Object> input, List<CoverageOption> options, Integer firstJobNumber) {
        return toResult(input, options, firstJobNumber, false);
    }

    @TestVisible
    private static Result toResult(Map<String, Object> input, List<CoverageOption> options, Integer firstJobNumber,
                                   Boolean isHome) {
        Result r = new Result();
        r.isHomeWarranty = isHome;
        r.detailTypes = detailTypeOptions();
        r.documentKind = (String) input.get('document_kind');
        r.shopName = (String) input.get('shop_name');
        r.estimateNumber = (String) input.get('estimate_number');
        r.estimateDate = (String) input.get('estimate_date');
        r.mileage = toDecimal(input.get('mileage'));
        r.vinLast8 = (String) input.get('vin_last8');
        r.partsTotal = toDecimal(input.get('parts_total'));
        r.laborTotal = toDecimal(input.get('labor_total'));
        r.otherTotal = toDecimal(input.get('other_total'));
        r.taxTotal = toDecimal(input.get('tax_total'));
        r.grandTotal = toDecimal(input.get('grand_total'));
        r.warnings.addAll(toStrings(input.get('warnings')));
        r.ignoredContent.addAll(toStrings(input.get('ignored_content')));

        Map<Integer, CoverageOption> byIndex = new Map<Integer, CoverageOption>();
        for (CoverageOption o : options) {
            byIndex.put(o.index, o);
        }

        Decimal sum = 0;
        Integer jobNumber = firstJobNumber;
        Integer lineNo = 0;
        Boolean flatRateDowngraded = false;
        List<Object> jobs = input.get('jobs') == null ? new List<Object>() : (List<Object>) input.get('jobs');
        for (Object jobObj : jobs) {
            Map<String, Object> job = (Map<String, Object>) jobObj;
            List<Object> lines = job.get('lines') == null ? new List<Object>() : (List<Object>) job.get('lines');
            for (Object lineObj : lines) {
                Map<String, Object> l = (Map<String, Object>) lineObj;
                Line line = new Line();
                line.key = 'L' + (lineNo++);
                line.jobNumber = Math.min(jobNumber, 10);
                line.jobTitle = (String) job.get('title');
                String type = (String) l.get('line_type');
                line.detailType = detailTypeFor(type, isHome);
                if (line.detailType == OTHER && (type == FLAT_RATE || (isHome && !DETAIL_TYPES.contains(type)))) {
                    flatRateDowngraded = true;
                }
                line.description = String.valueOf(l.get('description')).abbreviate(255);
                line.partNumber = l.get('part_number') == null ? null : String.valueOf(l.get('part_number')).abbreviate(255);
                line.quantity = toDecimal(l.get('quantity'));
                line.unitPrice = toDecimal(l.get('unit_price'));
                line.lineTotal = toDecimal(l.get('line_total'));
                if (line.lineTotal == null && line.quantity != null && line.unitPrice != null) {
                    line.lineTotal = (line.quantity * line.unitPrice).setScale(2);
                }
                line.matchConfidence = (String) l.get('match_confidence');
                line.notes = (String) l.get('notes');
                Object idx = l.get('component_index');
                applyCoverage(line, idx == null ? null : byIndex.get(Integer.valueOf(idx)));
                if (line.lineTotal != null) {
                    sum += line.lineTotal;
                }
                r.lines.add(line);
            }
            jobNumber++;
        }
        if (jobNumber - 1 > 10) {
            r.warnings.add('This estimate has more jobs than the Claim\'s 10 job numbers; extra jobs were put on job 10. Check the job numbers.');
        }
        if (flatRateDowngraded) {
            r.warnings.add(MSG_FLAT_RATE_MISSING);
        }

        r.linesTotal = sum.setScale(2);
        Decimal tax = r.taxTotal == null ? 0 : r.taxTotal;
        r.totalsMatch = r.grandTotal != null && Math.abs(r.linesTotal + tax - r.grandTotal) <= 1;
        if (r.grandTotal != null && !r.totalsMatch) {
            r.warnings.add('The lines add up to ' + r.linesTotal + ' plus tax ' + tax + ', but the estimate total is '
                + r.grandTotal + '. Check for missed or misread lines.');
        }
        return r;
    }

    /** Sets the component and coverage status on a line from one coverage level detail. */
    public static void applyCoverage(Line line, CoverageOption o) {
        if (o == null) {
            line.coverageLevelDetailId = null;
            line.lossComponentId = null;
            line.componentLabel = null;
            line.coverageStatus = NO_MATCH;
            line.maxCoverageAmount = null;
            line.limitApplication = null;
            return;
        }
        line.coverageLevelDetailId = o.detailId;
        line.lossComponentId = o.lossComponentId;
        line.componentLabel = o.label();
        line.coverageStatus = o.covered ? COVERED : NOT_COVERED;
        // 0 or blank means no component limit (how Coverage Level Details are set up today)
        line.maxCoverageAmount = o.maxAmount == null || o.maxAmount <= 0 ? null : o.maxAmount;
        line.limitApplication = o.limitApplication;
    }

    // =========================================================
    // ADDRESS CHECK (home warranty Claims)
    // =========================================================

    @TestVisible
    private static final String LABEL_CUSTOMER = 'customer address';
    @TestVisible
    private static final String LABEL_JOB_SITE = 'job site address';

    /**
     * Compares the estimate's customer address with the contract holder's address and its job
     * site address with the contract's Residence Address. Mismatches go to addressAlerts; a
     * missing or incomplete address is a note at the top of the warnings. Only the outcome is
     * kept, never the addresses.
     */
    @TestVisible
    private static void checkAddresses(Result r, Map<String, Object> input, Claim c) {
        List<String> notes = new List<String>();
        addressOutcome(r, notes, LABEL_CUSTOMER, 'the contract holder\'s address',
            EstimateExtractionAddressCheck.fromToolInput(input.get('customer_address')), holderAddress(c));
        addressOutcome(r, notes, LABEL_JOB_SITE, 'the contract\'s Residence Address',
            EstimateExtractionAddressCheck.fromToolInput(input.get('job_site_address')), residenceAddress(c));
        if (!notes.isEmpty()) {
            notes.addAll(r.warnings);
            r.warnings = notes;
        }
    }

    private static void addressOutcome(Result r, List<String> notes, String estimateLabel, String contractLabel,
                                       EstimateExtractionAddressCheck.Address onEstimate,
                                       EstimateExtractionAddressCheck.Address onContract) {
        EstimateExtractionAddressCheck.Comparison cmp = EstimateExtractionAddressCheck.compare(onEstimate, onContract);
        switch on cmp.outcome {
            when MISMATCHED {
                r.addressAlerts.add('The ' + estimateLabel + ' on the estimate does not match ' + contractLabel
                    + ' (' + String.join(cmp.differences, ', ') + ' differ). Check before creating Claim Items.');
            }
            when MISSING_ON_ESTIMATE {
                notes.add('No ' + estimateLabel + ' on the estimate, so it was not compared with ' + contractLabel + '.');
            }
            when MISSING_ON_CONTRACT {
                notes.add('The contract has no address to compare the estimate\'s ' + estimateLabel + ' with ('
                    + contractLabel + ' is blank).');
            }
            when INCOMPLETE {
                notes.add('The ' + estimateLabel + ' on the estimate has no street, so it was not compared with '
                    + contractLabel + '.');
            }
        }
    }

    @TestVisible
    private static EstimateExtractionAddressCheck.Address holderAddress(Claim c) {
        if (c == null || c.PolicyNumber == null || c.PolicyNumber.NameInsured == null) {
            return null;
        }
        Account a = c.PolicyNumber.NameInsured;
        return new EstimateExtractionAddressCheck.Address(a.BillingStreet, null, a.BillingCity, a.BillingState,
                                                           a.BillingPostalCode);
    }

    @TestVisible
    private static EstimateExtractionAddressCheck.Address residenceAddress(Claim c) {
        if (c == null || c.PolicyNumber == null) {
            return null;
        }
        InsurancePolicy p = c.PolicyNumber;
        return new EstimateExtractionAddressCheck.Address(p.Address_1__c, p.Address_2__c, p.City__c, p.State__c,
                                                           p.Postal_Code__c);
    }

    // =========================================================
    // HELPERS
    // =========================================================

    public static Decimal sizeInMb(Integer bytes) {
        return bytes == null ? 0 : Decimal.valueOf(bytes) / (1024 * 1024);
    }

    public static String tooLargeMessage(Decimal sizeMb, Settings settings) {
        return 'This file is ' + sizeMb.setScale(1) + ' MB, over the ' + settings.maxFileSizeMb
            + ' MB limit for reading estimates automatically. Enter the lines by hand, or upload a smaller copy'
            + ' (for example a PDF instead of a phone photo).';
    }

    @TestVisible
    private static Decimal toDecimal(Object value) {
        if (value == null) {
            return null;
        }
        if (value instanceof Decimal) {
            return (Decimal) value;
        }
        if (value instanceof Integer) {
            return Decimal.valueOf((Integer) value);
        }
        if (value instanceof Long) {
            return Decimal.valueOf((Long) value);
        }
        if (value instanceof Double) {
            return Decimal.valueOf((Double) value);
        }
        String s = String.valueOf(value).replaceAll('[^0-9.\\-]', '');
        return String.isBlank(s) ? null : Decimal.valueOf(s);
    }

    private static List<String> toStrings(Object value) {
        List<String> out = new List<String>();
        if (value instanceof List<Object>) {
            for (Object o : (List<Object>) value) {
                if (o != null) {
                    out.add(String.valueOf(o).abbreviate(500));
                }
            }
        }
        return out;
    }
}