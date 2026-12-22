/**
 * REST Resource class for executing quote requests
 * This class exposes a POST endpoint to quote requests
 * and returns a processed response.
 */
@RestResource(UrlMapping='/QuoteRequestService/*')
global class QuoteService {
    public static Map<String, Map<String, String>> responseMap = new Map<String, Map<String, String>>();
    public static Map<String, List<Map<String, String>>> responseMapList = new Map<String, List<Map<String, String>>>();
    public static Map<String, String> vehicleMap = new Map<String, String>();
    public static RestRequest request = RestContext.request;

    @TestVisible
    private static Quote_Client_Config__mdt clientConfig;

    @TestVisible
    private static String testMatrixNameOverride = '';

    @TestVisible
    private static Map<String, Id> testVersionIdByMatrixName;

    @TestVisible
    private static Map<Id, List<CalculationMatrixRow>> testRowsByVersionId;

    @TestVisible
    private static List<Quote_Client_Config__mdt> testClientConfigsOverride;

    @TestVisible
    private static List<DecisionMatrixMapping__mdt> testMatrixMappingsOverride;

    private class MatrixRef {
        Id matrixId;
        Id versionId;
        MatrixRef(Id matrixId, Id versionId) {
            this.matrixId = matrixId;
            this.versionId = versionId;
        }
    }

    private static final String NO_QUOTES_ERROR = 'No quotes available for the requested criteria.';
    private static final String UNEXPECTED_ERROR = 'An unexpected error occurred during processing.';

    private static void resetTransactionState() {
        responseMap.clear();
        responseMapList.clear();
        vehicleMap.clear();
        clientConfig = null;
    }

    private static Map<String, MatrixRef> getActiveMatrixRefsByUniqueName(Set<String> uniqueNames) {
        Map<String, MatrixRef> refsByName = new Map<String, MatrixRef>();
        if (uniqueNames == null || uniqueNames.isEmpty()) {
            return refsByName;
        }

        if (Test.isRunningTest() && testVersionIdByMatrixName != null) {
            for (String name : uniqueNames) {
                if (testVersionIdByMatrixName.containsKey(name) && testVersionIdByMatrixName.get(name) != null) {
                    Id vId = testVersionIdByMatrixName.get(name);
                    refsByName.put(name, new MatrixRef(vId, vId));
                }
            }
            return refsByName;
        }

        DateTime nowDt = System.now();
        for (CalculationMatrix matrixRecord : [
            SELECT Id, UniqueName,
                (SELECT Id
                 FROM CalculationMatrixVersions
                 WHERE IsEnabled = TRUE
                 AND (EndDateTime = NULL OR EndDateTime > :nowDt)
                 ORDER BY Rank ASC, StartDateTime DESC, LastModifiedDate DESC
                 LIMIT 1)
            FROM CalculationMatrix
            WHERE UniqueName IN :uniqueNames
        ]) {
            if (!matrixRecord.CalculationMatrixVersions.isEmpty()) {
                refsByName.put(
                    matrixRecord.UniqueName,
                    new MatrixRef(matrixRecord.Id, matrixRecord.CalculationMatrixVersions[0].Id)
                );
            }
        }
        return refsByName;
    }

    private static List<CalculationMatrixRow> getTestRows(Set<Id> versionIds) {
        List<CalculationMatrixRow> rows = new List<CalculationMatrixRow>();
        if (testRowsByVersionId == null || versionIds == null) {
            return rows;
        }
        for (Id vId : versionIds) {
            if (testRowsByVersionId.containsKey(vId) && testRowsByVersionId.get(vId) != null) {
                rows.addAll(testRowsByVersionId.get(vId));
            }
        }
        return rows;
    }

    /**
     * Executes quote request
     * This method is invoked via an HTTP POST request.
     */
    @HttpPost
    global static void processQuoteRequest() {
        RestRequest activeRequest = RestContext.request != null ? RestContext.request : request;
        RestResponse response = RestContext.response;
        QuoteService.EnduranceRequest requestObj;
        String responseStr = '';

        resetTransactionState();

        try {
            if (activeRequest == null || activeRequest.requestBody == null) {
                throw new QuoteConfigurationException('Null value received for required field');
            }

            requestObj = (QuoteService.EnduranceRequest) JSON.deserialize(
                activeRequest.requestBody.toString(),
                QuoteService.EnduranceRequest.class
            );

            if (requestObj == null) {
                throw new QuoteConfigurationException('Bad Request. Please send request with correct data type.');
            }

            if (isMissingRequiredField(requestObj)) {
                throw new QuoteConfigurationException('Null value received for required field');
            }

            clientConfig = getAutoClientConfig(requestObj.Client);
            validateAutoClientConfig(clientConfig);

            String requestedUpToOrAddOn = resolveRequestedUpToOrAddOn(requestObj, activeRequest);
            QuoteService.ResponseGenerator successResponseObj;

            if (String.isBlank(requestedUpToOrAddOn)) {
                successResponseObj = generateAllQuoteRequest(requestObj);
            } else {
                successResponseObj = generateQuoteRequest(requestObj, requestedUpToOrAddOn);
            }

            if (successResponseObj == null || successResponseObj.quotes == null || successResponseObj.quotes.isEmpty()) {
                throw new QuoteConfigurationException(NO_QUOTES_ERROR);
            }

            responseStr = JSON.serialize(successResponseObj);
        } catch (QuoteConfigurationException qe) {
            responseStr = generateErrorResponse(qe.getMessage());
            QDX_LOG.error('Validation Error*****' + qe.getMessage() + '@@@@@@@@@@Line Number*******' + qe.getLineNumber());
        } catch (Exception e) {
            if (requestObj == null) {
                Map<String, Object> tempMap = parseRequestBodyMap(activeRequest);
                vehicleMap.put('VIN', String.valueOf(tempMap.get('VIN')));
                vehicleMap.put('Vehicle_Mileage_at_Contract_Inception', String.valueOf(tempMap.get('Vehicle_Mileage_at_Contract_Inception')));
                vehicleMap.put('Original_State', String.valueOf(tempMap.get('Original_State')));
                vehicleMap.put('Client', String.valueOf(tempMap.get('Client')));
                responseStr = generateErrorResponse('Bad Request. Please send request with correct data type.');
            } else if (isMissingRequiredField(requestObj)) {
                responseStr = generateErrorResponse('Null value received for required field');
            } else {
                responseStr = generateErrorResponse(UNEXPECTED_ERROR);
            }

            QDX_LOG.error('Message*****' + e.getMessage() + '@@@@@@@@@@Line Number*******' + e.getLineNumber());
        } finally {
            QDX_LOG.publish();
        }

        if (response != null) {
            response.responseBody = Blob.valueOf(responseStr);
        }
    }

    private static Boolean isMissingRequiredField(QuoteService.EnduranceRequest requestObj) {
        return String.isBlank(requestObj.VIN) ||
            requestObj.Vehicle_Mileage_at_Contract_Inception == null ||
            String.isBlank(requestObj.Original_State) ||
            String.isBlank(requestObj.Client);
    }

    private static String resolveRequestedUpToOrAddOn(
        QuoteService.EnduranceRequest requestObj,
        RestRequest activeRequest
    ) {
        if (requestObj != null && String.isNotBlank(requestObj.UpToorAddOn)) {
            return requestObj.UpToorAddOn.trim();
        }

        String paramVal = getCaseInsensitiveParam(activeRequest, 'UpToOrAddOn');
        return String.isNotBlank(paramVal) ? paramVal.trim() : null;
    }

    private static String getCaseInsensitiveParam(RestRequest activeRequest, String targetKey) {
        if (activeRequest == null || activeRequest.params == null || String.isBlank(targetKey)) {
            return null;
        }
        for (String paramKey : activeRequest.params.keySet()) {
            if (paramKey != null && paramKey.equalsIgnoreCase(targetKey)) {
                return activeRequest.params.get(paramKey);
            }
        }
        return null;
    }

    @TestVisible
    private static QuoteService.ResponseGenerator generateQuoteRequest(
        QuoteService.EnduranceRequest requestObj,
        String upToOrAddOn
    ) {
        requestObj.UpToorAddOn = upToOrAddOn;
        QuoteService.ResponseGenerator res = calculateQuotes(requestObj);
        if (res == null || res.quotes == null || res.quotes.isEmpty()) {
            throw new QuoteConfigurationException(NO_QUOTES_ERROR);
        }
        return res;
    }

    @TestVisible
    private static QuoteService.ResponseGenerator generateAllQuoteRequest(
        QuoteService.EnduranceRequest requestObj
    ) {
        String originalUpToOrAddOn = requestObj.UpToorAddOn;

        try {
            QuoteService.ResponseGenerator combinedResponse =
                calculateQuotesWithModes(requestObj, new List<String>{ 'UpTo', 'AddOn' });

            if (combinedResponse == null || combinedResponse.quotes == null || combinedResponse.quotes.isEmpty()) {
                throw new QuoteConfigurationException(NO_QUOTES_ERROR);
            }

            return combinedResponse;
        } finally {
            requestObj.UpToorAddOn = originalUpToOrAddOn;
        }
    }

    /**
     * Shared calculation method.
     * Executes the Auto Decision Matrix logic for the configured client
     * and returns the calculated quote response.
     */
    public static ResponseGenerator calculateQuotes(
        EnduranceRequest requestObj
    ) {
        if (requestObj == null) {
            throw new QuoteConfigurationException('Quote request cannot be null.');
        }

        List<String> modes = String.isNotBlank(requestObj.UpToorAddOn)
            ? new List<String>{ requestObj.UpToorAddOn.trim() }
            : new List<String>{ 'UpTo', 'AddOn' };

        return calculateQuotesWithModes(requestObj, modes);
    }

    private static ResponseGenerator calculateQuotesWithModes(
        EnduranceRequest requestObj,
        List<String> expireTypes
    ) {
        if (requestObj == null) {
            throw new QuoteConfigurationException('Quote request cannot be null.');
        }

        resetTransactionState();

        clientConfig = getAutoClientConfig(requestObj.Client);
        validateAutoClientConfig(clientConfig);

        setupWithModes(requestObj, new Set<String>(expireTypes));

        ResponseGenerator successResponseObj = new ResponseGenerator();
        Payload payload = new Payload();
        List<Quote> quotes = new List<Quote>();
        Set<String> uniqueKeys = new Set<String>();

        successResponseObj.status = 200;
        successResponseObj.error = '';

        payload.VIN = vehicleMap.get('VIN');
        payload.Vehicle_Mileage_at_Contract_Inception =
            String.isNotBlank(vehicleMap.get('Vehicle_Mileage_at_Contract_Inception'))
            ? Integer.valueOf(vehicleMap.get('Vehicle_Mileage_at_Contract_Inception'))
            : requestObj.Vehicle_Mileage_at_Contract_Inception;
        payload.Original_State = vehicleMap.get('Original_State');
        payload.Client = vehicleMap.get('Client');

        Integer defaultValidationDays = clientConfig.Default_Validation_Days__c != null
            ? Integer.valueOf(String.valueOf(clientConfig.Default_Validation_Days__c))
            : 0;

        // Preserve requested expireType ordering (e.g. UpTo rows before AddOn rows when both are requested)
        for (String expireTypeOrder : expireTypes) {
            String normalizedOrder = expireTypeOrder == null ? '' : expireTypeOrder.trim();

            for (String key : responseMap.keySet()) {
                if (!responseMapList.containsKey(key)) {
                    continue;
                }

                Map<String, String> dealerData = responseMap.get(key);
                Decimal surchargeCost = parseDecimalOrZero(dealerData.get('SurchargeCost'));
                Integer validationDays = parseIntegerOrDefault(dealerData.get('ValidationDays'), defaultValidationDays);
                Integer validationMiles = parseIntegerOrDefault(dealerData.get('ValidationMiles'), 0);

                for (Map<String, String> innerMap : responseMapList.get(key)) {
                    String rowExpire = safeString(innerMap.get('ExpiryType RateCost')).trim();
                    if (
                        expireTypes.size() > 1 &&
                        String.isNotBlank(rowExpire) &&
                        !rowExpire.equalsIgnoreCase(normalizedOrder)
                    ) {
                        continue;
                    }

                    Decimal baseReserve = parseDecimalOrZero(
                        String.isNotBlank(innerMap.get('BaseReserve RateCost'))
                            ? innerMap.get('BaseReserve RateCost')
                            : innerMap.get('BasePrice RateCost')
                    );

                    // Prefer per-row allocation metadata populated by allocationCostLookup;
                    // fall back to dealer-level responseMap for backwards compatibility.
                    String allocationAmountStr = innerMap.containsKey('Allocation Amount')
                        ? innerMap.get('Allocation Amount')
                        : dealerData.get('Allocation Amount');
                    Decimal allocationAmount = parseDecimalOrZero(allocationAmountStr);

                    String useCommissionFlag = innerMap.containsKey('Commission')
                        ? innerMap.get('Commission')
                        : dealerData.get('Commission');
                    String usePremiumTaxFlag = innerMap.containsKey('Premium Tax')
                        ? innerMap.get('Premium Tax')
                        : dealerData.get('Premium Tax');

                    Decimal commission = 0;
                    Decimal premiumTax = 0;

                    if (
                        'true'.equalsIgnoreCase(useCommissionFlag) &&
                        String.isNotBlank(innerMap.get('Commission RateCost'))
                    ) {
                        Decimal rowCommission = parseDecimalOrZero(innerMap.get('Commission RateCost'));
                        if (rowCommission > 0) {
                            commission = rowCommission;
                        }
                    }

                    if (
                        'true'.equalsIgnoreCase(usePremiumTaxFlag) &&
                        String.isNotBlank(innerMap.get('PremiumTax RateCost'))
                    ) {
                        Decimal rowPremiumTax = parseDecimalOrZero(innerMap.get('PremiumTax RateCost'));
                        if (rowPremiumTax > 0) {
                            premiumTax = rowPremiumTax;
                        }
                    }

                    Decimal optionCost = parseDecimalOrZero(innerMap.get('Option Cost'));
                    Decimal netDealerCost =
                        baseReserve +
                        surchargeCost +
                        optionCost +
                        allocationAmount +
                        commission +
                        premiumTax;

                    innerMap.put('Net_Dealer_Cost', String.valueOf(netDealerCost));
                    innerMap.put('Net_Dealer_Cost_Divide_By_12', String.valueOf(netDealerCost / 12));

                    Quote quote = new Quote();
                    quote.Dealer_Program_Id = key;
                    quote.Product = dealerData.get('Product');
                    quote.Coverage_Level = dealerData.get('CoverageLevel');
                    quote.New_Or_Used = dealerData.get('PurchaseType');
                    quote.Contract_Term_Months = parseIntegerOrDefault(innerMap.get('TermMonths RateCost'), 0);
                    quote.Contract_Term_Mileage = parseIntegerOrDefault(innerMap.get('TermMiles RateCost'), 0);
                    quote.Validation_Days = validationDays;
                    quote.Validation_Miles = validationMiles;
                    quote.Deductible = parseDecimalOrZero(innerMap.get('Deductible RateCost'))
                        .setScale(2, System.RoundingMode.HALF_UP);
                    quote.Net_Dealer_Cost = netDealerCost.setScale(2, System.RoundingMode.HALF_UP);
                    quote.Net_Dealer_Cost_Divide_By_12 = (netDealerCost / 12).setScale(2, System.RoundingMode.HALF_UP);
                    quote.Surcharges = dealerData.get('Surcharges');
                    quote.Rate_Class = innerMap.get('RateClass RateCost');

                    String uniqueKey =
                        quote.Dealer_Program_Id + '-' +
                        quote.Coverage_Level + '-' +
                        rowExpire.toLowerCase() + '-' +
                        quote.Contract_Term_Months + '-' +
                        quote.Contract_Term_Mileage + '-' +
                        quote.Deductible + '-' +
                        quote.Rate_Class;

                    if (!uniqueKeys.contains(uniqueKey)) {
                        quotes.add(quote);
                        uniqueKeys.add(uniqueKey);
                    }
                }
            }
        }

        successResponseObj.payload = payload;
        successResponseObj.quotes = quotes;

        return successResponseObj;
    }

    private static Map<String, Object> parseRequestBodyMap(RestRequest activeRequest) {
        if (activeRequest == null || activeRequest.requestBody == null) {
            return new Map<String, Object>();
        }
        String rawBody = activeRequest.requestBody.toString();
        if (String.isBlank(rawBody)) {
            return new Map<String, Object>();
        }
        try {
            Object parsed = JSON.deserializeUntyped(rawBody);
            if (parsed instanceof Map<String, Object>) {
                return (Map<String, Object>) parsed;
            }
        } catch (Exception ex) {
            // Fall back to empty payload map if request body is not valid JSON
        }
        return new Map<String, Object>();
    }

    public static String generateErrorResponse(String errorMessage) {
        RestRequest activeRequest = RestContext.request != null ? RestContext.request : request;
        QuoteService.ErrorResponseGenerator errorResponseObj = new QuoteService.ErrorResponseGenerator();
        QuoteService.ErrorPayload errorPayload = new QuoteService.ErrorPayload();

        Map<String, Object> tempMap = parseRequestBodyMap(activeRequest);
        errorPayload.VIN = tempMap.get('VIN') == null ? null : String.valueOf(tempMap.get('VIN'));
        errorPayload.Vehicle_Mileage_at_Contract_Inception = tempMap.get('Vehicle_Mileage_at_Contract_Inception');
        errorPayload.Original_State = tempMap.get('Original_State') == null ? null : String.valueOf(tempMap.get('Original_State'));
        errorPayload.Client = tempMap.get('Client') == null ? null : String.valueOf(tempMap.get('Client'));
        errorResponseObj.status = 400;
        errorResponseObj.error = String.isBlank(errorMessage) ? 'Unknown error' : errorMessage;
        errorResponseObj.payload = errorPayload;
        errorResponseObj.quotes = new List<QuoteService.Errorquotes>();

        return JSON.serialize(errorResponseObj);
    }

    private static Quote_Client_Config__mdt getAutoClientConfig(String clientName) {
        if (String.isBlank(clientName)) {
            return null;
        }

        String normalizedClient = clientName.trim();
        List<Quote_Client_Config__mdt> configs =
            (Test.isRunningTest() && testClientConfigsOverride != null)
            ? testClientConfigsOverride
            : Quote_Client_Config__mdt.getAll().values();
        for (Quote_Client_Config__mdt config : configs) {
            if (
                config.Active__c &&
                config.Auto_Enabled__c &&
                String.isNotBlank(config.Client_Name__c) &&
                config.Client_Name__c.trim().equalsIgnoreCase(normalizedClient)
            ) {
                return config;
            }
        }

        return null;
    }

    private static void validateAutoClientConfig(Quote_Client_Config__mdt config) {
        if (config == null) {
            throw new QuoteConfigurationException('Unsupported or inactive client, or Auto quote service is not enabled for client.');
        }

        if (String.isBlank(config.Auto_Dealer_Lookup_Matrix__c)) {
            throw new QuoteConfigurationException('Auto Dealer Lookup Matrix is not configured for client.');
        }

        if (String.isBlank(config.Auto_State_Set_Guide_Matrix__c)) {
            throw new QuoteConfigurationException('Auto State Set Guide Matrix is not configured for client.');
        }

        if (String.isBlank(config.Auto_Coverage_Matrix__c)) {
            throw new QuoteConfigurationException('Auto Coverage Matrix is not configured for client.');
        }
    }

    /**
     * Main setup method that invokes lookup steps to populate responseMap and responseMapList.
     */
    public static Void setup(QuoteService.EnduranceRequest requestObj) {
        Set<String> expireTypes = String.isNotBlank(requestObj != null ? requestObj.UpToorAddOn : null)
            ? new Set<String>{ requestObj.UpToorAddOn.trim() }
            : new Set<String>{ 'UpTo', 'AddOn' };
        setupWithModes(requestObj, expireTypes);
    }

    private static void setupWithModes(QuoteService.EnduranceRequest requestObj, Set<String> expireTypes) {
        if (clientConfig == null) {
            clientConfig = getAutoClientConfig(requestObj.Client);
            validateAutoClientConfig(clientConfig);
        }

        List<String> squishVins = VinUtility.createAllSquishVINs(requestObj.VIN);
        String squishedVin = squishVins.isEmpty() ? null : squishVins[0];

        vehicleMap.put('VIN', requestObj.VIN);
        vehicleMap.put('Vehicle_Mileage_at_Contract_Inception', String.valueOf(requestObj.Vehicle_Mileage_at_Contract_Inception));
        vehicleMap.put('Original_State', requestObj.Original_State);
        vehicleMap.put('Option_1', safeString(requestObj.Option_1));
        vehicleMap.put('Client', requestObj.Client);

        if (!squishVins.isEmpty()) {
            List<Vin_Detail__c> vinDetails = [
                SELECT Id, VIN_SIGNI_PATTRN_MASK__c, MDL_YR__c, ENG_ASP_TRBL_CHGR_CD__c,
                       ENG_ASP_SUP_CHGR_CD__c, ENG_FUEL_DESC__c, DRV_TYP_CD__c, TRK_TNG_RAT_CD__c
                FROM Vin_Detail__c
                WHERE VIN_SIGNI_PATTRN_MASK__c IN :squishVins
            ];

            Vin_Detail__c matchedDetail = pickMostSpecificVinDetail(vinDetails, squishVins);
            if (matchedDetail != null) {
                squishedVin = matchedDetail.VIN_SIGNI_PATTRN_MASK__c;
                vehicleMap.put('vinDetailId', matchedDetail.Id);
                vehicleMap.put('MakeYear', matchedDetail.MDL_YR__c);
                vehicleMap.put('Is Turbocharged?', matchedDetail.ENG_ASP_TRBL_CHGR_CD__c == true ? 'Turbo' : '');
                vehicleMap.put('Is Supercharged?', matchedDetail.ENG_ASP_SUP_CHGR_CD__c == true ? 'Supercharger' : '');
                vehicleMap.put('Fuel', matchedDetail.ENG_FUEL_DESC__c);
                String tonnageCode = safeString(matchedDetail.TRK_TNG_RAT_CD__c).trim().toUpperCase();
                if (tonnageCode == 'D' || tonnageCode == 'E' || tonnageCode == 'F') {
                    vehicleMap.put('Is Over One Ton?', '1 Ton');
                }
                String driveTrainVal = matchedDetail.DRV_TYP_CD__c;
                if (driveTrainVal != null) {
                    if (driveTrainVal == '4WD' || driveTrainVal == '4FD' || driveTrainVal == '4RD') {
                        vehicleMap.put('Drivetrain', '4WD');
                    } else if (driveTrainVal == '4AWD' || driveTrainVal == 'AWD') {
                        vehicleMap.put('Drivetrain', 'AWD');
                    }
                }
            }
        }
        vehicleMap.put('squishVin', squishedVin);

        dealerCodeLookup(requestObj.Client);
        vehicleClassLookup();
        stateSetLookup(requestObj.Client);
        rateCostLookupForModes(expireTypes);
        surchargeSetLookup();
        optionSetLookup();
        callCoverageLevelDM();
        if (clientConfig.Auto_Allocation_Enabled__c) {
            allocationCostLookup(requestObj.Client);
        }
    }

    private static Vin_Detail__c pickMostSpecificVinDetail(List<Vin_Detail__c> vinDetails, List<String> squishPriority) {
        if (vinDetails == null || vinDetails.isEmpty()) {
            return null;
        }
        Map<String, Vin_Detail__c> byMask = new Map<String, Vin_Detail__c>();
        for (Vin_Detail__c detail : vinDetails) {
            if (!byMask.containsKey(detail.VIN_SIGNI_PATTRN_MASK__c)) {
                byMask.put(detail.VIN_SIGNI_PATTRN_MASK__c, detail);
            }
        }
        for (String mask : squishPriority) {
            if (byMask.containsKey(mask)) {
                return byMask.get(mask);
            }
        }
        return vinDetails[0];
    }

    /**
     * Queries dealer code lookup DM and populates responseMap for the configured client.
     */
    public static Void dealerCodeLookup(String client) {
        if (clientConfig == null) {
            clientConfig = getAutoClientConfig(client);
            validateAutoClientConfig(clientConfig);
        }

        Map<String, MatrixRef> matrices = getActiveMatrixRefsByUniqueName(
            new Set<String>{ clientConfig.Auto_Dealer_Lookup_Matrix__c }
        );
        MatrixRef dealerLookupRef = matrices.get(clientConfig.Auto_Dealer_Lookup_Matrix__c);

        if (dealerLookupRef == null) {
            throw new QuoteConfigurationException(
                'Configured Auto Dealer Lookup Matrix or its active version was not found.'
            );
        }

        String responseBody = ContractUtility.fetchLookupTableRows(
            dealerLookupRef.matrixId,
            dealerLookupRef.versionId
        );

        Map<String, Object> jsonMap = (Map<String, Object>) JSON.deserializeUntyped(responseBody);
        List<Object> rows = jsonMap != null ? (List<Object>) jsonMap.get('rows') : null;
        String normalizedClient = client == null ? '' : client.trim();

        if (rows != null && !rows.isEmpty()) {
            for (Object data : rows) {
                Map<String, Object> row = (Map<String, Object>) data;
                Map<String, Object> rowData = row != null ? (Map<String, Object>) row.get('rowData') : null;
                if (rowData == null) {
                    continue;
                }

                String matrixClient = rowData.get('Client') == null
                    ? ''
                    : String.valueOf(rowData.get('Client')).trim();

                if (!matrixClient.equalsIgnoreCase(normalizedClient)) {
                    continue;
                }

                String dealerProgramId = safeString(rowData.get('DealerProgramId'));
                if (String.isBlank(dealerProgramId)) {
                    continue;
                }

                Map<String, String> columntoData = new Map<String, String>();
                columntoData.put('ClientAllocationTables', safeString(rowData.get('ClientAllocationTables')));
                columntoData.put('RateSet', safeString(rowData.get('RateSet')));
                columntoData.put('CoverageLevel', safeString(rowData.get('CoverageLevel')));
                columntoData.put('ClassGuide', safeString(rowData.get('ClassGuide')));
                columntoData.put('OptionSets', safeString(rowData.get('OptionSets')));
                columntoData.put('Product', safeString(rowData.get('Product')));
                columntoData.put('SurchargeSets', safeString(rowData.get('SurchargeSets')));
                columntoData.put('StateSet', safeString(rowData.get('StateSet')));

                responseMap.put(dealerProgramId, columntoData);
            }
        }

        if (responseMap.isEmpty()) {
            throw new QuoteConfigurationException(
                'No dealer programs found for the supplied client.'
            );
        }
    }

    /**
     * Queries VIN Class object and populates responseMap with vehicle class per dealer program.
     */
    public static Void vehicleClassLookup() {
        String squishVin = vehicleMap.get('squishVin');
        String vinDetailId = vehicleMap.get('vinDetailId');
        if ((String.isBlank(squishVin) && String.isBlank(vinDetailId)) || responseMap.isEmpty()) {
            return;
        }

        Map<String, String> dealerCodetoClassGuide = new Map<String, String>();
        Set<String> classGuideNames = new Set<String>();
        for (String dealerCode : responseMap.keySet()) {
            String classGuide = responseMap.get(dealerCode).get('ClassGuide');
            if (String.isNotBlank(classGuide)) {
                dealerCodetoClassGuide.put(dealerCode, classGuide);
                classGuideNames.add(classGuide);
            }
        }

        if (classGuideNames.isEmpty()) {
            return;
        }

        List<VIN_Class__c> vinClasses = String.isNotBlank(vinDetailId)
            ? [
                SELECT Id, Class__c, Class_Guide_Name__c
                FROM VIN_Class__c
                WHERE Squish_VIN__c = :vinDetailId
                AND Class_Guide_Name__c IN :classGuideNames
            ]
            : [
                SELECT Id, Class__c, Class_Guide_Name__c
                FROM VIN_Class__c
                WHERE Squish_VIN__r.VIN_SIGNI_PATTRN_MASK__c = :squishVin
                AND Class_Guide_Name__c IN :classGuideNames
            ];

        for (VIN_Class__c vinClass : vinClasses) {
            for (String dealerCode : dealerCodetoClassGuide.keySet()) {
                String expectedGuide = dealerCodetoClassGuide.get(dealerCode);
                if (expectedGuide != null && expectedGuide.equalsIgnoreCase(vinClass.Class_Guide_Name__c)) {
                    responseMap.get(dealerCode).put('class', vinClass.Class__c);
                }
            }
        }
    }

    /**
     * Queries state set guide DM and each dealer program's state set DM, validates active state,
     * and populates Carrier on eligible dealer programs in responseMap.
     */
    public static Void stateSetLookup(String client) {
        if (responseMap.isEmpty()) {
            return;
        }

        if (clientConfig == null) {
            clientConfig = getAutoClientConfig(client);
            validateAutoClientConfig(clientConfig);
        }

        Map<String, MatrixRef> guideMatrices = getActiveMatrixRefsByUniqueName(
            new Set<String>{ clientConfig.Auto_State_Set_Guide_Matrix__c }
        );
        MatrixRef stateSetGuideRef = guideMatrices.get(clientConfig.Auto_State_Set_Guide_Matrix__c);

        if (stateSetGuideRef == null) {
            throw new QuoteConfigurationException(
                'Configured Auto State Set Guide Matrix or its active version was not found.'
            );
        }

        String responseBody = ContractUtility.fetchLookupTableRows(
            stateSetGuideRef.matrixId,
            stateSetGuideRef.versionId
        );
        Map<String, Object> jsonMap = (Map<String, Object>) JSON.deserializeUntyped(responseBody);
        List<Object> guideRows = jsonMap != null ? (List<Object>) jsonMap.get('rows') : null;

        String normalizedClient = client == null ? '' : client.trim();
        Map<String, String> prodCovToStateSet = new Map<String, String>();
        String clientDefaultStateSet;

        if (guideRows != null) {
            for (Object data : guideRows) {
                Map<String, Object> row = (Map<String, Object>) data;
                Map<String, Object> rowData = row != null ? (Map<String, Object>) row.get('rowData') : null;
                if (rowData == null) {
                    continue;
                }

                String rowClient = safeString(rowData.get('Client'));
                if (String.isNotBlank(rowClient) && !rowClient.trim().equalsIgnoreCase(normalizedClient)) {
                    continue;
                }

                String stateSetTable = safeString(rowData.get('StateSet'));
                if (String.isBlank(stateSetTable)) {
                    continue;
                }

                String rowProduct = safeString(rowData.get('Product'));
                String rowCoverage = safeString(rowData.get('CoverageLevel'));
                if (String.isNotBlank(rowProduct) || String.isNotBlank(rowCoverage)) {
                    String prodCovKey = buildProductCoverageKey(rowProduct, rowCoverage);
                    prodCovToStateSet.put(prodCovKey, stateSetTable.trim());
                } else if (String.isBlank(clientDefaultStateSet)) {
                    clientDefaultStateSet = stateSetTable.trim();
                }
            }
        }

        Map<String, List<String>> dealerCodeToCandidates = new Map<String, List<String>>();
        Set<String> allCandidateMatrixNames = new Set<String>();

        for (String dealerCode : responseMap.keySet()) {
            Map<String, String> dealerData = responseMap.get(dealerCode);
            String prodCovKey = buildProductCoverageKey(dealerData.get('Product'), dealerData.get('CoverageLevel'));
            String stateSetTable = prodCovToStateSet.containsKey(prodCovKey)
                ? prodCovToStateSet.get(prodCovKey)
                : (String.isNotBlank(dealerData.get('StateSet')) ? dealerData.get('StateSet').trim() : clientDefaultStateSet);

            if (String.isBlank(stateSetTable)) {
                continue;
            }

            List<String> candidates = resolveCandidateMatrixNames(stateSetTable, '');
            if (!candidates.isEmpty()) {
                dealerCodeToCandidates.put(dealerCode, candidates);
                allCandidateMatrixNames.addAll(candidates);
            }
        }

        String requestedState = vehicleMap.get('Original_State');
        String normalizedState = requestedState == null ? '' : requestedState.trim();

        if (allCandidateMatrixNames.isEmpty() || String.isBlank(normalizedState)) {
            throw new QuoteConfigurationException(
                'Quote Request Failed: State ' + requestedState + ' is not on the State Set.'
            );
        }

        Map<String, MatrixRef> stateMatrices = getActiveMatrixRefsByUniqueName(allCandidateMatrixNames);
        Map<String, String> matrixNameToVersionId = new Map<String, String>();
        Set<Id> versionIds = new Set<Id>();

        for (String matrixName : stateMatrices.keySet()) {
            MatrixRef matrixRef = stateMatrices.get(matrixName);
            if (matrixRef != null && matrixRef.versionId != null) {
                matrixNameToVersionId.put(matrixName, matrixRef.versionId);
                versionIds.add(matrixRef.versionId);
            }
        }

        if (versionIds.isEmpty()) {
            throw new QuoteConfigurationException(
                'Quote Request Failed: State ' + requestedState + ' is not on the State Set.'
            );
        }

        Map<Id, Boolean> versionStateFound = new Map<Id, Boolean>();
        Map<Id, Boolean> versionStateActive = new Map<Id, Boolean>();
        Map<Id, String> versionCarrier = new Map<Id, String>();
        String quotedState = '"' + normalizedState + '"';

        if (Test.isRunningTest() && testRowsByVersionId != null) {
            for (CalculationMatrixRow matrixRecord : getTestRows(versionIds)) {
                processStateMatrixRow(matrixRecord, quotedState, normalizedState, versionStateFound, versionStateActive, versionCarrier);
            }
        } else {
            for (CalculationMatrixRow matrixRecord : [
                SELECT InputData, OutputData, CalculationMatrixVersionId
                FROM CalculationMatrixRow
                WHERE CalculationMatrixVersionId IN :versionIds
            ]) {
                processStateMatrixRow(matrixRecord, quotedState, normalizedState, versionStateFound, versionStateActive, versionCarrier);
            }
        }

        Boolean anyStateFound = false;
        Boolean anyStateActive = false;
        Set<String> inactiveDealerCodes = new Set<String>();

        for (String dealerCode : responseMap.keySet()) {
            List<String> candidates = dealerCodeToCandidates.get(dealerCode);
            Id chosenVersionId;
            if (candidates != null) {
                for (String candidate : candidates) {
                    if (matrixNameToVersionId.containsKey(candidate)) {
                        chosenVersionId = Id.valueOf(matrixNameToVersionId.get(candidate));
                        break;
                    }
                }
            }

            if (chosenVersionId == null) {
                inactiveDealerCodes.add(dealerCode);
                continue;
            }

            Boolean stateFound = versionStateFound.get(chosenVersionId) == true;
            Boolean stateActive = versionStateActive.get(chosenVersionId) == true;

            if (stateFound) {
                anyStateFound = true;
            }

            if (stateFound && stateActive) {
                anyStateActive = true;
                String carrier = versionCarrier.get(chosenVersionId);
                if (String.isNotBlank(carrier)) {
                    responseMap.get(dealerCode).put('Carrier', carrier);
                }
            } else {
                inactiveDealerCodes.add(dealerCode);
            }
        }

        for (String inactiveCode : inactiveDealerCodes) {
            responseMap.remove(inactiveCode);
        }

        if (!anyStateFound || responseMap.isEmpty()) {
            if (anyStateFound && !anyStateActive) {
                throw new QuoteConfigurationException(
                    'Quote Request Failed: State ' + requestedState + ' is inactive or restricted.'
                );
            }
            throw new QuoteConfigurationException(
                'Quote Request Failed: State ' + requestedState + ' is not on the State Set.'
            );
        }
    }

    private static void processStateMatrixRow(
        CalculationMatrixRow matrixRecord,
        String quotedState,
        String normalizedState,
        Map<Id, Boolean> versionStateFound,
        Map<Id, Boolean> versionStateActive,
        Map<Id, String> versionCarrier
    ) {
        if (String.isBlank(matrixRecord.InputData) || !matrixRecord.InputData.containsIgnoreCase(quotedState)) {
            return;
        }

        Map<String, Object> rowInputData = (Map<String, Object>) JSON.deserializeUntyped(matrixRecord.InputData);
        if (rowInputData == null) {
            return;
        }

        String rowState = safeString(rowInputData.get('State'));
        if (String.isNotBlank(rowState) && rowState.trim().equalsIgnoreCase(normalizedState)) {
            versionStateFound.put(matrixRecord.CalculationMatrixVersionId, true);
            Object activeVal = rowInputData.get('Active');
            if (activeVal != null && (Boolean.valueOf(activeVal) || String.valueOf(activeVal).trim().equalsIgnoreCase('true'))) {
                versionStateActive.put(matrixRecord.CalculationMatrixVersionId, true);
                if (String.isNotBlank(matrixRecord.OutputData)) {
                    Map<String, Object> rowData = (Map<String, Object>) JSON.deserializeUntyped(matrixRecord.OutputData);
                    if (rowData != null) {
                        versionCarrier.put(matrixRecord.CalculationMatrixVersionId, safeString(rowData.get('Carrier')));
                    }
                }
            }
        }
    }

    /**
     * Queries metadata records and returns the matching DecisionMatrixMapping__mdt record.
     */
    public static DecisionMatrixMapping__mdt fetchMetadatabyTableName(String tableName, String coverageLevel) {
        List<DecisionMatrixMapping__mdt> matches = fetchAllMetadataMatches(tableName, coverageLevel);
        return matches.isEmpty() ? new DecisionMatrixMapping__mdt() : matches[0];
    }

    /**
     * Queries metadata records and returns all matching DecisionMatrixMapping__mdt records.
     */
    public static List<DecisionMatrixMapping__mdt> fetchAllMetadataMatches(String tableName, String coverageLevel) {
        List<DecisionMatrixMapping__mdt> matches = new List<DecisionMatrixMapping__mdt>();
        if (String.isBlank(tableName)) {
            return matches;
        }

        String normalizedTable = tableName.trim();
        String normalizedCoverage = String.isBlank(coverageLevel) ? null : coverageLevel.trim();

        List<DecisionMatrixMapping__mdt> allMappings =
            (Test.isRunningTest() && testMatrixMappingsOverride != null)
            ? testMatrixMappingsOverride
            : DecisionMatrixMapping__mdt.getAll().values();
        for (DecisionMatrixMapping__mdt metadataObj : allMappings) {
            if (
                String.isNotBlank(metadataObj.Table_Name__c) &&
                metadataObj.Table_Name__c.trim().equalsIgnoreCase(normalizedTable)
            ) {
                if (normalizedCoverage == null) {
                    matches.add(metadataObj);
                } else if (
                    String.isNotBlank(metadataObj.Coverage_Level__c) &&
                    metadataObj.Coverage_Level__c.trim().equalsIgnoreCase(normalizedCoverage)
                ) {
                    matches.add(metadataObj);
                }
            }
        }
        return matches;
    }

    private static List<String> resolveCandidateMatrixNames(String tableName, String coverageLevel) {
        List<String> candidates = new List<String>();
        if (Test.isRunningTest() && String.isNotBlank(testMatrixNameOverride)) {
            candidates.add(testMatrixNameOverride);
            return candidates;
        }

        for (DecisionMatrixMapping__mdt mdt : fetchAllMetadataMatches(tableName, coverageLevel)) {
            if (String.isNotBlank(mdt.Decision_Matrix_Name__c) && !candidates.contains(mdt.Decision_Matrix_Name__c)) {
                candidates.add(mdt.Decision_Matrix_Name__c);
            }
        }
        return candidates;
    }

    /**
     * Queries rate set DM for a single ExpireType and populates responseMapList per dealer program.
     */
    public static Void rateCostLookup(String UpToorAddOn) {
        Set<String> expireTypes = String.isNotBlank(UpToorAddOn)
            ? new Set<String>{ UpToorAddOn.trim() }
            : new Set<String>{ 'UpTo', 'AddOn' };
        rateCostLookupForModes(expireTypes);
    }

    private static void rateCostLookupForModes(Set<String> expireTypes) {
        if (responseMap.isEmpty() || expireTypes == null || expireTypes.isEmpty()) {
            return;
        }

        String minMilesStr = vehicleMap.get('Vehicle_Mileage_at_Contract_Inception');
        String makeYearStr = vehicleMap.get('MakeYear');
        if (String.isBlank(minMilesStr) || String.isBlank(makeYearStr)) {
            throw new QuoteConfigurationException('Unable to determine vehicle mileage or model year for VIN.');
        }

        Decimal minMilesDecimal = Decimal.valueOf(minMilesStr.trim());
        Decimal yearDiffDecimal = computeVehicleAgeYears(makeYearStr);

        Set<String> normalizedExpireTypes = new Set<String>();
        for (String exp : expireTypes) {
            if (String.isNotBlank(exp)) {
                normalizedExpireTypes.add(exp.trim().toLowerCase());
            }
        }
        if (normalizedExpireTypes.isEmpty()) {
            return;
        }

        Map<String, List<String>> dealerCodeToCandidates = new Map<String, List<String>>();
        Set<String> allCandidateMatrixNames = new Set<String>();

        for (String dealerCode : responseMap.keySet()) {
            Map<String, String> dealerData = responseMap.get(dealerCode);
            // Skip programs that require a ClassGuide lookup when the VIN has no matching class
            if (String.isNotBlank(dealerData.get('ClassGuide')) && String.isBlank(dealerData.get('class'))) {
                continue;
            }

            String rateSet = dealerData.get('RateSet');
            String coverageLevel = dealerData.get('CoverageLevel');

            List<String> candidates = resolveCandidateMatrixNames(rateSet, coverageLevel);
            if (!candidates.isEmpty()) {
                dealerCodeToCandidates.put(dealerCode, candidates);
                allCandidateMatrixNames.addAll(candidates);
            }
        }

        if (allCandidateMatrixNames.isEmpty()) {
            return;
        }

        Map<Id, List<String>> versionIdToDealerCodes = resolveVersionIdToDealerCodes(
            dealerCodeToCandidates,
            allCandidateMatrixNames
        );
        if (versionIdToDealerCodes.isEmpty()) {
            return;
        }

        Map<Id, Set<String>> versionIdToRateClasses = new Map<Id, Set<String>>();
        Map<Id, Set<String>> versionIdToCoverages = new Map<Id, Set<String>>();
        for (Id vId : versionIdToDealerCodes.keySet()) {
            versionIdToRateClasses.put(vId, new Set<String>());
            versionIdToCoverages.put(vId, new Set<String>());
            for (String dealerCode : versionIdToDealerCodes.get(vId)) {
                responseMapList.put(dealerCode, new List<Map<String, String>>());
                Map<String, String> dealerData = responseMap.get(dealerCode);
                String expectedRc = safeString(dealerData.get('class')).trim().toLowerCase();
                String expectedCov = safeString(dealerData.get('CoverageLevel')).trim().toLowerCase();
                if (String.isNotBlank(expectedRc)) {
                    versionIdToRateClasses.get(vId).add(expectedRc);
                }
                if (String.isNotBlank(expectedCov)) {
                    versionIdToCoverages.get(vId).add(expectedCov);
                }
            }
        }

        // Stream CalculationMatrixRow records without eagerly parsing JSON for non-matching rows
        // to avoid Apex CPU and heap limits on large Auto rate matrices.
        if (Test.isRunningTest() && testRowsByVersionId != null) {
            for (CalculationMatrixRow matrixRecord : getTestRows(versionIdToDealerCodes.keySet())) {
                processRateMatrixRow(
                    matrixRecord,
                    normalizedExpireTypes,
                    minMilesDecimal,
                    yearDiffDecimal,
                    versionIdToDealerCodes,
                    versionIdToRateClasses,
                    versionIdToCoverages
                );
            }
        } else {
            for (CalculationMatrixRow matrixRecord : [
                SELECT InputData, OutputData, CalculationMatrixVersionId
                FROM CalculationMatrixRow
                WHERE CalculationMatrixVersionId IN :versionIdToDealerCodes.keySet()
            ]) {
                processRateMatrixRow(
                    matrixRecord,
                    normalizedExpireTypes,
                    minMilesDecimal,
                    yearDiffDecimal,
                    versionIdToDealerCodes,
                    versionIdToRateClasses,
                    versionIdToCoverages
                );
            }
        }
    }

    private static void processRateMatrixRow(
        CalculationMatrixRow matrixRecord,
        Set<String> normalizedExpireTypes,
        Decimal minMilesDecimal,
        Decimal yearDiffDecimal,
        Map<Id, List<String>> versionIdToDealerCodes,
        Map<Id, Set<String>> versionIdToRateClasses,
        Map<Id, Set<String>> versionIdToCoverages
    ) {
        String rawInput = matrixRecord.InputData;
        String rawOutput = matrixRecord.OutputData;
        if (String.isBlank(rawInput) || String.isBlank(rawOutput)) {
            return;
        }

        Id vId = matrixRecord.CalculationMatrixVersionId;
        String inputLower = rawInput.toLowerCase();

        if (!matchesAnyToken(inputLower, normalizedExpireTypes, true)) {
            return;
        }

        Set<String> expectedClasses = versionIdToRateClasses.get(vId);
        if (!expectedClasses.isEmpty() && !matchesAnyRateClassToken(inputLower, expectedClasses)) {
            return;
        }

        Set<String> expectedCovs = versionIdToCoverages.get(vId);
        if (!expectedCovs.isEmpty() && !matchesAnyToken(inputLower, expectedCovs, true)) {
            return;
        }

        Map<String, Object> rowInputData = (Map<String, Object>) JSON.deserializeUntyped(rawInput);
        if (rowInputData == null) {
            return;
        }

        String rowExpireType = safeString(rowInputData.get('ExpireType')).trim().toLowerCase();
        if (!normalizedExpireTypes.contains(rowExpireType)) {
            return;
        }

        Decimal rowMinMiles = parseDecimalNullable(rowInputData.get('MinMiles'));
        Decimal rowMinAge = parseDecimalNullable(rowInputData.get('MinAge'));
        if (
            rowMinMiles == null || rowMinAge == null ||
            minMilesDecimal < rowMinMiles || yearDiffDecimal < rowMinAge
        ) {
            return;
        }

        String rowCoverage = safeString(rowInputData.get('CoverageName')).trim();
        String rowRateClass = safeString(rowInputData.get('RateClass')).trim();

        List<String> matchingDealers = new List<String>();
        for (String dealerCode : versionIdToDealerCodes.get(vId)) {
            Map<String, String> dealerData = responseMap.get(dealerCode);
            String expectedCoverage = safeString(dealerData.get('CoverageLevel')).trim();
            String expectedRateClass = safeString(dealerData.get('class')).trim();
            if (expectedCoverage.equalsIgnoreCase(rowCoverage) && expectedRateClass.equalsIgnoreCase(rowRateClass)) {
                matchingDealers.add(dealerCode);
            }
        }

        if (matchingDealers.isEmpty()) {
            return;
        }

        Map<String, Object> rowData = (Map<String, Object>) JSON.deserializeUntyped(rawOutput);
        if (rowData == null) {
            return;
        }

        Decimal rowMaxMiles = parseDecimalNullable(rowData.get('MaxMiles'));
        Decimal rowMaxAge = parseDecimalNullable(rowData.get('MaxAge'));
        if (
            rowMaxMiles == null || rowMaxAge == null ||
            minMilesDecimal > rowMaxMiles || yearDiffDecimal > rowMaxAge
        ) {
            return;
        }

        Map<String, String> rowDataFieldsMap = new Map<String, String>();
        rowDataFieldsMap.put('MaxAge RateCost', String.valueOf(rowData.get('MaxAge')));
        rowDataFieldsMap.put('MaxMiles RateCost', String.valueOf(rowData.get('MaxMiles')));
        rowDataFieldsMap.put('BaseReserve RateCost', safeString(rowData.get('BaseReserve')));
        rowDataFieldsMap.put('BasePrice RateCost', safeString(rowData.get('BasePrice')));
        rowDataFieldsMap.put('RateCode RateCost', safeString(rowData.get('RateCode')));
        rowDataFieldsMap.put('Commission RateCost', safeString(rowData.get('Commission')));
        rowDataFieldsMap.put('PremiumTax RateCost', safeString(rowData.get('PremiumTax')));
        rowDataFieldsMap.put('ExpiryType RateCost', safeString(rowInputData.get('ExpireType')));
        rowDataFieldsMap.put('TermMonths RateCost', safeString(rowInputData.get('TermMonths')));
        rowDataFieldsMap.put('TermMiles RateCost', safeString(rowInputData.get('TermMiles')));
        rowDataFieldsMap.put('Deductible RateCost', safeString(rowInputData.get('Deductible')));
        rowDataFieldsMap.put('RateClass RateCost', safeString(rowInputData.get('RateClass')));

        for (String dealerCode : matchingDealers) {
            responseMapList.get(dealerCode).add(rowDataFieldsMap.clone());
        }
    }

    private static Boolean matchesAnyToken(String inputLower, Set<String> tokensLower, Boolean requireQuotes) {
        for (String tok : tokensLower) {
            String pattern = requireQuotes ? ('"' + tok + '"') : tok;
            if (inputLower.contains(pattern)) {
                return true;
            }
        }
        return false;
    }

    private static Boolean matchesAnyRateClassToken(String inputLower, Set<String> rateClassesLower) {
        for (String rc : rateClassesLower) {
            if (
                inputLower.contains('"' + rc + '"') ||
                inputLower.contains(': ' + rc + ',') ||
                inputLower.contains(': ' + rc + '\n') ||
                inputLower.contains(':' + rc + ',') ||
                inputLower.contains(':' + rc + '}')
            ) {
                return true;
            }
        }
        return false;
    }

    /**
     * Queries surcharge set DM and populates Surcharges and SurchargeCost per dealer program.
     */
    public static Void surchargeSetLookup() {
        if (responseMapList.isEmpty()) {
            return;
        }

        String minMilesStr = vehicleMap.get('Vehicle_Mileage_at_Contract_Inception');
        String makeYearStr = vehicleMap.get('MakeYear');
        if (String.isBlank(minMilesStr) || String.isBlank(makeYearStr)) {
            return;
        }

        Decimal minMilesDecimal = Decimal.valueOf(minMilesStr.trim());
        Decimal yearDiffDecimal = computeVehicleAgeYears(makeYearStr);

        Set<String> vehicleSurchargeFlags = buildVehicleSurchargeFlags(minMilesDecimal);

        Map<String, List<String>> dealerCodeToCandidates = new Map<String, List<String>>();
        Set<String> allCandidateMatrixNames = new Set<String>();

        for (String dealerCode : responseMapList.keySet()) {
            Map<String, String> dealerData = responseMap.get(dealerCode);
            if (dealerData == null) {
                continue;
            }

            Boolean isHealthCar = 'Health CAR'.equalsIgnoreCase(safeString(dealerData.get('Product')).trim());
            if (vehicleSurchargeFlags.isEmpty() && !isHealthCar) {
                dealerData.put('Surcharges', '');
                dealerData.put('SurchargeCost', '0');
                continue;
            }
            if (isHealthCar) {
                vehicleSurchargeFlags.add('all classes surcharge');
            }

            String surchargeSet = dealerData.get('SurchargeSets');
            if (String.isBlank(surchargeSet) || surchargeSet.trim().equalsIgnoreCase('N/A')) {
                dealerData.put('Surcharges', '');
                dealerData.put('SurchargeCost', '0');
                continue;
            }

            String coverageLevel = dealerData.get('CoverageLevel');
            List<String> candidates = resolveCandidateMatrixNames(surchargeSet, coverageLevel);
            if (candidates.isEmpty()) {
                dealerData.put('Surcharges', '');
                dealerData.put('SurchargeCost', '0');
                continue;
            }

            dealerCodeToCandidates.put(dealerCode, candidates);
            allCandidateMatrixNames.addAll(candidates);
        }

        if (allCandidateMatrixNames.isEmpty() || vehicleSurchargeFlags.isEmpty()) {
            return;
        }

        Map<Id, List<String>> versionIdToDealerCodes = resolveVersionIdToDealerCodes(
            dealerCodeToCandidates,
            allCandidateMatrixNames
        );
        if (versionIdToDealerCodes.isEmpty()) {
            return;
        }

        Map<String, List<String>> dealerSurcharges = new Map<String, List<String>>();
        Map<String, Set<String>> dealerAppliedSurchargeKeys = new Map<String, Set<String>>();
        Map<String, Decimal> dealerSurchargeTotals = new Map<String, Decimal>();
        for (List<String> dealerCodes : versionIdToDealerCodes.values()) {
            for (String dealerCode : dealerCodes) {
                dealerSurcharges.put(dealerCode, new List<String>());
                dealerAppliedSurchargeKeys.put(dealerCode, new Set<String>());
                dealerSurchargeTotals.put(dealerCode, 0);
            }
        }

        if (Test.isRunningTest() && testRowsByVersionId != null) {
            for (CalculationMatrixRow matrixRecord : getTestRows(versionIdToDealerCodes.keySet())) {
                processSurchargeMatrixRow(
                    matrixRecord,
                    vehicleSurchargeFlags,
                    minMilesDecimal,
                    yearDiffDecimal,
                    versionIdToDealerCodes,
                    dealerSurcharges,
                    dealerAppliedSurchargeKeys,
                    dealerSurchargeTotals
                );
            }
        } else {
            for (CalculationMatrixRow matrixRecord : [
                SELECT InputData, OutputData, CalculationMatrixVersionId
                FROM CalculationMatrixRow
                WHERE CalculationMatrixVersionId IN :versionIdToDealerCodes.keySet()
            ]) {
                processSurchargeMatrixRow(
                    matrixRecord,
                    vehicleSurchargeFlags,
                    minMilesDecimal,
                    yearDiffDecimal,
                    versionIdToDealerCodes,
                    dealerSurcharges,
                    dealerAppliedSurchargeKeys,
                    dealerSurchargeTotals
                );
            }
        }

        for (String dealerCode : dealerSurchargeTotals.keySet()) {
            Map<String, String> dealerData = responseMap.get(dealerCode);
            dealerData.put('Surcharges', String.join(dealerSurcharges.get(dealerCode), ';'));
            dealerData.put('SurchargeCost', String.valueOf(dealerSurchargeTotals.get(dealerCode)));
        }
    }

    private static Set<String> buildVehicleSurchargeFlags(Decimal minMilesDecimal) {
        Set<String> flags = new Set<String>();
        for (String attrKey : new List<String>{ 'Is Turbocharged?', 'Is Supercharged?', 'Fuel', 'Drivetrain', 'Is Over One Ton?' }) {
            String attrVal = vehicleMap.get(attrKey);
            if (String.isNotBlank(attrVal)) {
                flags.add(attrVal.trim().toLowerCase());
            }
        }
        if (minMilesDecimal != null) {
            if (minMilesDecimal >= 5000 && minMilesDecimal <= 12000) {
                flags.add('extended eligibility 5-12k');
            } else if (minMilesDecimal > 12000 && minMilesDecimal <= 24000) {
                flags.add('extended eligibility 12-24k');
            } else if (minMilesDecimal > 24000 && minMilesDecimal <= 35000) {
                flags.add('extended eligibility 24-35k');
            } else if (minMilesDecimal > 35000 && minMilesDecimal <= 50000) {
                flags.add('extended eligibility 35-50k');
            } else if (minMilesDecimal > 50000 && minMilesDecimal <= 70000) {
                flags.add('extended eligibility 50-70k');
            }
        }
        return flags;
    }

    private static void processSurchargeMatrixRow(
        CalculationMatrixRow matrixRecord,
        Set<String> vehicleSurchargeFlags,
        Decimal minMilesDecimal,
        Decimal yearDiffDecimal,
        Map<Id, List<String>> versionIdToDealerCodes,
        Map<String, List<String>> dealerSurcharges,
        Map<String, Set<String>> dealerAppliedSurchargeKeys,
        Map<String, Decimal> dealerSurchargeTotals
    ) {
        String rawInput = matrixRecord.InputData;
        String rawOutput = matrixRecord.OutputData;
        if (String.isBlank(rawInput) || String.isBlank(rawOutput)) {
            return;
        }

        String inputLower = rawInput.toLowerCase();
        if (!matchesAnyToken(inputLower, vehicleSurchargeFlags, true)) {
            return;
        }

        Map<String, Object> rowInputData = (Map<String, Object>) JSON.deserializeUntyped(rawInput);
        if (rowInputData == null) {
            return;
        }

        String surchargeName = safeString(rowInputData.get('SurchargeName')).trim();
        String surchargeKey = surchargeName.toLowerCase();
        if (String.isBlank(surchargeName) || !vehicleSurchargeFlags.contains(surchargeKey)) {
            return;
        }

        Decimal minVehMiles = parseDecimalNullable(rowInputData.get('MinVehicleMiles'));
        Decimal minVehAge = parseDecimalNullable(rowInputData.get('MinVehicleAge'));
        if (
            minVehMiles == null || minVehAge == null ||
            minMilesDecimal < minVehMiles || yearDiffDecimal < minVehAge
        ) {
            return;
        }

        String rowCoverage = safeString(rowInputData.get('CoverageName')).trim();
        String rowRateClassList = safeString(
            rowInputData.containsKey('RateClassList')
                ? rowInputData.get('RateClassList')
                : rowInputData.get('RateClass')
        ).trim();

        List<String> matchingDealers = new List<String>();
        for (String dealerCode : versionIdToDealerCodes.get(matrixRecord.CalculationMatrixVersionId)) {
            Map<String, String> dealerData = responseMap.get(dealerCode);
            String expectedCoverage = safeString(dealerData.get('CoverageLevel')).trim();
            if (!expectedCoverage.equalsIgnoreCase(rowCoverage)) {
                continue;
            }
            if (
                surchargeKey == 'all classes surcharge' &&
                !'Health CAR'.equalsIgnoreCase(safeString(dealerData.get('Product')).trim())
            ) {
                continue;
            }
            if (String.isNotBlank(rowRateClassList)) {
                String expectedRateClass = safeString(dealerData.get('class')).trim();
                if (!matchesMultiValueField(rowRateClassList, expectedRateClass)) {
                    continue;
                }
            }
            matchingDealers.add(dealerCode);
        }
        if (matchingDealers.isEmpty()) {
            return;
        }

        Map<String, Object> rowData = (Map<String, Object>) JSON.deserializeUntyped(rawOutput);
        if (rowData == null) {
            return;
        }

        Decimal maxVehMiles = parseDecimalNullable(rowData.get('MaxVehicleMiles'));
        Decimal maxVehAge = parseDecimalNullable(rowData.get('MaxVehicleAge'));
        if (
            maxVehMiles == null || maxVehAge == null ||
            minMilesDecimal > maxVehMiles || yearDiffDecimal > maxVehAge
        ) {
            return;
        }

        Decimal rowSurchargeCost = parseDecimalOrZero(safeString(rowData.get('SurchargeCost')));
        for (String dealerCode : matchingDealers) {
            Set<String> appliedKeys = dealerAppliedSurchargeKeys.get(dealerCode);
            if (appliedKeys.contains(surchargeKey)) {
                continue;
            }
            appliedKeys.add(surchargeKey);
            dealerSurchargeTotals.put(dealerCode, dealerSurchargeTotals.get(dealerCode) + rowSurchargeCost);
            dealerSurcharges.get(dealerCode).add(surchargeName);
        }
    }

    /**
     * Queries option set DM for requested Option_1 values and populates Option Cost per rate row.
     */
    public static Void optionSetLookup() {
        if (responseMapList.isEmpty()) {
            return;
        }

        Set<String> selectedOptionsLower = parseOptionTokensLower(vehicleMap.get('Option_1'));
        if (selectedOptionsLower.isEmpty()) {
            return;
        }

        String minMilesStr = vehicleMap.get('Vehicle_Mileage_at_Contract_Inception');
        String makeYearStr = vehicleMap.get('MakeYear');
        if (String.isBlank(minMilesStr) || String.isBlank(makeYearStr)) {
            return;
        }

        Decimal minMilesDecimal = Decimal.valueOf(minMilesStr.trim());
        Decimal yearDiffDecimal = computeVehicleAgeYears(makeYearStr);

        Map<String, List<String>> dealerCodeToCandidates = new Map<String, List<String>>();
        Set<String> allCandidateMatrixNames = new Set<String>();

        for (String dealerCode : responseMapList.keySet()) {
            Map<String, String> dealerData = responseMap.get(dealerCode);
            if (dealerData == null) {
                continue;
            }

            String optionSet = dealerData.get('OptionSets');
            if (String.isBlank(optionSet) || optionSet.trim().equalsIgnoreCase('N/A')) {
                continue;
            }

            String coverageLevel = dealerData.get('CoverageLevel');
            List<String> candidates = resolveCandidateMatrixNames(optionSet, coverageLevel);
            if (!candidates.isEmpty()) {
                dealerCodeToCandidates.put(dealerCode, candidates);
                allCandidateMatrixNames.addAll(candidates);
            }
        }

        if (allCandidateMatrixNames.isEmpty()) {
            return;
        }

        Map<Id, List<String>> versionIdToDealerCodes = resolveVersionIdToDealerCodes(
            dealerCodeToCandidates,
            allCandidateMatrixNames
        );
        if (versionIdToDealerCodes.isEmpty()) {
            return;
        }

        Map<String, Set<String>> appliedOptionsByRowKey = new Map<String, Set<String>>();
        List<CalculationMatrixRow> rows = (Test.isRunningTest() && testRowsByVersionId != null)
            ? getTestRows(versionIdToDealerCodes.keySet())
            : [
                SELECT InputData, OutputData, CalculationMatrixVersionId
                FROM CalculationMatrixRow
                WHERE CalculationMatrixVersionId IN :versionIdToDealerCodes.keySet()
            ];

        for (CalculationMatrixRow matrixRecord : rows) {
            processOptionMatrixRow(
                matrixRecord,
                selectedOptionsLower,
                minMilesDecimal,
                yearDiffDecimal,
                versionIdToDealerCodes,
                appliedOptionsByRowKey
            );
        }
    }

    private static void processOptionMatrixRow(
        CalculationMatrixRow matrixRecord,
        Set<String> selectedOptionsLower,
        Decimal minMilesDecimal,
        Decimal yearDiffDecimal,
        Map<Id, List<String>> versionIdToDealerCodes,
        Map<String, Set<String>> appliedOptionsByRowKey
    ) {
        String rawInput = matrixRecord.InputData;
        String rawOutput = matrixRecord.OutputData;
        if (String.isBlank(rawInput) || String.isBlank(rawOutput)) {
            return;
        }

        if (!matchesAnyToken(rawInput.toLowerCase(), selectedOptionsLower, true)) {
            return;
        }

        Map<String, Object> rowInputData = (Map<String, Object>) JSON.deserializeUntyped(rawInput);
        if (rowInputData == null) {
            return;
        }

        String optionName = safeString(rowInputData.get('OptionName')).trim();
        String optionKey = optionName.toLowerCase();
        if (String.isBlank(optionName) || !selectedOptionsLower.contains(optionKey)) {
            return;
        }

        Decimal minVehMiles = parseDecimalNullable(rowInputData.get('MinVehicleMiles'));
        Decimal minVehAge = parseDecimalNullable(rowInputData.get('MinVehicleAge'));
        if (
            (minVehMiles != null && minMilesDecimal < minVehMiles) ||
            (minVehAge != null && yearDiffDecimal < minVehAge)
        ) {
            return;
        }

        Map<String, Object> rowData = (Map<String, Object>) JSON.deserializeUntyped(rawOutput);
        if (rowData == null) {
            return;
        }

        Decimal maxVehMiles = parseDecimalNullable(rowData.get('MaxVehicleMiles'));
        Decimal maxVehAge = parseDecimalNullable(rowData.get('MaxVehicleAge'));
        if (
            (maxVehMiles != null && minMilesDecimal > maxVehMiles) ||
            (maxVehAge != null && yearDiffDecimal > maxVehAge)
        ) {
            return;
        }

        String rowCoverage = safeString(rowInputData.get('CoverageName')).trim();
        String rowRateClass = safeString(rowInputData.get('RateClass')).trim();
        String rowUpToAddOn = safeString(rowInputData.get('UpToAddOn')).trim();
        Decimal minTermMonths = parseDecimalNullable(rowInputData.get('MinTermMonths'));
        Decimal minTermMiles = parseDecimalNullable(rowInputData.get('MinTermMiles'));
        Decimal maxTermMonths = parseDecimalNullable(rowData.get('MaxTermMonths'));
        Decimal maxTermMiles = parseDecimalNullable(rowData.get('MaxTermMiles'));
        Decimal rowOptionCost = parseDecimalOrZero(safeString(rowData.get('OptionCost')));

        for (String dealerCode : versionIdToDealerCodes.get(matrixRecord.CalculationMatrixVersionId)) {
            Map<String, String> dealerData = responseMap.get(dealerCode);
            if (!safeString(dealerData.get('CoverageLevel')).trim().equalsIgnoreCase(rowCoverage)) {
                continue;
            }
            if (
                String.isNotBlank(rowRateClass) &&
                !matchesMultiValueField(rowRateClass, safeString(dealerData.get('class')).trim())
            ) {
                continue;
            }

            List<Map<String, String>> rateRows = responseMapList.get(dealerCode);
            if (rateRows == null) {
                continue;
            }

            for (Integer idx = 0; idx < rateRows.size(); idx++) {
                Map<String, String> rateRow = rateRows[idx];
                if (
                    String.isNotBlank(rowUpToAddOn) &&
                    !rowUpToAddOn.equalsIgnoreCase(safeString(rateRow.get('ExpiryType RateCost')).trim())
                ) {
                    continue;
                }

                Decimal termMonths = parseDecimalNullable(rateRow.get('TermMonths RateCost'));
                Decimal termMiles = parseDecimalNullable(rateRow.get('TermMiles RateCost'));
                if (
                    (minTermMonths != null && (termMonths == null || termMonths < minTermMonths)) ||
                    (maxTermMonths != null && (termMonths == null || termMonths > maxTermMonths)) ||
                    (minTermMiles != null && (termMiles == null || termMiles < minTermMiles)) ||
                    (maxTermMiles != null && (termMiles == null || termMiles > maxTermMiles))
                ) {
                    continue;
                }

                String rowTrackingKey = dealerCode + '#' + idx;
                if (!appliedOptionsByRowKey.containsKey(rowTrackingKey)) {
                    appliedOptionsByRowKey.put(rowTrackingKey, new Set<String>());
                }
                if (appliedOptionsByRowKey.get(rowTrackingKey).contains(optionKey)) {
                    continue;
                }
                appliedOptionsByRowKey.get(rowTrackingKey).add(optionKey);

                Decimal currentCost = parseDecimalOrZero(rateRow.get('Option Cost'));
                rateRow.put('Option Cost', String.valueOf(currentCost + rowOptionCost));
            }
        }
    }

    /**
     * Queries coverage level DM and populates ValidationDays, ValidationMiles, and PurchaseType
     * per dealer program in responseMap.
     */
    public static Void callCoverageLevelDM() {
        if (responseMap.isEmpty()) {
            return;
        }

        if (clientConfig == null) {
            clientConfig = getAutoClientConfig(vehicleMap.get('Client'));
            validateAutoClientConfig(clientConfig);
        }

        Map<String, MatrixRef> matrices = getActiveMatrixRefsByUniqueName(
            new Set<String>{ clientConfig.Auto_Coverage_Matrix__c }
        );
        MatrixRef coverageLevelRef = matrices.get(clientConfig.Auto_Coverage_Matrix__c);

        if (coverageLevelRef == null) {
            throw new QuoteConfigurationException(
                'Configured Auto Coverage Matrix or its active version was not found.'
            );
        }

        String responseBody = ContractUtility.fetchLookupTableRows(
            coverageLevelRef.matrixId,
            coverageLevelRef.versionId
        );

        Map<String, Object> jsonMap = (Map<String, Object>) JSON.deserializeUntyped(responseBody);
        List<Object> rows = jsonMap != null ? (List<Object>) jsonMap.get('rows') : null;
        if (rows == null || rows.isEmpty()) {
            return;
        }

        Map<String, Map<String, String>> coverageRowsByKey = new Map<String, Map<String, String>>();
        for (Object data : rows) {
            Map<String, Object> row = (Map<String, Object>) data;
            Map<String, Object> rowData = row != null ? (Map<String, Object>) row.get('rowData') : null;
            if (rowData == null) {
                continue;
            }

            if (rowData.containsKey('IsActive') && rowData.get('IsActive') != null) {
                Object activeObj = rowData.get('IsActive');
                if (!(Boolean.valueOf(activeObj) || String.valueOf(activeObj).trim().equalsIgnoreCase('true'))) {
                    continue;
                }
            }

            String prodCovKey = buildProductCoverageKey(
                safeString(rowData.get('Product')),
                safeString(rowData.get('CoverageLevel'))
            );

            Map<String, String> columntoData = new Map<String, String>();
            columntoData.put('ValidationDays', safeString(rowData.get('ValidationDays')));
            columntoData.put('ValidationMiles', safeString(rowData.get('ValidationMiles')));
            columntoData.put('PurchaseType', safeString(rowData.get('PurchaseType')));
            coverageRowsByKey.put(prodCovKey, columntoData);
        }

        for (String key : responseMap.keySet()) {
            Map<String, String> dealerData = responseMap.get(key);
            String prodCovKey = buildProductCoverageKey(dealerData.get('Product'), dealerData.get('CoverageLevel'));
            if (coverageRowsByKey.containsKey(prodCovKey)) {
                dealerData.putAll(coverageRowsByKey.get(prodCovKey));
            }
        }
    }

    /**
     * Queries allocation code records for the client and computes per-quote-row allocation amounts
     * and Commission / Premium Tax flags.
     */
    public static void allocationCostLookup(String client) {
        if (String.isBlank(client) || responseMap.isEmpty()) {
            return;
        }

        String normalizedClient = client.trim();
        List<Account> clientAccounts = [
            SELECT Id, RecordType.DeveloperName
            FROM Account
            WHERE Name = :normalizedClient
            ORDER BY CreatedDate ASC
        ];
        if (clientAccounts.isEmpty()) {
            return;
        }

        Id clientAccountId = clientAccounts[0].Id;
        for (Account acc : clientAccounts) {
            if (acc.RecordType != null && acc.RecordType.DeveloperName == 'Selling_Agency') {
                clientAccountId = acc.Id;
                break;
            }
        }

        List<Allocation_Code__c> allocationCodes = [
            SELECT Id, Name, Client__c, Coverage_Level__c, Descriptor__c,
                   Allocation_Amount__c, Product__c, Option__c, Term_Months__c,
                   States__c, Insurance_Carrier__c
            FROM Allocation_Code__c
            WHERE Client__c = :clientAccountId
            AND Descriptor__c != 'Reserve'
            AND Descriptor__c != NULL
            AND Start_Date__c <= TODAY
            AND (End_Date__c = NULL OR End_Date__c >= TODAY)
        ];

        if (allocationCodes.isEmpty()) {
            return;
        }

        String originalState = safeString(vehicleMap.get('Original_State')).trim();
        Set<String> selectedOptionsLower = parseOptionTokensLower(vehicleMap.get('Option_1'));

        for (String key : responseMap.keySet()) {
            Map<String, String> dealerData = responseMap.get(key);
            String product = safeString(dealerData.get('Product')).trim();
            String coverageLevel = safeString(dealerData.get('CoverageLevel')).trim();
            String carrier = safeString(dealerData.get('Carrier')).trim();

            List<Map<String, String>> rateRows = responseMapList.containsKey(key)
                ? responseMapList.get(key)
                : new List<Map<String, String>>{ dealerData };

            for (Map<String, String> rateRow : rateRows) {
                String termMonths = safeString(rateRow.get('TermMonths RateCost')).trim();
                Decimal allocationAmount = 0;
                Boolean applyCommission = false;
                Boolean applyPremiumTax = false;

                for (Allocation_Code__c code : allocationCodes) {
                    if (
                        !product.equalsIgnoreCase(safeString(code.Product__c).trim()) ||
                        !coverageLevel.equalsIgnoreCase(safeString(code.Coverage_Level__c).trim())
                    ) {
                        continue;
                    }

                    if (!matchesMultiValueField(code.Term_Months__c, termMonths)) {
                        continue;
                    }

                    if (!matchesMultiValueField(code.States__c, originalState)) {
                        continue;
                    }

                    if (!matchesMultiValueField(code.Insurance_Carrier__c, carrier)) {
                        continue;
                    }

                    if (!matchesOptionField(code.Option__c, selectedOptionsLower)) {
                        continue;
                    }

                    String rawAmount = safeString(code.Allocation_Amount__c).trim();
                    Decimal parsedAmount = parseAllocationAmount(rawAmount);

                    if (parsedAmount != null) {
                        allocationAmount += parsedAmount;
                    } else {
                        if (code.Descriptor__c.equalsIgnoreCase('Seller Commission')) {
                            applyCommission = true;
                        } else if (code.Descriptor__c.equalsIgnoreCase('Premium Tax')) {
                            applyPremiumTax = true;
                        }
                    }
                }

                rateRow.put('Allocation Amount', String.valueOf(allocationAmount));
                if (applyCommission) {
                    rateRow.put('Commission', 'true');
                }
                if (applyPremiumTax) {
                    rateRow.put('Premium Tax', 'true');
                }
            }
        }
    }

    private static Map<Id, List<String>> resolveVersionIdToDealerCodes(
        Map<String, List<String>> dealerCodeToCandidates,
        Set<String> allCandidateMatrixNames
    ) {
        Map<Id, List<String>> versionIdToDealerCodes = new Map<Id, List<String>>();
        if (dealerCodeToCandidates.isEmpty() || allCandidateMatrixNames.isEmpty()) {
            return versionIdToDealerCodes;
        }

        Map<String, MatrixRef> matrices = getActiveMatrixRefsByUniqueName(allCandidateMatrixNames);
        Map<String, String> activeMatrixToVersionId = new Map<String, String>();
        for (String matrixName : matrices.keySet()) {
            MatrixRef matrixRef = matrices.get(matrixName);
            if (matrixRef != null && matrixRef.versionId != null) {
                activeMatrixToVersionId.put(matrixName, matrixRef.versionId);
            }
        }

        for (String dealerCode : dealerCodeToCandidates.keySet()) {
            String chosenVersionId;
            for (String candidate : dealerCodeToCandidates.get(dealerCode)) {
                if (activeMatrixToVersionId.containsKey(candidate)) {
                    chosenVersionId = activeMatrixToVersionId.get(candidate);
                    break;
                }
            }
            if (String.isNotBlank(chosenVersionId)) {
                Id vId = Id.valueOf(chosenVersionId);
                if (!versionIdToDealerCodes.containsKey(vId)) {
                    versionIdToDealerCodes.put(vId, new List<String>());
                }
                versionIdToDealerCodes.get(vId).add(dealerCode);
            }
        }

        return versionIdToDealerCodes;
    }

    private static Decimal computeVehicleAgeYears(String makeYearStr) {
        Integer makeYear = Integer.valueOf(makeYearStr.trim());
        Integer ageYears = System.today().year() - makeYear;
        return Decimal.valueOf(ageYears < 0 ? 0 : ageYears);
    }

    private static Set<String> parseOptionTokensLower(String rawOptions) {
        Set<String> tokens = new Set<String>();
        if (String.isBlank(rawOptions)) {
            return tokens;
        }
        for (String token : rawOptions.split('[;,]')) {
            String trimmed = token.trim();
            if (String.isNotBlank(trimmed)) {
                tokens.add(trimmed.toLowerCase());
            }
        }
        return tokens;
    }

    private static Boolean matchesOptionField(String multiValue, Set<String> selectedOptionsLower) {
        if (String.isBlank(multiValue)) {
            return true;
        }
        for (String token : multiValue.split('[;,]')) {
            String trimmed = token.trim();
            if (trimmed.equalsIgnoreCase(UtilityClass.INCLUDE_ALL)) {
                return true;
            }
            if (selectedOptionsLower != null && selectedOptionsLower.contains(trimmed.toLowerCase())) {
                return true;
            }
        }
        return false;
    }

    private static Boolean matchesMultiValueField(String multiValue, String targetValue) {
        if (String.isBlank(multiValue)) {
            return true;
        }
        for (String token : multiValue.split('[;,]')) {
            String trimmed = token.trim();
            if (trimmed.equalsIgnoreCase(UtilityClass.INCLUDE_ALL)) {
                return true;
            }
            if (String.isNotBlank(targetValue) && trimmed.equalsIgnoreCase(targetValue)) {
                return true;
            }
        }
        return false;
    }

    private static Decimal parseAllocationAmount(String rawAmount) {
        if (String.isBlank(rawAmount)) {
            return null;
        }
        String cleaned = rawAmount.replace('$', '').trim();
        if (Pattern.matches('-?\\d+(\\.\\d+)?', cleaned)) {
            return Decimal.valueOf(cleaned);
        }
        return null;
    }

    private static String buildProductCoverageKey(String product, String coverageLevel) {
        return (product == null ? '' : product.trim().toLowerCase()) + '#' +
            (coverageLevel == null ? '' : coverageLevel.trim().toLowerCase());
    }

    private static String safeString(Object val) {
        return val == null ? '' : String.valueOf(val);
    }

    private static Decimal parseDecimalNullable(Object val) {
        if (val == null) {
            return null;
        }
        String strVal = String.valueOf(val).trim();
        if (String.isBlank(strVal)) {
            return null;
        }
        return Decimal.valueOf(strVal);
    }

    private static Decimal parseDecimalOrZero(String val) {
        if (String.isBlank(val)) {
            return 0;
        }
        return Decimal.valueOf(val.trim());
    }

    private static Integer parseIntegerOrDefault(String val, Integer defaultValue) {
        if (String.isBlank(val)) {
            return defaultValue;
        }
        return Integer.valueOf(val.trim());
    }

    public class QuoteConfigurationException extends Exception {}

    // class that parses request body
    public class EnduranceRequest {
        public String VIN;
        public Integer Vehicle_Mileage_at_Contract_Inception;
        public String Original_State;
        public String Option_1;
        public String Client;
        public String UpToorAddOn;
    }

    // class that generates success response
    public class ResponseGenerator {
        public Integer status;
        public String error;
        public Payload payload;
        public Quote[] quotes;
    }

    // part of success response
    public class Payload {
        public String VIN;
        public Integer Vehicle_Mileage_at_Contract_Inception;
        public String Original_State;
        public String Client;
    }

    // part of success response
    public class Quote {
        public String Dealer_Program_Id;
        public String Product;
        public String Coverage_Level;
        public String New_Or_Used;
        public Integer Contract_Term_Months;
        public Integer Contract_Term_Mileage;
        public Integer Validation_Days;
        public Integer Validation_Miles;
        public Decimal Deductible;
        public Decimal Net_Dealer_Cost;
        public Decimal Net_Dealer_Cost_Divide_By_12;
        public String Surcharges;
        public String Rate_Class;
    }

    // class that generates error response
    public class ErrorResponseGenerator {
        public Integer status;
        public String error;
        public ErrorPayload payload;
        public Errorquotes[] quotes;
    }

    // part of error response
    public class ErrorPayload {
        public String VIN;
        public Object Vehicle_Mileage_at_Contract_Inception;
        public String Original_State;
        public String Client;
    }

    // part of error response
    public class Errorquotes {
    }
}