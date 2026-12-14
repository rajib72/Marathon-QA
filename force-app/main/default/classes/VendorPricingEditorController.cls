/** Imperative entry points for the live quote and labor modal. */
public with sharing class VendorPricingEditorController {
    @AuraEnabled(cacheable=true)
    public static String getPreferences() {
        Map<String, Set<String>> preferences = new Map<String, Set<String>>{
            'PART_CATALOG' => new Set<String>(), 'SHIPPING_TYPE' => new Set<String>(),
            'WARRANTY_TYPE' => new Set<String>()
        };
        for (Vendor_Value_Mapping__mdt value : [
            SELECT Mapping_Group__c, Internal_Value__c FROM Vendor_Value_Mapping__mdt
            WHERE Active__c = true AND Vendor__r.DeveloperName = 'TEAL'
              AND Direction__c IN ('OUTBOUND', 'BOTH')
              AND Mapping_Group__c IN ('PART_CATALOG', 'SHIPPING_TYPE', 'WARRANTY_TYPE')
        ]) {
            if (String.isNotBlank(value.Internal_Value__c)) {
                preferences.get(value.Mapping_Group__c).add(value.Internal_Value__c);
            }
        }
        return JSON.serialize(preferences);
    }

    @AuraEnabled
    public static String getPartQuotes(
        Id claimId, VendorPricingLineInput line, String vendor,
        List<String> catalogCodes, List<String> shippingCodes, List<String> warrantyCodes
    ) {
        try {
            VendorPricingRequestContext context = readContext(claimId, line);
            VendorPricingRequestBuilder.Options options = new VendorPricingRequestBuilder.Options();
            if (catalogCodes != null) options.catalogCodes = catalogCodes;
            if (shippingCodes != null) options.shippingCodes = shippingCodes;
            if (warrantyCodes != null) options.warrantyCodes = warrantyCodes;
            VendorPricingPartOffers.Result result = VendorPricingPartOffers.quote(context, vendor, options);
            VendorPricingQuotes.signOffers(context, result.offers);
            return JSON.serialize(result, true);
        } catch (VendorPricingRuntime.PricingException error) {
            throw new AuraHandledException(error.getMessage());
        }
    }

    @AuraEnabled
    public static String confirmPartQuote(
        Id claimId, VendorPricingLineInput line, String quoteToken, Integer warrantyId
    ) {
        try {
            return JSON.serialize(VendorPricingQuotes.prepare(readContext(claimId, line), quoteToken, warrantyId), true);
        } catch (VendorPricingRuntime.PricingException error) {
            throw new AuraHandledException(error.getMessage());
        }
    }

    @AuraEnabled
    public static String getLaborChoices(
        Id claimId, VendorPricingLineInput line, String carId, String componentKey
    ) {
        try {
            VendorPricingRequestContext context = readContext(claimId, line);
            if (context.lines[0].detailType != 'Labor') {
                throw new VendorPricingRuntime.PricingException('Select a Labor row.');
            }
            VendorPricingValidationService.Result validation = VendorPricingValidationService.validate(context);
            if (!validation.requestIssues.isEmpty()) {
                throw new VendorPricingRuntime.PricingException(validation.requestIssues[0].message);
            }
            Schema.DescribeSObjectResult item = ClaimItem.SObjectType.getDescribe();
            Schema.DescribeFieldResult quantity = ClaimItem.Quantity__c.getDescribe();
            Schema.DescribeFieldResult payee = ClaimItem.Payee_Name__c.getDescribe();
            Boolean inserting = line.claimItemId == null;
            if (inserting ? (!item.isCreateable() || !quantity.isCreateable() || !payee.isCreateable())
                : (!item.isUpdateable() || !quantity.isUpdateable() || !payee.isUpdateable())) {
                throw new VendorPricingRuntime.PricingException('You need access to update Adjusted Quantity and the Repair Shop Payee.');
            }
            return JSON.serialize(VendorPricingLabor.search(context, carId, componentKey));
        } catch (VendorPricingRuntime.PricingException error) {
            throw new AuraHandledException(error.getMessage());
        }
    }

    private static VendorPricingRequestContext readContext(Id claimId, VendorPricingLineInput line) {
        try {
            return VendorPricingContextService.build(claimId, new List<VendorPricingLineInput>{line});
        } catch (VendorPricingContextService.ContextException error) {
            throw new VendorPricingRuntime.PricingException(error.getMessage());
        } catch (System.QueryException error) {
            throw new VendorPricingRuntime.PricingException('You do not have access to the Claim pricing fields.');
        }
    }
}