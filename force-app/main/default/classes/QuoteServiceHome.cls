@RestResource(UrlMapping='/QuoteRequestServiceHome/*')
global class QuoteServiceHome {
    @TestVisible
    private static Quote_Client_Config__mdt clientConfig;

    public static Map<String, Map<String, String>> responseMap = new Map<String, Map<String, String>>();
    public static Map<String, List<Map<String, String>>> responseMapList = new Map<String, List<Map<String, String>>>();
    public static Map<String, Map<String, Map<String, String>>> dealerOptionCostsByTerm = new Map<String, Map<String, Map<String, String>>>();
    public static Map<String, String> hwMap = new Map<String, String>();
    public static Set<String> stateSetMatrixSet = new Set<String>();
    // Client constant used for client-specific business rules

    @TestVisible
    private static String testMatrixNameOverride = '';
    @TestVisible
    private static Boolean testUseInjectedConfig = false;
    @TestVisible
    private static Boolean testPreserveSeededMaps = false;
    @TestVisible
    private static Boolean testRunSetup = false;

    public class HWValidationException extends Exception {
    }

    @HttpPost
    global static void processQuoteRequest() {
        RestResponse response = RestContext.response;
        String responseStr = '';

        // 1. Declare req outside the try block so it survives into the catch block
        HWRequest req;

        try {
            req = (HWRequest) JSON.deserialize(
                RestContext.request.requestBody.toString(),
                HWRequest.class
            );

            if (
                String.isBlank(req.Client) ||
                String.isBlank(req.OriginalState) ||
                String.isBlank(req.ResidenceType)
            ) {
                // Explicitly catches NULL or BLANK values
                responseStr = generateErrorResponse(
                    'Null value received for required field',
                    req
                );
                response.responseBody = Blob.valueOf(responseStr);
                return;
            }

            if (!Test.isRunningTest() || !testUseInjectedConfig) {
                clientConfig = getClientConfig(req.Client);
            }

            if (clientConfig == null) {
                responseStr = generateErrorResponse(
                    'Unsupported or inactive client',
                    req
                );
                response.responseBody = Blob.valueOf(responseStr);
                return;
            }
            validateClientConfig(clientConfig);
            // Clear previous transaction/test data
            if (!Test.isRunningTest() || !testPreserveSeededMaps) {
                responseMap.clear();
                responseMapList.clear();
                dealerOptionCostsByTerm.clear();
                hwMap.clear();
                stateSetMatrixSet.clear();
            }

            // System.debug('===== CLIENT CONFIG =====');
            // System.debug('Client = ' + clientConfig.Client_Name__c);
            // System.debug('Active = ' + clientConfig.Active__c);
            // System.debug('Allocation Enabled = ' + clientConfig.Allocation_Enabled__c);
            // System.debug('Allow 12 Month Quotes = ' + clientConfig.Allow_12_Month_Quotes__c);
            // System.debug('Allow M2M = ' + clientConfig.Allow_M2M__c);
            // System.debug('Dealer Lookup Matrix = ' + clientConfig.Dealer_Lookup_Matrix__c);
            // System.debug('Coverage Matrix = ' + clientConfig.Coverage_Matrix__c);
            // System.debug('State Matrix = ' + clientConfig.State_Matrix__c);
            // System.debug('Default Contract Term = ' + clientConfig.Default_Contract_Term__c);
            // System.debug('Default Coverage = ' + clientConfig.Default_Coverage__c);
            // System.debug('Default Validation Days = ' + clientConfig.Default_Validation_Days__c);
            // System.debug('=========================');

            if (!Test.isRunningTest() || testRunSetup) {
                setup(req, clientConfig);
            }

            HWResponse res = new HWResponse();
            res.status = 200;
            res.error = '';

            HWPayload payload = new HWPayload();
            payload.Client = req.Client;
            payload.OriginalState = req.OriginalState;
            payload.ResidenceType = req.ResidenceType;
            res.payload = payload;

            List<HWQuote> quotes = new List<HWQuote>();
            Set<String> uniqueKeys = new Set<String>();

            for (String key : responseMap.keySet()) {
                if (responseMapList.containsKey(key)) {
                    for (
                        Map<String, String> rateRow : responseMapList.get(key)
                    ) {
                        String termMonths = rateRow.get('TermMonths');

                        // Skip 12-month quotes for Endurance and Reliant Home Warranty
                        // Skip 12-month quotes when disabled for the configured client
                        if (
                            !clientConfig.Allow_12_Month_Quotes__c &&
                            termMonths == '12'
                        ) {
                            /* System.debug(
        'Skipping 12-month quote for client = '
        + req.Client
    ); */

                            continue;
                        }

                        // Set contract term based on M2M configuration or client default term.

                        Decimal dealerCost;

                        if (String.isNotBlank(rateRow.get('BasePrice'))) {
                            dealerCost = Decimal.valueOf(
                                rateRow.get('BasePrice')
                            );
                        } else if (
                            String.isNotBlank(rateRow.get('BaseReserve'))
                        ) {
                            dealerCost = Decimal.valueOf(
                                rateRow.get('BaseReserve')
                            );
                        } else {
                            dealerCost = 0;
                        }

                        HWQuote q = new HWQuote();
                        q.DealerProgramId = key;
                        q.Product = responseMap.get(key).get('Product');
                        q.CoverageLevel = responseMap.get(key)
                            .get('CoverageLevel');

                        String coverage = q.CoverageLevel;

                        if (String.isBlank(coverage)) {
                            continue;
                        }

                        String stateUpper = req.OriginalState != null
                            ? req.OriginalState.trim().toUpperCase()
                            : '';
                        String covLower = coverage.toLowerCase();
                        if (stateUpper == 'FL' && !covLower.contains('fl')) {
                            continue;
                        } else if (
                            stateUpper == 'CA' && !covLower.contains('io')
                        ) {
                            continue;
                        } else if (
                            stateUpper != 'FL' &&
                            stateUpper != 'CA' &&
                            !covLower.contains('ftp')
                        ) {
                            continue;
                        }

                        /*************** QUOTE FILTER DEBUG START ***************/

                        // System.debug('==============================================');
                        // System.debug('===== QUOTE FILTER / CMDT CHECK START =====');
                        // System.debug('Client            = ' + req.Client);
                        // System.debug('Original State    = ' + req.OriginalState);
                        // System.debug('Dealer Program    = ' + key);
                        // System.debug('Product           = ' + q.Product);
                        // System.debug('Coverage          = ' + coverage);

                        // String debugRateSet = responseMap.get(key).get('RateSet');

                        // System.debug('RateSet           = ' + debugRateSet);

                        // /* Find Decision Matrix from CMDT */

                        // List<DecisionMatrixMapping__mdt> debugMappings = fetchAllMetadataMatches(
                        //   debugRateSet,
                        //   coverage
                        // );

                        /* System.debug(
    'CMDT Mapping Count = ' +
    debugMappings.size()
); */

                        // for(DecisionMatrixMapping__mdt debugMapping :
                        //     debugMappings){

                        //     // System.debug(
                        //         'CMDT Table Name       = ' +
                        //         debugMapping.Table_Name__c
                        //     );

                        //     // System.debug(
                        //         'CMDT Coverage Level   = ' +
                        //         debugMapping.Coverage_Level__c
                        //     );

                        //     // System.debug(
                        //         'CMDT Decision Matrix  = ' +
                        //         debugMapping.Decision_Matrix_Name__c
                        //     );
                        // }

                        // System.debug('===== QUOTE FILTER / CMDT CHECK END =====');
                        // System.debug('==============================================');

                        /*************** QUOTE FILTER DEBUG END ***************/

                        if (
                            clientConfig.Allow_M2M__c &&
                            q.Product != null &&
                            q.Product.toUpperCase().contains('M2M')
                        ) {
                            q.ContractTermMonths = 1;
                        } else {
                            q.ContractTermMonths = String.isNotBlank(
                                    rateRow.get('TermMonths')
                                )
                                ? Integer.valueOf(rateRow.get('TermMonths'))
                                : Integer.valueOf(
                                      String.valueOf(
                                          clientConfig.Default_Contract_Term__c
                                      )
                                  );
                        }

                        String valDaysStr = responseMap.get(key)
                            .get('ValidationDays');

                        q.ValidationDays = String.isNotBlank(valDaysStr)
                            ? Integer.valueOf(valDaysStr)
                            : Integer.valueOf(
                                  String.valueOf(
                                      clientConfig.Default_Validation_Days__c
                                  )
                              );

                        String dedVal = rateRow.get('Deductible');
                        q.Deductible = String.isNotBlank(dedVal)
                            ? Decimal.valueOf(dedVal)
                            : 0;

                        q.DealerCost = dealerCost.setScale(2);
                        if (
                            q.ContractTermMonths != null &&
                            q.ContractTermMonths > 0
                        ) {
                            q.MonthlyDealerCost = (dealerCost /
                                q.ContractTermMonths)
                                .setScale(2);
                        }

                        String termStr = String.valueOf(q.ContractTermMonths);

                        if (dealerOptionCostsByTerm.containsKey(key)) {
                            Map<String, Map<String, String>> termMap = dealerOptionCostsByTerm.get(
                                key
                            );
                            Map<String, String> opts;

                            if (termMap.containsKey(termStr)) {
                                opts = termMap.get(termStr);
                            } else if (termMap.containsKey('36')) {
                                opts = termMap.get('36');
                            } else if (!termMap.values().isEmpty()) {
                                if (termMap.containsKey(termStr))
                                    opts = termMap.get(termStr);
                                else if (termMap.containsKey('36'))
                                    opts = termMap.get('36');
                                else if (termMap.containsKey('1'))
                                    opts = termMap.get('1');
                            }

                            if (opts != null) {
                                q.WaterWellPump = opts.get('Water Well Pump');
                                q.RefrigeratorIceMaker = opts.get(
                                    'Refrigerator Ice Maker'
                                );
                                q.StandAloneIceMaker = opts.get(
                                    'Stand-Alone Ice Maker'
                                );
                                q.SecondaryRefrigerator = opts.get(
                                    'Secondary Refrigerator'
                                );
                                q.SecondaryFreezer = opts.get(
                                    'Secondary Freezer'
                                );
                                q.SwimmingPool = opts.get('Swimming Pool');
                                q.Spa = opts.get('Spa');
                                q.ClothesWasherDryer = opts.get(
                                    'Clothes Washer/Dryer'
                                );
                                q.CentralVac = opts.get('Central Vac');
                                q.GarageDoorOpener = opts.get(
                                    'Garage Door Opener'
                                );
                            }
                        }

                        String uniqueKey =
                            q.DealerProgramId +
                            '-' +
                            q.CoverageLevel +
                            '-' +
                            q.ContractTermMonths +
                            '-' +
                            q.Deductible;
                        // System.debug('Unique Key = ' + uniqueKey);
                        // System.debug('Already Exists = ' + uniqueKeys.contains(uniqueKey));

                        if (!uniqueKeys.contains(uniqueKey)) {
                            // System.debug('============= FINAL QUOTE =============');
                            // System.debug('DealerProgramId = ' + q.DealerProgramId);
                            // System.debug('Product = ' + q.Product);
                            // System.debug('Coverage = ' + q.CoverageLevel);
                            // System.debug('TermMonths = ' + q.ContractTermMonths);
                            // System.debug('ValidationDays = ' + q.ValidationDays);
                            // System.debug('Deductible = ' + q.Deductible);
                            // System.debug('DealerCost = ' + q.DealerCost);
                            // System.debug('MonthlyDealerCost = ' + q.MonthlyDealerCost);

                            // System.debug('WaterWellPump = ' + q.WaterWellPump);
                            // System.debug('RefrigeratorIceMaker = ' + q.RefrigeratorIceMaker);
                            // System.debug('StandAloneIceMaker = ' + q.StandAloneIceMaker);
                            // System.debug('SecondaryRefrigerator = ' + q.SecondaryRefrigerator);
                            // System.debug('SecondaryFreezer = ' + q.SecondaryFreezer);
                            // System.debug('SwimmingPool = ' + q.SwimmingPool);
                            // System.debug('Spa = ' + q.Spa);
                            // System.debug('ClothesWasherDryer = ' + q.ClothesWasherDryer);
                            // System.debug('CentralVac = ' + q.CentralVac);
                            // System.debug('GarageDoorOpener = ' + q.GarageDoorOpener);
                            // System.debug('=======================================');
                            quotes.add(q);

                            uniqueKeys.add(uniqueKey);
                        }
                    }
                }
            }

            // 2. If no eligible quotes were calculated, return a proper message
            if (quotes.isEmpty()) {
                throw new HWValidationException(
                    'No quotes available for the requested criteria.'
                );
            }

            res.quotes = quotes;
            // System.debug('============= FINAL QUOTES =============');
            // System.debug('Total Quotes = ' + quotes.size());

            // for (HWQuote q : quotes) {
            //   System.debug(JSON.serializePretty(q));
            // }

            // System.debug('========================================');
            responseStr = buildSuccessResponse(res);
            // System.debug('============= FINAL RESPONSE =============');
            // System.debug(responseStr);
            // System.debug('==========================================');
        } catch (HWValidationException ve) {
            // System.debug('Validation Error = ' + ve.getMessage());
            // Echoes the bad request parameters straight back into the Error JSON
            responseStr = generateErrorResponse(ve.getMessage(), req);
        } catch (Exception e) {
            // System.debug('Exception = ' + e.getMessage());
            // System.debug('Stack Trace = ' + e.getStackTraceString());
            responseStr = generateErrorResponse(
                'An unexpected error occurred during processing.',
                req
            );
        }

        if (response != null) {
            // Optional: If you want the actual HTTP Status to match the JSON status, you can uncomment the line below:
            response.responseBody = Blob.valueOf(responseStr);
        }
    }

    //added by Joyita 7.12.26

    public static List<HWQuote> getQuotesForInternalRequest(
        String client,
        String state,
        String residenceType,
        String product,
        List<String> options
    ) {
        RestRequest oldRequest = RestContext.request;
        RestResponse oldResponse = RestContext.response;

        try {
            // Prepare the same request structure used by the REST API.
            HWRequest requestObj = new HWRequest();
            requestObj.Client = client;
            requestObj.OriginalState = state;
            requestObj.ResidenceType = residenceType;

            RestRequest internalRequest = new RestRequest();
            internalRequest.requestURI = '/services/apexrest/QuoteRequestServiceHome/';
            internalRequest.httpMethod = 'POST';
            internalRequest.requestBody = Blob.valueOf(
                JSON.serialize(requestObj)
            );

            RestResponse internalResponse = new RestResponse();

            // Temporarily establish REST context for internal execution.
            RestContext.request = internalRequest;
            RestContext.response = internalResponse;

            // Reuse the existing Home Warranty calculation.
            processQuoteRequest();

            if (internalResponse.responseBody == null) {
                throw new HWValidationException(
                    'Home Warranty quote processing returned an empty response.'
                );
            }

            Map<String, Object> responseData = (Map<String, Object>) JSON.deserializeUntyped(
                internalResponse.responseBody.toString()
            );

            Integer statusCode = responseData.get('status') == null
                ? 400
                : Integer.valueOf(String.valueOf(responseData.get('status')));

            if (statusCode != 200) {
                String errorMessage = String.valueOf(responseData.get('error'));

                if (
                    'No quotes available for the requested criteria.'
                        .equalsIgnoreCase(errorMessage)
                ) {
                    return new List<HWQuote>();
                }

                throw new HWValidationException(errorMessage);
            }

            List<HWQuote> results = new List<HWQuote>();

            List<Object> rawQuotes = (List<Object>) responseData.get('quotes');

            if (rawQuotes == null) {
                return results;
            }

            for (Object rawQuote : rawQuotes) {
                if (rawQuote == null) {
                    continue;
                }

                HWQuote quote = (HWQuote) JSON.deserialize(
                    JSON.serialize(rawQuote),
                    HWQuote.class
                );

                // Apply the requested product filter.
                if (
                    String.isNotBlank(product) &&
                    (quote.Product == null ||
                    !quote.Product.equalsIgnoreCase(product))
                ) {
                    continue;
                }

                results.add(quote);
            }

            return results;
        } catch (HWValidationException e) {
            AuraHandledException ex = new AuraHandledException(e.getMessage());
            ex.setMessage(e.getMessage());
            throw ex;
        } catch (Exception e) {
            /* System.debug(
            LoggingLevel.ERROR,
            'Internal Home Warranty quote retrieval failed: ' +
            e.getMessage() + '\n' + e.getStackTraceString()
        ); */

            String errMsg =
                'Unable to retrieve Home Warranty quotes: ' + e.getMessage();
            AuraHandledException ex = new AuraHandledException(errMsg);
            ex.setMessage(errMsg);
            throw ex;
        } finally {
            // Restore the original REST context.
            RestContext.request = oldRequest;
            RestContext.response = oldResponse;
        }
    }

    public static void setup(
        HWRequest req,
        Quote_Client_Config__mdt clientConfig
    ) {
        hwMap.put('Client', req.Client);
        hwMap.put('OriginalState', req.OriginalState);
        hwMap.put('ResidenceType', req.ResidenceType);

        dealerCodeLookup(
            req.Client,
            clientConfig.Dealer_Lookup_Matrix__c,
            clientConfig.State_Matrix__c
        );

        stateSetLookup(req, clientConfig.Default_Validation_Days__c);

        callCoverageLevelDM(clientConfig.Coverage_Matrix__c);

        rateCostLookupHW();

        optionsCostLookupHW();

        if (clientConfig.Allocation_Enabled__c) {
            allocationCostLookup(req.Client);
        }
    }
    private static Quote_Client_Config__mdt getClientConfig(String clientName) {
        if (String.isBlank(clientName)) {
            return null;
        }

        for (
            Quote_Client_Config__mdt config : Quote_Client_Config__mdt.getAll()
                .values()
        ) {
            if (
                config.Active__c &&
                String.isNotBlank(config.Client_Name__c) &&
                config.Client_Name__c.equalsIgnoreCase(clientName)
            ) {
                return config;
            }
        }

        return null;
    }
    private static void validateClientConfig(Quote_Client_Config__mdt config) {
        if (config == null) {
            throw new HWValidationException('Client configuration not found.');
        }

        if (!config.Active__c) {
            throw new HWValidationException(
                'Client configuration is inactive.'
            );
        }

        if (String.isBlank(config.Dealer_Lookup_Matrix__c)) {
            throw new HWValidationException(
                'Dealer Lookup Matrix is not configured for client.'
            );
        }

        if (String.isBlank(config.Coverage_Matrix__c)) {
            throw new HWValidationException(
                'Coverage Matrix is not configured for client.'
            );
        }

        if (String.isBlank(config.State_Matrix__c)) {
            throw new HWValidationException(
                'State Matrix is not configured for client.'
            );
        }
    }

    // DEALER LOOKUP

    public static void dealerCodeLookup(
        String client,
        String dealerLookupMatrixName,
        String stateMatrixName
    ) {
        DateTime nowDt = System.now();
        List<CalculationMatrix> dealerLookupRec = [
            SELECT
                Id,
                (
                    SELECT Id
                    FROM CalculationMatrixVersions
                    WHERE
                        IsEnabled = TRUE
                        AND (EndDateTime = NULL
                        OR EndDateTime > :nowDt)
                    ORDER BY Rank ASC, StartDateTime DESC
                    LIMIT 1
                )
            FROM CalculationMatrix
            WHERE UniqueName = :dealerLookupMatrixName
        ];

        if (
            dealerLookupRec.isEmpty() ||
            dealerLookupRec[0].CalculationMatrixVersions.isEmpty()
        ) {
            throw new HWValidationException(
                'Dealer Lookup Matrix is missing or has no active version: ' +
                dealerLookupMatrixName
            );
        }

        String selectedVersionId = dealerLookupRec[0]
            .CalculationMatrixVersions[0]
            .Id;

        // System.debug('Selected Dealer Lookup Version = ' + selectedVersionId);

        String responseBody = ContractUtility.fetchLookupTableRows(
            dealerLookupRec[0].Id,
            selectedVersionId
        );

        Map<String, Object> jsonMap = (Map<String, Object>) JSON.deserializeUntyped(
            responseBody
        );

        List<Object> rows = (List<Object>) jsonMap.get('rows');

        Set<String> validCoverages = new Set<String>();
        String requestedState = hwMap.get('OriginalState');
        if (String.isNotBlank(requestedState)) {
            requestedState = requestedState.trim().toUpperCase();
        }

        // 1. Check custom metadata mapping if explicitly defined for this state
        if (
            clientConfig != null &&
            String.isNotBlank(clientConfig.State_Coverage_Mapping__c)
        ) {
            for (
                String mapping : clientConfig.State_Coverage_Mapping__c.split(
                    ';'
                )
            ) {
                List<String> parts = mapping.split('=');

                if (
                    parts.size() == 2 &&
                    parts[0].trim().equalsIgnoreCase(requestedState)
                ) {
                    for (String cov : parts[1].split(',')) {
                        String trimmedCov = cov.trim();
                        validCoverages.add(trimmedCov.toLowerCase());
                        // If mapping specifies "Superior FL", also automatically permit "Superior M2M FL"
                        if (
                            trimmedCov.toLowerCase().startsWith('superior ') &&
                            !trimmedCov.toLowerCase().contains('m2m')
                        ) {
                            validCoverages.add(
                                trimmedCov.toLowerCase()
                                    .replaceFirst(
                                        'superior\\s+',
                                        'superior m2m '
                                    )
                            );
                        }
                    }
                    break;
                }
            }
        }

        // 2. Strict State-to-Coverage rules:
        // - FL -> only 'Superior FL' and 'Superior M2M FL'
        // - CA -> only 'Superior IO' and 'Superior M2M IO'
        // - Others -> only 'Superior FTP' and 'Superior M2M FTP'
        if (validCoverages.isEmpty()) {
            if (requestedState == 'FL') {
                validCoverages.add('superior fl');
                validCoverages.add('superior m2m fl');
            } else if (requestedState == 'CA') {
                validCoverages.add('superior io');
                validCoverages.add('superior m2m io');
            } else {
                validCoverages.add('superior ftp');
                validCoverages.add('superior m2m ftp');
            }
        }

        // System.debug('Requested State = ' + requestedState);
        // System.debug('Valid State Coverages = ' + validCoverages);

        for (Object data : rows) {
            Map<String, Object> row = (Map<String, Object>) data;

            Map<String, Object> rowData = (Map<String, Object>) row.get(
                'rowData'
            );

            String matrixClient = rowData.get('Client') == null
                ? ''
                : String.valueOf(rowData.get('Client')).trim();

            if (
                !matrixClient.equalsIgnoreCase(
                    client == null ? '' : client.trim()
                )
            ) {
                continue;
            }

            String dealerId = String.valueOf(rowData.get('DealerProgramId'));

            String coverageLvl = String.valueOf(rowData.get('CoverageLevel'));

            String product = String.valueOf(rowData.get('Product'));

            Boolean isM2M =
                product != null && product.toUpperCase().contains('M2M');

            // Apply state-based coverage filtering
            if (
                String.isBlank(coverageLvl) ||
                !validCoverages.contains(coverageLvl.trim().toLowerCase())
            ) {
                /* System.debug(
                'Skipping Dealer Program = ' + dealerId +
                ', Coverage = ' + coverageLvl +
                ', Valid Coverages = ' + validCoverages
            ); */
                continue;
            }

            String rateSet = String.valueOf(rowData.get('RateSet'));

            String optionSet = String.valueOf(rowData.get('OptionSets'));

            Map<String, String> colMap = new Map<String, String>();

            colMap.put('Product', product);
            colMap.put('CoverageLevel', coverageLvl);
            colMap.put('RateSet', rateSet);
            colMap.put('OptionSets', optionSet);

            String stateSetUniqueName = stateMatrixName;

            colMap.put('StateSet', stateSetUniqueName);

            stateSetMatrixSet.add(stateSetUniqueName);

            responseMap.put(dealerId, colMap);

            /* System.debug(
            'Selected DealerProgramId = ' + dealerId +
            ', Product = ' + product +
            ', Coverage = ' + coverageLvl +
            ', RateSet = ' + rateSet
        ); */
        }

        if (responseMap.isEmpty()) {
            throw new HWValidationException(
                'No dealer programs found for the supplied client and state.'
            );
        }
    }

    // OPTIONS LOOKUP
    public static void optionsCostLookupHW() {
        Map<String, List<String>> dealerCodeDetailsMap = new Map<String, List<String>>();

        for (String key : responseMapList.keySet()) {
            String optionSet = responseMap.get(key).get('OptionSets');

            String coverageLevel = responseMap.get(key).get('CoverageLevel');
            // System.debug('===== OPTION SOURCE CHECK =====');
            // System.debug('Client = ' + clientConfig.Client_Name__c);
            // System.debug('Dealer Program = ' + key);
            // System.debug('Option Set = ' + optionSet);
            // System.debug('Coverage Level = ' + coverageLevel);
            // System.debug('================================');

            List<DecisionMatrixMapping__mdt> mdts = fetchAllMetadataMatches(
                optionSet,
                coverageLevel
            );

            for (DecisionMatrixMapping__mdt mdt : mdts) {
                String matrixName = mdt.Decision_Matrix_Name__c;
                if (String.isNotBlank(matrixName)) {
                    if (!dealerCodeDetailsMap.containsKey(matrixName)) {
                        dealerCodeDetailsMap.put(
                            matrixName,
                            new List<String>()
                        );
                    }
                    dealerCodeDetailsMap.get(matrixName).add(key);
                }
            }
        }

        if (!dealerCodeDetailsMap.isEmpty()) {
            Map<String, String> versionIdtoMatrixName = new Map<String, String>();
            DateTime nowDt = System.now();

            for (CalculationMatrix matrixRecord : [
                SELECT
                    Id,
                    UniqueName,
                    (
                        SELECT Id
                        FROM CalculationMatrixVersions
                        WHERE
                            IsEnabled = TRUE
                            AND (StartDateTime = NULL
                            OR StartDateTime <= :nowDt)
                            AND (EndDateTime = NULL
                            OR EndDateTime > :nowDt)
                        ORDER BY LastModifiedDate DESC
                        LIMIT 1
                    )
                FROM CalculationMatrix
                WHERE UniqueName IN :dealerCodeDetailsMap.keySet()
            ]) {
                if (!matrixRecord.CalculationMatrixVersions.isEmpty()) {
                    versionIdtoMatrixName.put(
                        matrixRecord.CalculationMatrixVersions[0].Id,
                        matrixRecord.UniqueName
                    );
                }
            }

            Set<String> versionIds = versionIdtoMatrixName.keySet();
            if (!versionIds.isEmpty()) {
                for (CalculationMatrixRow matrixRecord : [
                    SELECT
                        Id,
                        Name,
                        InputData,
                        OutputData,
                        CalculationMatrixVersionId
                    FROM CalculationMatrixRow
                    WHERE CalculationMatrixVersionId IN :versionIds
                ]) {
                    String uniqueName = versionIdtoMatrixName.get(
                        matrixRecord.CalculationMatrixVersionId
                    );
                    Map<String, Object> rowData = (Map<String, Object>) JSON.deserializeUntyped(
                        matrixRecord.OutputData
                    );
                    Map<String, Object> rowInputData = (Map<String, Object>) JSON.deserializeUntyped(
                        matrixRecord.InputData
                    );

                    if (
                        rowData != null &&
                        rowInputData != null &&
                        rowInputData.containsKey('OptionName')
                    ) {
                        String optionName = String.valueOf(
                            rowInputData.get('OptionName')
                        );

                        String defaultTerm = String.valueOf(
                            clientConfig.Default_Contract_Term__c
                        );

                        String term = rowInputData.containsKey('MinTermMonths')
                            ? String.valueOf(rowInputData.get('MinTermMonths'))
                            : defaultTerm;

                        // System.debug('===== OPTION TERM CONFIG =====');
                        // System.debug('Option Name = ' + optionName);
                        // System.debug('Matrix MinTermMonths = ' + rowInputData.get('MinTermMonths'));
                        // System.debug('Configured Default Contract Term = ' + defaultTerm);
                        // System.debug('Final Option Term = ' + term);
                        // System.debug('==============================');

                        Decimal optionCost = rowData.get('OptionCost') != null
                            ? Decimal.valueOf(
                                  String.valueOf(rowData.get('OptionCost'))
                              )
                            : 0;
                        Decimal premiumTax = rowData.get('PremiumTax') != null
                            ? Decimal.valueOf(
                                  String.valueOf(rowData.get('PremiumTax'))
                              )
                            : 0;
                        Decimal obligorTax = rowData.get('ObligorTax') != null
                            ? Decimal.valueOf(
                                  String.valueOf(rowData.get('ObligorTax'))
                              )
                            : 0;

                        Decimal totalCost =
                            optionCost +
                            premiumTax +
                            obligorTax;
                        String costStr = String.valueOf(totalCost.setScale(2));

                        List<String> dealerCodes = dealerCodeDetailsMap.get(
                            uniqueName
                        );
                        if (dealerCodes != null) {
                            for (String dCode : dealerCodes) {
                                if (
                                    !dealerOptionCostsByTerm.containsKey(dCode)
                                ) {
                                    dealerOptionCostsByTerm.put(
                                        dCode,
                                        new Map<String, Map<String, String>>()
                                    );
                                }
                                if (
                                    !dealerOptionCostsByTerm.get(dCode)
                                        .containsKey(term)
                                ) {
                                    dealerOptionCostsByTerm.get(dCode)
                                        .put(term, new Map<String, String>());
                                }
                                dealerOptionCostsByTerm.get(dCode)
                                    .get(term)
                                    .put(optionName, costStr);
                            }
                        }
                    }
                }
            }
        }
    }

    // RATE MATRIX
    public static void rateCostLookupHW() {
        Map<String, List<String>> dealerCodeToCandidates = new Map<String, List<String>>();
        Set<String> allCandidateMatrixNames = new Set<String>();

        for (String key : responseMap.keySet()) {
            String rateSet = responseMap.get(key).get('RateSet');
            String coverage = responseMap.get(key).get('CoverageLevel');

            // System.debug('================ RATE MATRIX MAPPING ================');
            // System.debug('Dealer Code = ' + key);
            // System.debug('RateSet = ' + rateSet);
            // System.debug('Coverage = ' + coverage);

            List<DecisionMatrixMapping__mdt> mdts = fetchAllMetadataMatches(
                rateSet,
                coverage
            );
            // System.debug('CMDT Mapping Count = ' + mdts.size());

            List<String> candidateNames = new List<String>();
            if (
                Test.isRunningTest() &&
                String.isNotBlank(testMatrixNameOverride)
            ) {
                candidateNames.add(testMatrixNameOverride);
            } else {
                for (DecisionMatrixMapping__mdt mdt : mdts) {
                    if (String.isNotBlank(mdt.Decision_Matrix_Name__c)) {
                        candidateNames.add(mdt.Decision_Matrix_Name__c);
                    }
                }
            }

            if (candidateNames.isEmpty()) {
                // System.debug('NO Decision Matrix Name found for RateSet=' + rateSet + ' Coverage=' + coverage);
                continue;
            }

            dealerCodeToCandidates.put(key, candidateNames);
            allCandidateMatrixNames.addAll(candidateNames);
        }

        if (allCandidateMatrixNames.isEmpty())
            return;

        DateTime nowDt = System.now();
        Map<String, String> activeMatrixToVersionId = new Map<String, String>();

        for (CalculationMatrix matrix : [
            SELECT
                Id,
                UniqueName,
                (
                    SELECT Id, IsEnabled, EndDateTime
                    FROM CalculationMatrixVersions
                    WHERE
                        IsEnabled = TRUE
                        AND (StartDateTime = NULL
                        OR StartDateTime <= :nowDt)
                        AND (EndDateTime = NULL
                        OR EndDateTime > :nowDt)
                    ORDER BY LastModifiedDate DESC
                    LIMIT 1
                )
            FROM CalculationMatrix
            WHERE UniqueName IN :allCandidateMatrixNames
        ]) {
            if (!matrix.CalculationMatrixVersions.isEmpty()) {
                activeMatrixToVersionId.put(
                    matrix.UniqueName,
                    matrix.CalculationMatrixVersions[0].Id
                );
            }
        }

        Map<String, List<String>> activeMatrixToDealerCodes = new Map<String, List<String>>();
        for (String dealerCode : dealerCodeToCandidates.keySet()) {
            String chosenMatrix;
            // Prefer an active _OT matrix when multiple mappings exist in DecisionMatrixMapping__mdt
            for (String candidate : dealerCodeToCandidates.get(dealerCode)) {
                if (
                    activeMatrixToVersionId.containsKey(candidate) &&
                    candidate.endsWithIgnoreCase('_OT')
                ) {
                    chosenMatrix = candidate;
                    break;
                }
            }
            if (chosenMatrix == null) {
                for (
                    String candidate : dealerCodeToCandidates.get(dealerCode)
                ) {
                    if (activeMatrixToVersionId.containsKey(candidate)) {
                        chosenMatrix = candidate;
                        break;
                    }
                }
            }
            if (chosenMatrix != null) {
                // System.debug('FINAL RATE MATRIX SELECTED for ' + dealerCode + ' = ' + chosenMatrix);
                if (!activeMatrixToDealerCodes.containsKey(chosenMatrix)) {
                    activeMatrixToDealerCodes.put(
                        chosenMatrix,
                        new List<String>()
                    );
                }
                activeMatrixToDealerCodes.get(chosenMatrix).add(dealerCode);
            } else {
                // System.debug('WARNING: No active CalculationMatrix version found for Dealer Code ' + dealerCode + ' among candidates: ' + dealerCodeToCandidates.get(dealerCode));
            }
        }

        if (activeMatrixToDealerCodes.isEmpty())
            return;

        for (String matrixName : activeMatrixToDealerCodes.keySet()) {
            String versionId = activeMatrixToVersionId.get(matrixName);
            if (String.isBlank(versionId))
                continue;

            List<CalculationMatrixRow> matrixRows = [
                SELECT InputData, OutputData
                FROM CalculationMatrixRow
                WHERE CalculationMatrixVersionId = :versionId
            ];

            for (
                String dealerCode : activeMatrixToDealerCodes.get(matrixName)
            ) {
                // System.debug('********************************');
                // System.debug('Rate Matrix Name = ' + matrixName);
                // System.debug('********************************');
                List<Map<String, String>> rowList = new List<Map<String, String>>();
                String coverage = responseMap.get(dealerCode)
                    .get('CoverageLevel');
                String residence = hwMap.get('ResidenceType');

                for (CalculationMatrixRow row : matrixRows) {
                    Map<String, Object> input = (Map<String, Object>) JSON.deserializeUntyped(
                        row.InputData
                    );
                    Map<String, Object> output = (Map<String, Object>) JSON.deserializeUntyped(
                        row.OutputData
                    );

                    String inputCoverage = String.valueOf(
                            input.get('CoverageName')
                        )
                        .trim();
                    String inputRes = String.valueOf(input.get('ResidenceType'))
                        .replace(' ', '')
                        .toLowerCase();
                    String reqCoverage = coverage != null
                        ? coverage.trim()
                        : '';
                    String reqRes = residence != null
                        ? residence.replace(' ', '').toLowerCase()
                        : '';

                    if (
                        inputCoverage.equalsIgnoreCase(reqCoverage) &&
                        inputRes.equalsIgnoreCase(reqRes)
                    ) {
                        // System.debug('---------------------------');
                        // System.debug('Coverage = ' + inputCoverage);
                        // System.debug('Residence = ' + inputRes);
                        // System.debug('TermMonths = ' + input.get('TermMonths'));
                        // System.debug('InputData = ' + row.InputData);
                        Map<String, String> rateRow = new Map<String, String>();
                        rateRow.put(
                            'BaseReserve',
                            String.valueOf(output.get('BaseReserve'))
                        );
                        rateRow.put(
                            'BasePrice',
                            String.valueOf(output.get('BasePrice'))
                        );
                        rateRow.put(
                            'MaxAge',
                            String.valueOf(output.get('MaxAge'))
                        );
                        rateRow.put(
                            'MaxMiles',
                            String.valueOf(output.get('MaxUnit'))
                        );
                        rateRow.put(
                            'RateCode',
                            String.valueOf(output.get('RateCode'))
                        );
                        rateRow.put(
                            'Commission',
                            String.valueOf(output.get('Commission'))
                        );
                        rateRow.put(
                            'PremiumTax',
                            String.valueOf(output.get('PremiumTax'))
                        );
                        rateRow.put(
                            'ObligorTax',
                            String.valueOf(output.get('ObligorTax'))
                        );
                        rateRow.put(
                            'Deductible',
                            String.valueOf(input.get('Deductible'))
                        );
                        rateRow.put(
                            'ExpireType',
                            String.valueOf(input.get('ExpireType'))
                        );
                        rateRow.put(
                            'TermMiles',
                            String.valueOf(input.get('TermMiles'))
                        );
                        rateRow.put(
                            'RateClass',
                            String.valueOf(input.get('RateClass'))
                        );
                        rateRow.put(
                            'TermMonths',
                            String.valueOf(input.get('TermMonths'))
                        );
                        // System.debug('Insurance Carrier from hwMap = ' + hwMap.get('InsuranceCarrier'));
                        rateRow.put(
                            'InsuranceCarrier',
                            hwMap.get('InsuranceCarrier')
                        );
                        // System.debug('Coverage = ' + inputCoverage);
                        // System.debug('TermMonths = ' + input.get('TermMonths'));
                        // System.debug('Product = ' + responseMap.get(dealerCode).get('Product'));
                        rowList.add(rateRow);
                    }
                }
                responseMapList.put(dealerCode, rowList);
            }
        }
    }

    public static void callCoverageLevelDM(String coverageMatrixName) {
        if (String.isBlank(coverageMatrixName)) {
            throw new HWValidationException(
                'Coverage Matrix is not configured for client.'
            );
        }
        DateTime nowDt = System.now();
        List<CalculationMatrix> coverageRec = [
            SELECT
                Id,
                (
                    SELECT Id
                    FROM CalculationMatrixVersions
                    WHERE
                        IsEnabled = TRUE
                        AND (EndDateTime = NULL
                        OR EndDateTime > :nowDt)
                    ORDER BY LastModifiedDate DESC
                    LIMIT 1
                )
            FROM CalculationMatrix
            WHERE UniqueName = :coverageMatrixName
        ];

        if (
            coverageRec.isEmpty() ||
            coverageRec[0].CalculationMatrixVersions.isEmpty()
        )
            return;
        String responseBody = ContractUtility.fetchLookupTableRows(
            coverageRec[0].Id,
            coverageRec[0].CalculationMatrixVersions[0].Id
        );
        /* System.debug(
    '===== RAW OPTION MATRIX RESPONSE ====='
); */

        // System.debug(responseBody);

        /* System.debug(
    '======================================'
); */
        Map<String, Object> jsonMap = (Map<String, Object>) JSON.deserializeUntyped(
            responseBody
        );
        List<Object> rows = (List<Object>) jsonMap.get('rows');

        for (String key : responseMap.keySet()) {
            String coverage = responseMap.get(key).get('CoverageLevel');
            for (Object data : rows) {
                Map<String, Object> row = (Map<String, Object>) data;
                Map<String, Object> rowData = (Map<String, Object>) row.get(
                    'rowData'
                );
                if (String.valueOf(rowData.get('CoverageLevel')) == coverage) {
                    responseMap.get(key)
                        .put(
                            'ValidationDays',
                            String.valueOf(rowData.get('ValidationDays'))
                        );

                    // System.debug('============= COVERAGE DM =============');
                    // System.debug('DealerProgramId = ' + key);
                    // System.debug('Coverage = ' + coverage);
                    // System.debug('ValidationDays = ' + rowData.get('ValidationDays'));
                    // System.debug('======================================');
                }
            }
        }
    }

    public static void allocationCostLookup(String client) {
        List<Account> acc = [
            SELECT Id
            FROM Account
            WHERE Name = :client
            LIMIT 1
        ];

        if (acc.isEmpty())
            return;

        List<Allocation_Code__c> codes = [
            SELECT
                Product__c,
                Coverage_Level__c,
                Allocation_Amount__c,
                Option__c,
                Descriptor__c,
                Term_Months__c,
                Insurance_Carrier__c,
                Start_Date__c,
                End_Date__c,
                Allocation_Type__c,
                Refundable__c
            FROM Allocation_Code__c
            WHERE
                Client__c = :acc[0].Id
                AND Start_Date__c <= TODAY
                AND (End_Date__c = NULL
                OR End_Date__c >= TODAY)
        ];

        // System.debug('Total Allocation Records = ' + codes.size());

        for (String key : responseMap.keySet()) {
            if (!responseMapList.containsKey(key)) {
                continue;
            }

            for (Map<String, String> rateRow : responseMapList.get(key)) {
                Decimal optionCost = 0;

                String quoteProduct = responseMap.get(key).get('Product');
                String quoteCoverage = responseMap.get(key)
                    .get('CoverageLevel');
                String quoteTerm = rateRow.get('TermMonths');
                String quoteCarrier = rateRow.get('InsuranceCarrier');
                // System.debug('================ CURRENT QUOTE ================');
                // System.debug('Quote Product  = ' + quoteProduct);
                // System.debug('Quote Coverage = ' + quoteCoverage);
                // System.debug('Quote Term     = ' + quoteTerm);
                // System.debug('Quote Carrier  = ' + quoteCarrier);
                // System.debug('===============================================');
                for (Allocation_Code__c code : codes) {
                    // System.debug('---------------- Allocation Record ----------------');
                    // System.debug('Descriptor = ' + code.Descriptor__c);
                    // System.debug('Product    = ' + code.Product__c);
                    // System.debug('Coverage   = ' + code.Coverage_Level__c);
                    // System.debug('Term       = ' + code.Term_Months__c);
                    // System.debug('Carrier    = ' + code.Insurance_Carrier__c);
                    // System.debug('Amount     = ' + code.Allocation_Amount__c);

                    if (code.Product__c != quoteProduct) {
                        /* System.debug(
                            'Skipped Product -> ' +
                            code.Descriptor__c
                        ); */

                        continue;
                    }
                    if (code.Coverage_Level__c != quoteCoverage) {
                        /* System.debug(
                            'Skipped Coverage -> ' +
                            code.Descriptor__c
                        ); */

                        continue;
                    }

                    String allocationTerm = String.valueOf(code.Term_Months__c);

                    Boolean termMatched =
                        allocationTerm.equalsIgnoreCase(quoteTerm) ||
                        allocationTerm.equalsIgnoreCase('Include All');

                    if (!termMatched) {
                        /* System.debug(
                            'Skipped Term -> ' +
                            code.Descriptor__c
                        ); */

                        continue;
                    }

                    Boolean carrierMatched = false;

                    if (
                        String.isBlank(code.Insurance_Carrier__c) ||
                        code.Insurance_Carrier__c.trim()
                            .equalsIgnoreCase('Include All')
                    ) {
                        carrierMatched = true;
                    } else {
                        List<String> carriers = code.Insurance_Carrier__c.split(
                            ';'
                        );

                        for (String carrier : carriers) {
                            if (carrier.trim().equalsIgnoreCase(quoteCarrier)) {
                                carrierMatched = true;
                                break;
                            }
                        }
                    }
                    // System.debug('Quote Carrier      = ' + quoteCarrier);
                    // System.debug('Allocation Carrier = ' + code.Insurance_Carrier__c);
                    // System.debug('Carrier Matched    = ' + carrierMatched);

                    if (!carrierMatched) {
                        /* System.debug(
                            'Skipped Carrier -> ' +
                            code.Descriptor__c
                        ); */
                        continue;
                    }

                    Decimal allocationAmount = 0;

                    if (code.Descriptor__c.equalsIgnoreCase('Premium Tax')) {
                        if (String.isNotBlank(rateRow.get('PremiumTax'))) {
                            allocationAmount = Decimal.valueOf(
                                rateRow.get('PremiumTax')
                            );
                        }
                    } else if (
                        code.Descriptor__c.equalsIgnoreCase('Seller Commission')
                    ) {
                        if (String.isNotBlank(rateRow.get('Commission'))) {
                            allocationAmount = Decimal.valueOf(
                                rateRow.get('Commission')
                            );
                        }
                    } else if (
                        code.Descriptor__c.equalsIgnoreCase('Obligor Tax')
                    ) {
                        String rawObligorAmt = String.valueOf(
                            code.Allocation_Amount__c
                        );
                        String cleanedObligorAmt = String.isNotBlank(
                                rawObligorAmt
                            )
                            ? rawObligorAmt.replace('$', '').trim()
                            : '';

                        if (
                            String.isNotBlank(cleanedObligorAmt) &&
                            Pattern.matches(
                                '-?\\d+(\\.\\d+)?',
                                cleanedObligorAmt
                            )
                        ) {
                            allocationAmount = Decimal.valueOf(
                                cleanedObligorAmt
                            );
                        } else if (
                            String.isNotBlank(rateRow.get('ObligorTax'))
                        ) {
                            allocationAmount = Decimal.valueOf(
                                rateRow.get('ObligorTax')
                            );
                        }
                    } else {
                        String allocationAmountStr = String.valueOf(
                            code.Allocation_Amount__c
                        );

                        if (String.isNotBlank(allocationAmountStr)) {
                            allocationAmountStr = allocationAmountStr.replace(
                                    '$',
                                    ''
                                )
                                .trim();
                        }

                        if (
                            String.isNotBlank(allocationAmountStr) &&
                            Pattern.matches(
                                '-?\\d+(\\.\\d+)?',
                                allocationAmountStr
                            )
                        ) {
                            allocationAmount = Decimal.valueOf(
                                allocationAmountStr
                            );
                        }
                        /* else if (String.isNotBlank(allocationAmountStr)) {
              System.debug(
                'Unable to parse Allocation Amount = ' + allocationAmountStr
              );
            } */
                    }

                    if (
                        !code.Descriptor__c.equalsIgnoreCase(
                            'Seller Commission'
                        ) && !code.Descriptor__c.equalsIgnoreCase('Reserve')
                    ) {
                        /* System.debug(
'Matched Id = ' + code.Id +
' | Descriptor = ' + code.Descriptor__c +
' | Amount = ' + allocationAmount +
' | Term = ' + code.Term_Months__c +
' | Carrier = ' + code.Insurance_Carrier__c
); */

                        optionCost += allocationAmount;
                    }

                    /* System.debug(
    'MATCHED -> '
    + code.Descriptor__c
    + ' = '
    + allocationAmount
); */
                }

                Decimal baseReserve = 0;

                if (String.isNotBlank(rateRow.get('BaseReserve'))) {
                    baseReserve = Decimal.valueOf(rateRow.get('BaseReserve'));
                }

                Decimal basePrice = 0;

                if (String.isNotBlank(rateRow.get('BasePrice'))) {
                    basePrice = Decimal.valueOf(rateRow.get('BasePrice'));
                }

                Decimal dealerCostBase = baseReserve > 0
                    ? baseReserve
                    : basePrice;

                Decimal finalDealerCost = dealerCostBase + optionCost;

                // System.debug('BaseReserve = ' + baseReserve);
                // System.debug('Allocation = ' + optionCost);
                // System.debug('DealerCost = ' + finalDealerCost);

                rateRow.put('BasePrice', String.valueOf(finalDealerCost));
            }
        }
    }
    // MULTI-METADATA FETCH
    public static List<DecisionMatrixMapping__mdt> fetchAllMetadataMatches(
        String tableName,
        String coverageLevel
    ) {
        List<DecisionMatrixMapping__mdt> matches = new List<DecisionMatrixMapping__mdt>();

        // System.debug('===== DECISION MATRIX LOOKUP START =====');
        // System.debug('Table Name = ' + tableName);
        // System.debug('Coverage Level = ' + coverageLevel);

        for (
            DecisionMatrixMapping__mdt mdt : DecisionMatrixMapping__mdt.getAll()
                .values()
        ) {
            if (
                mdt.Table_Name__c == tableName &&
                mdt.Coverage_Level__c == coverageLevel
            ) {
                matches.add(mdt);

                /* System.debug(
                'MATCH FOUND -> ' +
                'DeveloperName=' + mdt.DeveloperName +
                ', Table_Name=' + mdt.Table_Name__c +
                ', Coverage_Level=' + mdt.Coverage_Level__c +
                ', Decision_Matrix_Name=' + mdt.Decision_Matrix_Name__c
            ); */
            }
        }

        // System.debug('Total CMDT Matches = ' + matches.size());
        // System.debug('===== DECISION MATRIX LOOKUP END =====');

        return matches;
    }

    global class HWRequest {
        public String Client;
        public String OriginalState;
        public String ResidenceType;
    }

    global class HWResponse {
        public Integer status;
        public String error;
        public HWPayload payload;
        public List<HWQuote> quotes;
    }

    global class HWPayload {
        public String Client;
        public String OriginalState;
        public String ResidenceType;
    }

    global class HWQuote {
        public String DealerProgramId;
        public String Product;
        public String CoverageLevel;
        public Integer ContractTermMonths;
        public Integer ValidationDays;
        public Decimal Deductible;
        public Decimal DealerCost;
        public Decimal MonthlyDealerCost;
        public String WaterWellPump;
        public String RefrigeratorIceMaker;
        public String StandAloneIceMaker;
        public String SecondaryRefrigerator;
        public String SecondaryFreezer;
        public String SwimmingPool;
        public String Spa;
        public String ClothesWasherDryer;
        public String CentralVac;
        public String GarageDoorOpener;
    }

    global class HWErrorResponse {
        public Integer status;
        public String error;
        public HWPayload payload;
        public List<Object> quotes;
    }

    // 3. Updated Error Response Method: Takes the preserved request to perfectly reflect inputs
    public static String generateErrorResponse(String msg, HWRequest req) {
        HWErrorResponse err = new HWErrorResponse();
        err.status = 400;
        err.error = msg;

        HWPayload payload = new HWPayload();

        // Echo the values from the API request
        payload.Client = req != null ? req.Client : null;

        payload.OriginalState = req != null ? req.OriginalState : null;

        payload.ResidenceType = req != null ? req.ResidenceType : null;

        err.payload = payload;
        // Injects an empty Map so that it serializes as "{}" instead of an empty list "[]"
        err.quotes = new List<Object>{ new Map<String, Object>() };
        return buildErrorResponse(err);
    }

    private static String buildErrorResponse(HWErrorResponse err) {
        JSONGenerator gen = JSON.createGenerator(false);

        gen.writeStartObject();

        gen.writeNumberField('status', err.status);

        gen.writeStringField(
            'error',
            String.isBlank(err.error) ? 'Unknown error' : err.error
        );

        gen.writeFieldName('payload');

        gen.writeStartObject();

        gen.writeStringField(
            'Client',
            String.isBlank(err.payload.Client) ? '' : err.payload.Client
        );

        gen.writeStringField(
            'OriginalState',
            String.isBlank(err.payload.OriginalState)
                ? ''
                : err.payload.OriginalState
        );

        gen.writeStringField(
            'ResidenceType',
            String.isBlank(err.payload.ResidenceType)
                ? ''
                : err.payload.ResidenceType
        );

        gen.writeEndObject();

        gen.writeFieldName('quotes');

        gen.writeStartArray();

        gen.writeStartObject();

        gen.writeEndObject();

        gen.writeEndArray();

        gen.writeEndObject();

        return gen.getAsString();
    }

    private static String buildSuccessResponse(HWResponse res) {
        JSONGenerator gen = JSON.createGenerator(false);

        gen.writeStartObject();

        gen.writeNumberField('status', res.status);

        gen.writeStringField('error', res.error);

        gen.writeFieldName('payload');

        gen.writeStartObject();

        gen.writeStringField('Client', res.payload.Client);
        gen.writeStringField('OriginalState', res.payload.OriginalState);
        gen.writeStringField('ResidenceType', res.payload.ResidenceType);

        gen.writeEndObject();

        gen.writeFieldName('quotes');

        gen.writeStartArray();

        for (HWQuote q : res.quotes) {
            gen.writeStartObject();

            gen.writeStringField('DealerProgramId', safeStr(q.DealerProgramId));

            gen.writeStringField('Product', safeStr(q.Product));

            gen.writeStringField('CoverageLevel', safeStr(q.CoverageLevel));

            gen.writeNumberField(
                'ContractTermMonths',
                q.ContractTermMonths == null ? 0 : q.ContractTermMonths
            );

            gen.writeNumberField(
                'ValidationDays',
                q.ValidationDays == null ? 0 : q.ValidationDays
            );

            gen.writeNumberField(
                'Deductible',
                q.Deductible == null ? 0 : q.Deductible
            );

            gen.writeNumberField(
                'DealerCost',
                q.DealerCost == null ? 0 : q.DealerCost
            );

            gen.writeNumberField(
                'MonthlyDealerCost',
                q.MonthlyDealerCost == null ? 0 : q.MonthlyDealerCost
            );

            gen.writeStringField('WaterWellPump', safeStr(q.WaterWellPump));

            gen.writeStringField(
                'RefrigeratorIceMaker',
                safeStr(q.RefrigeratorIceMaker)
            );

            gen.writeStringField(
                'StandAloneIceMaker',
                safeStr(q.StandAloneIceMaker)
            );

            gen.writeStringField(
                'SecondaryRefrigerator',
                safeStr(q.SecondaryRefrigerator)
            );

            gen.writeStringField(
                'SecondaryFreezer',
                safeStr(q.SecondaryFreezer)
            );

            gen.writeStringField('SwimmingPool', safeStr(q.SwimmingPool));

            gen.writeStringField('Spa', safeStr(q.Spa));

            gen.writeStringField(
                'ClothesWasherDryer',
                safeStr(q.ClothesWasherDryer)
            );

            gen.writeStringField('CentralVac', safeStr(q.CentralVac));

            gen.writeStringField(
                'GarageDoorOpener',
                safeStr(q.GarageDoorOpener)
            );

            gen.writeEndObject();
        }

        gen.writeEndArray();

        gen.writeEndObject();

        return gen.getAsString();
    }

    private static String safeStr(String val) {
        return val == null ? '' : val;
    }

    public static void stateSetLookup(
        HWRequest req,
        Decimal defaultValidationDays
    ) {
        if (stateSetMatrixSet.isEmpty()) {
            throw new HWValidationException(
                'Quote Request Failed: State ' +
                    req.OriginalState +
                    ' is not on the State Set.'
            );
        }

        DateTime nowDt = System.now();
        List<CalculationMatrix> stateSetMatrixRec = [
            SELECT
                Id,
                UniqueName,
                (
                    SELECT Id
                    FROM CalculationMatrixVersions
                    WHERE
                        IsEnabled = TRUE
                        AND (EndDateTime = NULL
                        OR EndDateTime > :nowDt)
                    ORDER BY Rank ASC, StartDateTime DESC
                    LIMIT 1
                )
            FROM CalculationMatrix
            WHERE UniqueName IN :stateSetMatrixSet
        ];
        // System.debug('StateSet Matrix = ' + QuoteServiceHome.stateSetMatrixSet);

        if (stateSetMatrixRec.isEmpty()) {
            throw new HWValidationException(
                'Quote Request Failed: State ' +
                    req.OriginalState +
                    ' is not on the State Set.'
            );
        }

        for (CalculationMatrix matrix : stateSetMatrixRec) {
            if (matrix.CalculationMatrixVersions.isEmpty()) {
                throw new HWValidationException(
                    'Quote Request Failed: State ' +
                        req.OriginalState +
                        ' is not on the State Set.'
                );
            }

            String versionId = matrix.CalculationMatrixVersions[0].Id;

            String responseBody = ContractUtility.fetchLookupTableRows(
                matrix.Id,
                versionId
            );
            // System.debug('******** RESPONSE BODY ********');
            // System.debug(responseBody);

            Map<String, Object> jsonMap = (Map<String, Object>) JSON.deserializeUntyped(
                responseBody
            );
            // System.debug('******** JSON MAP ********');
            // System.debug(jsonMap);

            List<Object> rows = (List<Object>) jsonMap.get('rows');

            // System.debug('******** ROWS ********');
            // System.debug(rows);

            Boolean isActive = false;
            Boolean stateFound = false;

            if (rows != null) {
                for (Object data : rows) {
                    Map<String, Object> row = (Map<String, Object>) data;

                    Map<String, Object> rowData = (Map<String, Object>) row.get(
                        'rowData'
                    );

                    String stateFromMatrix = String.valueOf(
                        rowData.get('State')
                    );

                    Object activeVal = rowData.get('Active');

                    if (
                        stateFromMatrix != null &&
                        req.OriginalState != null &&
                        stateFromMatrix.trim()
                            .equalsIgnoreCase(req.OriginalState.trim())
                    ) {
                        stateFound = true;

                        if (
                            activeVal != null &&
                            (Boolean.valueOf(activeVal) ||
                            String.valueOf(activeVal).equalsIgnoreCase('true'))
                        ) {
                            isActive = true;

                            // Read Carrier from State Set
                            if (rowData.containsKey('Carrier')) {
                                hwMap.put(
                                    'InsuranceCarrier',
                                    String.valueOf(rowData.get('Carrier'))
                                );
                            }

                            // System.debug('StateSet Row = ' + JSON.serializePretty(rowData));
                            // System.debug('Carrier from State Set = ' + rowData.get('Carrier'));
                            // System.debug('Saved in hwMap = ' + hwMap.get('InsuranceCarrier'));

                            break;
                        }
                    }
                }
            }

            if (!stateFound) {
                throw new HWValidationException(
                    'Quote Request Failed: State ' +
                        req.OriginalState +
                        ' is not on the State Set.'
                );
            }

            if (!isActive) {
                throw new HWValidationException(
                    'Quote Request Failed: State ' +
                        req.OriginalState +
                        ' is inactive or restricted.'
                );
            }
        }

        List<String> dealerIds = new List<String>(responseMap.keySet());

        dealerIds.sort();

        for (String key : dealerIds) {
            if (!responseMap.get(key).containsKey('ValidationDays')) {
                responseMap.get(key)
                    .put(
                        'ValidationDays',
                        String.valueOf(defaultValidationDays)
                    );
            }
        }
    }
}