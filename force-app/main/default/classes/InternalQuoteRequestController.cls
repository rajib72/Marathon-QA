/**
 * @description Controller for the Internal Quote Request and Quote Results LWCs.
 *              Provides dropdown lookups from Quote_Client_Config__mdt and Decision Matrices
 *              and routes quote calculations to QuoteService (Auto) and QuoteServiceHome (Home).
 */
public with sharing class InternalQuoteRequestController {

    private static final String DEFAULT_DEALER_LOOKUP_MATRIX = 'Dealer_Code_Lookup';

    @TestVisible
    private static List<Quote_Client_Config__mdt> testClientConfigsOverride;

    @TestVisible
    private static List<DecisionMatrixMapping__mdt> testMatrixMappingsOverride;

    @TestVisible
    private static List<QuoteServiceHome.HWQuote> testHomeQuotesOverride;

    @TestVisible
    private static QuoteService.ResponseGenerator testAutoResponseOverride;

    @TestVisible
    private static QuoteService.EnduranceRequest lastAutoRequest;

    @TestVisible
    private static Map<String, List<CalculationMatrixRow>> testMatrixRowsByName;

    // ============================================================
    // WRAPPER CLASSES
    // ============================================================

    public class DropdownOption {
        @AuraEnabled
        public String label;

        @AuraEnabled
        public String value;

        public DropdownOption(String value, String label) {
            this.value = value;
            this.label = label;
        }
    }

    public class QuoteResultWrapper {
        @AuraEnabled public String dealerProgramId;
        @AuraEnabled public String product;
        @AuraEnabled public String coverageLevel;
        @AuraEnabled public Integer contractTermMonths;
        @AuraEnabled public Integer validationDays;
        @AuraEnabled public Decimal deductible;
        @AuraEnabled public Decimal dealerCost;
        @AuraEnabled public Decimal monthlyDealerCost;
        @AuraEnabled public String waterWellPump;
        @AuraEnabled public String refrigeratorIceMaker;
        @AuraEnabled public String standAloneIceMaker;
        @AuraEnabled public String secondaryRefrigerator;
        @AuraEnabled public String secondaryFreezer;
        @AuraEnabled public String swimmingPool;
        @AuraEnabled public String spa;
        @AuraEnabled public String clothesWasherDryer;
        @AuraEnabled public String centralVac;
        @AuraEnabled public String garageDoorOpener;
        @AuraEnabled public String newOrUsed;
        @AuraEnabled public Integer contractTermMileage;
        @AuraEnabled public Integer validationMiles;
        @AuraEnabled public String surcharges;
        @AuraEnabled public String rateClass;
    }

    // ============================================================
    // GET CLIENTS
    // ============================================================

    /**
     * @description Returns active configured clients for the selected quote type (Auto or Home).
     *              Sourced from active Quote_Client_Config__mdt records so every selectable client
     *              is backed by QuoteService / QuoteServiceHome configuration.
     */
    @AuraEnabled(cacheable=true)
    public static List<DropdownOption> getClients(String quoteType) {
        List<DropdownOption> results = new List<DropdownOption>();
        String normalizedType = normalizeQuoteType(quoteType);
        if (String.isBlank(normalizedType)) {
            return results;
        }

        for (Quote_Client_Config__mdt config : getAllClientConfigs()) {
            if (config == null || config.Active__c != true || String.isBlank(config.Client_Name__c)) {
                continue;
            }

            if (!matchesQuoteType(config, normalizedType)) {
                continue;
            }

            String clientName = config.Client_Name__c.trim();
            results.add(new DropdownOption(clientName, clientName));
        }

        return removeDuplicateOptions(results);
    }

    // ============================================================
    // GET PRODUCTS
    // ============================================================

    /**
     * @description Returns distinct Products available for the selected client from its
     *              configured Dealer Lookup Decision Matrix.
     */
    @AuraEnabled(cacheable=true)
    public static List<DropdownOption> getProducts(String client) {
        List<DropdownOption> results = new List<DropdownOption>();
        if (String.isBlank(client)) {
            return results;
        }

        String dealerMatrixName = resolveDealerLookupMatrix(client, null);
        List<CalculationMatrixRow> rows = getActiveMatrixRows(dealerMatrixName);

        for (CalculationMatrixRow row : rows) {
            Map<String, Object> inputData = parseJson(row.InputData);
            Map<String, Object> outputData = parseJson(row.OutputData);

            String rowClient = getFieldValue(outputData, inputData, 'Client');
            String product = getFieldValue(outputData, inputData, 'Product');

            if (
                String.isNotBlank(rowClient) &&
                rowClient.trim().equalsIgnoreCase(client.trim()) &&
                String.isNotBlank(product)
            ) {
                results.add(new DropdownOption(product.trim(), product.trim()));
            }
        }

        return removeDuplicateOptions(results);
    }

    // ============================================================
    // GET OPTIONS
    // ============================================================

    /**
     * @description Returns all distinct Options for the selected client and product by resolving
     *              each matching dealer lookup row's OptionSets + CoverageLevel via DecisionMatrixMapping__mdt.
     */
    @AuraEnabled(cacheable=true)
    public static List<DropdownOption> getOptions(String client, String product) {
        List<DropdownOption> results = new List<DropdownOption>();
        if (String.isBlank(client) || String.isBlank(product)) {
            return results;
        }

        String dealerMatrixName = resolveDealerLookupMatrix(client, null);
        List<CalculationMatrixRow> dealerRows = getActiveMatrixRows(dealerMatrixName);
        if (dealerRows.isEmpty()) {
            return results;
        }

        Map<String, DecisionMatrixMapping__mdt> mappingsByKey = indexMatrixMappings();

        // Map each options matrix name -> set of requested coverage levels so we query matrices in bulk.
        Map<String, Set<String>> coveragesByMatrixName = new Map<String, Set<String>>();
        Map<String, String> matrixDisplayNames = new Map<String, String>();

        for (CalculationMatrixRow row : dealerRows) {
            Map<String, Object> inputData = parseJson(row.InputData);
            Map<String, Object> outputData = parseJson(row.OutputData);

            String rowClient = getFieldValue(outputData, inputData, 'Client');
            String rowProduct = getFieldValue(outputData, inputData, 'Product');

            if (
                String.isBlank(rowClient) ||
                String.isBlank(rowProduct) ||
                !rowClient.trim().equalsIgnoreCase(client.trim()) ||
                !rowProduct.trim().equalsIgnoreCase(product.trim())
            ) {
                continue;
            }

            String optionSets = getFieldValue(outputData, inputData, 'OptionSets');
            String coverageLevel = getFieldValue(outputData, inputData, 'CoverageLevel');
            if (String.isBlank(optionSets) || String.isBlank(coverageLevel)) {
                continue;
            }

            String mappingKey = buildMappingKey(optionSets, coverageLevel);
            DecisionMatrixMapping__mdt mapping = mappingsByKey.get(mappingKey);
            if (mapping == null || String.isBlank(mapping.Decision_Matrix_Name__c)) {
                continue;
            }

            String optionsMatrixName = mapping.Decision_Matrix_Name__c.trim();
            String matrixKey = optionsMatrixName.toLowerCase();
            matrixDisplayNames.put(matrixKey, optionsMatrixName);

            if (!coveragesByMatrixName.containsKey(matrixKey)) {
                coveragesByMatrixName.put(matrixKey, new Set<String>());
            }
            coveragesByMatrixName.get(matrixKey).add(coverageLevel.trim().toLowerCase());
        }

        if (matrixDisplayNames.isEmpty()) {
            return results;
        }

        Map<String, List<CalculationMatrixRow>> rowsByMatrixKey =
            getEffectiveMatrixRowsByKey(new Set<String>(matrixDisplayNames.values()));
        if (rowsByMatrixKey.isEmpty()) {
            return results;
        }

        for (String matrixKey : rowsByMatrixKey.keySet()) {
            Set<String> targetCoverages = coveragesByMatrixName.get(matrixKey);
            if (targetCoverages == null || targetCoverages.isEmpty()) {
                continue;
            }

            for (CalculationMatrixRow row : rowsByMatrixKey.get(matrixKey)) {
                Map<String, Object> inputData = parseJson(row.InputData);
                Map<String, Object> outputData = parseJson(row.OutputData);

                String rowCoverage = getFieldValue(inputData, outputData, 'CoverageName');
                String optionName = getFieldValue(inputData, outputData, 'OptionName');
                if (String.isBlank(rowCoverage) || String.isBlank(optionName)) {
                    continue;
                }

                if (!targetCoverages.contains(rowCoverage.trim().toLowerCase())) {
                    continue;
                }

                String cleanedOption = optionName.trim();
                if (!cleanedOption.equalsIgnoreCase('Others')) {
                    results.add(new DropdownOption(cleanedOption, cleanedOption));
                }
            }
        }

        return removeDuplicateOptions(results);
    }

    // ============================================================
    // GET RESIDENCE TYPES FOR HOME WARRANTY
    // ============================================================

    /**
     * @description Returns distinct ResidenceType values from the rate matrices associated
     *              with the selected Home Warranty client and product.
     */
    @AuraEnabled(cacheable=true)
    public static List<DropdownOption> getResidenceTypes(String client, String product) {
        List<DropdownOption> results = new List<DropdownOption>();
        if (String.isBlank(client) || String.isBlank(product)) {
            return results;
        }

        String dealerLookupMatrix = resolveDealerLookupMatrix(client, 'Home');
        List<CalculationMatrixRow> dealerRows = getActiveMatrixRows(dealerLookupMatrix);
        if (dealerRows.isEmpty()) {
            return results;
        }

        Map<String, DecisionMatrixMapping__mdt> mappingsByKey = indexMatrixMappings();
        Set<String> rateMatrixNames = new Set<String>();

        for (CalculationMatrixRow row : dealerRows) {
            Map<String, Object> inputData = parseJson(row.InputData);
            Map<String, Object> outputData = parseJson(row.OutputData);

            String rowClient = getFieldValue(outputData, inputData, 'Client');
            String rowProduct = getFieldValue(outputData, inputData, 'Product');

            if (
                String.isBlank(rowClient) ||
                String.isBlank(rowProduct) ||
                !rowClient.trim().equalsIgnoreCase(client.trim()) ||
                !rowProduct.trim().equalsIgnoreCase(product.trim())
            ) {
                continue;
            }

            String rateSet = getFieldValue(outputData, inputData, 'RateSet');
            String coverageLevel = getFieldValue(outputData, inputData, 'CoverageLevel');
            if (String.isBlank(rateSet) || String.isBlank(coverageLevel)) {
                continue;
            }

            DecisionMatrixMapping__mdt mapping =
                mappingsByKey.get(buildMappingKey(rateSet, coverageLevel));
            if (mapping != null && String.isNotBlank(mapping.Decision_Matrix_Name__c)) {
                rateMatrixNames.add(mapping.Decision_Matrix_Name__c.trim());
            }
        }

        if (rateMatrixNames.isEmpty()) {
            return results;
        }

        Map<String, List<CalculationMatrixRow>> rowsByMatrixKey =
            getEffectiveMatrixRowsByKey(rateMatrixNames);
        if (rowsByMatrixKey.isEmpty()) {
            return results;
        }

        for (List<CalculationMatrixRow> matrixRows : rowsByMatrixKey.values()) {
            for (CalculationMatrixRow row : matrixRows) {
                Map<String, Object> inputData = parseJson(row.InputData);
                Map<String, Object> outputData = parseJson(row.OutputData);

                String residenceType = getFieldValue(inputData, outputData, 'ResidenceType');
                if (String.isNotBlank(residenceType)) {
                    String cleaned = residenceType.trim();
                    results.add(new DropdownOption(cleaned, cleaned));
                }
            }
        }

        return removeDuplicateOptions(results);
    }

    // ============================================================
    // GET QUOTES
    // ============================================================

    /**
     * @description Executes quote retrieval via QuoteService (Auto) or QuoteServiceHome (Home)
     *              and maps results into QuoteResultWrapper records filtered by the selected Product.
     */
    @AuraEnabled
    public static List<QuoteResultWrapper> getQuotes(
        String quoteType,
        String client,
        String product,
        String saleOdometer,
        String state,
        String vin,
        List<String> options,
        String residenceType
    ) {
        String normalizedType = normalizeQuoteType(quoteType);
        if (String.isBlank(normalizedType)) {
            if (String.isBlank(quoteType)) {
                throw auraException('Quote Type is required.');
            }
            throw auraException('Unsupported Quote Type: ' + quoteType);
        }

        if (String.isBlank(client)) {
            throw auraException('Client is required.');
        }
        if (String.isBlank(product)) {
            throw auraException('Product is required.');
        }
        if (String.isBlank(state)) {
            throw auraException('State is required.');
        }

        if (normalizedType == 'Auto') {
            return executeAutoQuotes(client, product, saleOdometer, state, vin, options);
        }

        return executeHomeQuotes(client, product, state, options, residenceType);
    }

    private static List<QuoteResultWrapper> executeAutoQuotes(
        String client,
        String product,
        String saleOdometer,
        String state,
        String vin,
        List<String> options
    ) {
        if (String.isBlank(saleOdometer)) {
            throw auraException('Sale Odometer is required for Auto quotes.');
        }
        if (String.isBlank(vin)) {
            throw auraException('VIN is required for Auto quotes.');
        }

        Integer parsedMileage = parseSaleOdometer(saleOdometer);

        try {
            QuoteService.EnduranceRequest requestObj = new QuoteService.EnduranceRequest();
            requestObj.VIN = vin.trim();
            requestObj.Vehicle_Mileage_at_Contract_Inception = parsedMileage;
            requestObj.Original_State = state.trim();
            requestObj.Client = client.trim();

            if (options != null && !options.isEmpty()) {
                List<String> expireModes = new List<String>();
                List<String> selectedOptionNames = new List<String>();
                for (String opt : options) {
                    if (String.isBlank(opt)) {
                        continue;
                    }
                    String cleaned = opt.trim();
                    if (cleaned.equalsIgnoreCase('UpTo') || cleaned.equalsIgnoreCase('AddOn')) {
                        expireModes.add(cleaned);
                    } else {
                        selectedOptionNames.add(cleaned);
                    }
                }
                if (expireModes.size() == 1) {
                    requestObj.UpToorAddOn = expireModes[0];
                }
                if (!selectedOptionNames.isEmpty()) {
                    requestObj.Option_1 = String.join(selectedOptionNames, ';');
                }
            }

            lastAutoRequest = requestObj;

            QuoteService.ResponseGenerator responseObj =
                (Test.isRunningTest() && testAutoResponseOverride != null)
                ? testAutoResponseOverride
                : QuoteService.calculateQuotes(requestObj);
            List<QuoteResultWrapper> results = new List<QuoteResultWrapper>();

            if (responseObj == null || responseObj.quotes == null || responseObj.quotes.isEmpty()) {
                return results;
            }

            String targetProduct = product.trim();
            for (QuoteService.Quote autoQuote : responseObj.quotes) {
                if (autoQuote == null) {
                    continue;
                }
                if (
                    String.isNotBlank(targetProduct) &&
                    (autoQuote.Product == null || !autoQuote.Product.trim().equalsIgnoreCase(targetProduct))
                ) {
                    continue;
                }

                QuoteResultWrapper result = new QuoteResultWrapper();
                result.dealerProgramId = autoQuote.Dealer_Program_Id;
                result.product = autoQuote.Product;
                result.coverageLevel = autoQuote.Coverage_Level;
                result.newOrUsed = autoQuote.New_Or_Used;
                result.contractTermMonths = autoQuote.Contract_Term_Months;
                result.contractTermMileage = autoQuote.Contract_Term_Mileage;
                result.validationDays = autoQuote.Validation_Days;
                result.validationMiles = autoQuote.Validation_Miles;
                result.deductible = autoQuote.Deductible;
                result.dealerCost = autoQuote.Net_Dealer_Cost;
                result.monthlyDealerCost = autoQuote.Net_Dealer_Cost_Divide_By_12;
                result.surcharges = autoQuote.Surcharges;
                result.rateClass = autoQuote.Rate_Class;
                results.add(result);
            }

            return results;
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            System.debug(
                LoggingLevel.ERROR,
                'Auto quote retrieval failed: ' + e.getMessage() + '\n' + e.getStackTraceString()
            );
            throw auraException('Unable to retrieve Auto quotes: ' + e.getMessage());
        }
    }

    private static List<QuoteResultWrapper> executeHomeQuotes(
        String client,
        String product,
        String state,
        List<String> options,
        String residenceType
    ) {
        if (String.isBlank(residenceType)) {
            throw auraException('Residence Type is required for Home Warranty quotes.');
        }

        try {
            List<QuoteServiceHome.HWQuote> homeQuotes =
                (Test.isRunningTest() && testHomeQuotesOverride != null)
                ? testHomeQuotesOverride
                : QuoteServiceHome.getQuotesForInternalRequest(
                    client.trim(),
                    state.trim(),
                    residenceType.trim(),
                    product.trim(),
                    options
                );

            List<QuoteResultWrapper> results = new List<QuoteResultWrapper>();
            if (homeQuotes == null || homeQuotes.isEmpty()) {
                return results;
            }

            for (QuoteServiceHome.HWQuote homeQuote : homeQuotes) {
                if (homeQuote == null) {
                    continue;
                }

                QuoteResultWrapper result = new QuoteResultWrapper();
                result.dealerProgramId = homeQuote.DealerProgramId;
                result.product = homeQuote.Product;
                result.coverageLevel = homeQuote.CoverageLevel;
                result.contractTermMonths = homeQuote.ContractTermMonths;
                result.validationDays = homeQuote.ValidationDays;
                result.deductible = homeQuote.Deductible;
                result.dealerCost = homeQuote.DealerCost;
                result.monthlyDealerCost = homeQuote.MonthlyDealerCost;
                result.waterWellPump = homeQuote.WaterWellPump;
                result.refrigeratorIceMaker = homeQuote.RefrigeratorIceMaker;
                result.standAloneIceMaker = homeQuote.StandAloneIceMaker;
                result.secondaryRefrigerator = homeQuote.SecondaryRefrigerator;
                result.secondaryFreezer = homeQuote.SecondaryFreezer;
                result.swimmingPool = homeQuote.SwimmingPool;
                result.spa = homeQuote.Spa;
                result.clothesWasherDryer = homeQuote.ClothesWasherDryer;
                result.centralVac = homeQuote.CentralVac;
                result.garageDoorOpener = homeQuote.GarageDoorOpener;
                results.add(result);
            }

            return results;
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            System.debug(
                LoggingLevel.ERROR,
                'Home Warranty quote retrieval failed: ' + e.getMessage() + '\n' + e.getStackTraceString()
            );
            throw auraException(
                'Unable to retrieve Home Warranty quotes. Please contact your Salesforce administrator.'
            );
        }
    }

    // ============================================================
    // PRIVATE HELPERS
    // ============================================================

    private static String normalizeQuoteType(String quoteType) {
        if (String.isBlank(quoteType)) {
            return null;
        }
        String trimmed = quoteType.trim();
        if (trimmed.equalsIgnoreCase('Auto')) {
            return 'Auto';
        }
        if (
            trimmed.equalsIgnoreCase('Home') ||
            trimmed.equalsIgnoreCase('HomeWarranty') ||
            trimmed.equalsIgnoreCase('Home Warranty')
        ) {
            return 'Home';
        }
        return null;
    }

    private static Boolean matchesQuoteType(Quote_Client_Config__mdt config, String normalizedType) {
        if (normalizedType == 'Auto') {
            return config.Auto_Enabled__c == true && String.isNotBlank(config.Auto_Dealer_Lookup_Matrix__c);
        }
        return config.Auto_Enabled__c != true && String.isNotBlank(config.Dealer_Lookup_Matrix__c);
    }

    private static List<Quote_Client_Config__mdt> getAllClientConfigs() {
        if (Test.isRunningTest() && testClientConfigsOverride != null) {
            return testClientConfigsOverride;
        }
        return Quote_Client_Config__mdt.getAll().values();
    }

    private static Quote_Client_Config__mdt getClientConfig(String client, String normalizedType) {
        if (String.isBlank(client)) {
            return null;
        }
        String target = client.trim();
        Quote_Client_Config__mdt fallbackMatch;

        for (Quote_Client_Config__mdt config : getAllClientConfigs()) {
            if (config == null || config.Active__c != true || String.isBlank(config.Client_Name__c)) {
                continue;
            }
            if (!config.Client_Name__c.trim().equalsIgnoreCase(target)) {
                continue;
            }
            if (String.isBlank(normalizedType) || matchesQuoteType(config, normalizedType)) {
                return config;
            }
            if (fallbackMatch == null) {
                fallbackMatch = config;
            }
        }
        return fallbackMatch;
    }

    private static String resolveDealerLookupMatrix(String client, String normalizedType) {
        Quote_Client_Config__mdt config = getClientConfig(client, normalizedType);
        if (config == null) {
            return DEFAULT_DEALER_LOOKUP_MATRIX;
        }

        if (normalizedType == 'Home' && String.isNotBlank(config.Dealer_Lookup_Matrix__c)) {
            return config.Dealer_Lookup_Matrix__c.trim();
        }
        if (config.Auto_Enabled__c == true && String.isNotBlank(config.Auto_Dealer_Lookup_Matrix__c)) {
            return config.Auto_Dealer_Lookup_Matrix__c.trim();
        }
        if (String.isNotBlank(config.Dealer_Lookup_Matrix__c)) {
            return config.Dealer_Lookup_Matrix__c.trim();
        }
        return DEFAULT_DEALER_LOOKUP_MATRIX;
    }

    private static Map<String, DecisionMatrixMapping__mdt> indexMatrixMappings() {
        Map<String, DecisionMatrixMapping__mdt> mappingsByKey =
            new Map<String, DecisionMatrixMapping__mdt>();

        List<DecisionMatrixMapping__mdt> allMappings =
            (Test.isRunningTest() && testMatrixMappingsOverride != null)
            ? testMatrixMappingsOverride
            : DecisionMatrixMapping__mdt.getAll().values();

        for (DecisionMatrixMapping__mdt mapping : allMappings) {
            if (
                mapping == null ||
                String.isBlank(mapping.Table_Name__c) ||
                String.isBlank(mapping.Coverage_Level__c) ||
                String.isBlank(mapping.Decision_Matrix_Name__c)
            ) {
                continue;
            }
            mappingsByKey.put(
                buildMappingKey(mapping.Table_Name__c, mapping.Coverage_Level__c),
                mapping
            );
        }
        return mappingsByKey;
    }

    private static String buildMappingKey(String tableName, String coverageLevel) {
        return tableName.trim().toLowerCase() + '|' + coverageLevel.trim().toLowerCase();
    }

    private static List<CalculationMatrixRow> getActiveMatrixRows(String matrixName) {
        if (String.isBlank(matrixName)) {
            return new List<CalculationMatrixRow>();
        }
        String trimmed = matrixName.trim();
        Map<String, List<CalculationMatrixRow>> rowsByKey =
            getEffectiveMatrixRowsByKey(new Set<String>{ trimmed });
        List<CalculationMatrixRow> matched = rowsByKey.get(trimmed.toLowerCase());
        return matched == null ? new List<CalculationMatrixRow>() : matched;
    }

    private static Map<String, List<CalculationMatrixRow>> getEffectiveMatrixRowsByKey(
        Set<String> matrixNames
    ) {
        Map<String, List<CalculationMatrixRow>> rowsByKey =
            new Map<String, List<CalculationMatrixRow>>();
        if (matrixNames == null || matrixNames.isEmpty()) {
            return rowsByKey;
        }

        if (Test.isRunningTest() && testMatrixRowsByName != null) {
            Map<String, List<CalculationMatrixRow>> testByLower =
                new Map<String, List<CalculationMatrixRow>>();
            for (String key : testMatrixRowsByName.keySet()) {
                if (String.isNotBlank(key)) {
                    testByLower.put(key.trim().toLowerCase(), testMatrixRowsByName.get(key));
                }
            }
            for (String name : matrixNames) {
                if (String.isNotBlank(name)) {
                    String lower = name.trim().toLowerCase();
                    if (testByLower.containsKey(lower)) {
                        rowsByKey.put(lower, testByLower.get(lower));
                    }
                }
            }
            return rowsByKey;
        }

        Map<Id, String> versionIds = getEffectiveVersionMatrixKeys(matrixNames);
        if (versionIds.isEmpty()) {
            return rowsByKey;
        }

        for (CalculationMatrixRow row : [
            SELECT Id, CalculationMatrixVersionId, InputData, OutputData
            FROM CalculationMatrixRow
            WHERE CalculationMatrixVersionId IN :versionIds.keySet()
              AND IsVersionEnabled = true
        ]) {
            String matrixKey = versionIds.get(row.CalculationMatrixVersionId);
            if (!rowsByKey.containsKey(matrixKey)) {
                rowsByKey.put(matrixKey, new List<CalculationMatrixRow>());
            }
            rowsByKey.get(matrixKey).add(row);
        }
        return rowsByKey;
    }

    /**
     * @description Resolves the highest-priority currently effective enabled version for each matrix name.
     *              Returns a map of CalculationMatrixVersion Id -> lowercase matrix UniqueName.
     */
    private static Map<Id, String> getEffectiveVersionMatrixKeys(Set<String> matrixNames) {
        Map<Id, String> matrixKeyByVersionId = new Map<Id, String>();
        if (matrixNames == null || matrixNames.isEmpty()) {
            return matrixKeyByVersionId;
        }

        Map<Id, String> matrixKeyById = new Map<Id, String>();
        for (CalculationMatrix matrix : [
            SELECT Id, UniqueName
            FROM CalculationMatrix
            WHERE UniqueName IN :matrixNames
        ]) {
            matrixKeyById.put(matrix.Id, matrix.UniqueName.toLowerCase());
        }

        if (matrixKeyById.isEmpty()) {
            return matrixKeyByVersionId;
        }

        Datetime currentDateTime = System.now();
        Set<Id> seenMatrixIds = new Set<Id>();

        for (CalculationMatrixVersion version : [
            SELECT Id, CalculationMatrixId, Rank, VersionNumber
            FROM CalculationMatrixVersion
            WHERE CalculationMatrixId IN :matrixKeyById.keySet()
              AND IsEnabled = true
              AND (StartDateTime = null OR StartDateTime <= :currentDateTime)
              AND (EndDateTime = null OR EndDateTime > :currentDateTime)
            ORDER BY Rank ASC NULLS LAST, VersionNumber DESC
        ]) {
            if (!seenMatrixIds.contains(version.CalculationMatrixId)) {
                seenMatrixIds.add(version.CalculationMatrixId);
                matrixKeyByVersionId.put(version.Id, matrixKeyById.get(version.CalculationMatrixId));
            }
        }

        return matrixKeyByVersionId;
    }

    private static Integer parseSaleOdometer(String saleOdometer) {
        String cleaned = saleOdometer.replace(',', '').trim();
        if (!Pattern.matches('^\\d+$', cleaned)) {
            throw auraException('Sale Odometer must be a valid non-negative whole number.');
        }
        try {
            return Integer.valueOf(cleaned);
        } catch (Exception e) {
            throw auraException('Sale Odometer value is out of range.');
        }
    }

    private static AuraHandledException auraException(String message) {
        AuraHandledException ex = new AuraHandledException(message);
        ex.setMessage(message);
        return ex;
    }

    private static Map<String, Object> parseJson(String jsonValue) {
        if (String.isBlank(jsonValue)) {
            return new Map<String, Object>();
        }
        try {
            Object parsed = JSON.deserializeUntyped(jsonValue);
            if (parsed instanceof Map<String, Object>) {
                return (Map<String, Object>) parsed;
            }
        } catch (Exception ex) {
            // Ignore malformed matrix rows.
        }
        return new Map<String, Object>();
    }

    private static String getFieldValue(
        Map<String, Object> primary,
        Map<String, Object> fallback,
        String key
    ) {
        String val = getStringValue(primary, key);
        if (String.isBlank(val)) {
            val = getStringValue(fallback, key);
        }
        return val;
    }

    private static String getStringValue(Map<String, Object> data, String key) {
        if (data == null || !data.containsKey(key) || data.get(key) == null) {
            return null;
        }
        return String.valueOf(data.get(key));
    }

    private static List<DropdownOption> removeDuplicateOptions(List<DropdownOption> source) {
        Map<String, DropdownOption> uniqueOptions = new Map<String, DropdownOption>();

        for (DropdownOption option : source) {
            if (option == null || String.isBlank(option.value)) {
                continue;
            }
            String optionKey = option.value.trim().toLowerCase();
            if (
                String.isNotBlank(optionKey) &&
                !optionKey.equalsIgnoreCase('others') &&
                !uniqueOptions.containsKey(optionKey)
            ) {
                uniqueOptions.put(
                    optionKey,
                    new DropdownOption(
                        option.value.trim(),
                        option.label == null ? option.value.trim() : option.label.trim()
                    )
                );
            }
        }

        List<DropdownOption> result = uniqueOptions.values();
        result.sort(new DropdownOptionComparator());
        return result;
    }

    private class DropdownOptionComparator implements Comparator<DropdownOption> {
        public Integer compare(DropdownOption a, DropdownOption b) {
            if (a == null && b == null) {
                return 0;
            }
            if (a == null) {
                return -1;
            }
            if (b == null) {
                return 1;
            }
            String aValue = a.label == null ? '' : a.label.toLowerCase();
            String bValue = b.label == null ? '' : b.label.toLowerCase();
            return aValue.compareTo(bValue);
        }
    }
}