/** Resolves approved resource endpoints and centralizes response decoding. */
public with sharing class VendorPricingRuntime {
    public class PricingException extends Exception {}

    public static VendorPricingMetadataRepository.CalloutConfiguration endpoint(
        String vendor, String operation, String policy
    ) {
        List<Vendor_Endpoint__mdt> endpoints = [
            SELECT Id FROM Vendor_Endpoint__mdt
            WHERE Vendor__r.DeveloperName = :vendor AND Vendor__r.Active__c = true
              AND Active__c = true AND Operation__c = :operation AND Invocation_Policy__c = :policy
            LIMIT 2
        ];
        if (endpoints.size() != 1) {
            throw new PricingException('Configure one active ' + vendor + ' ' + operation + ' endpoint.');
        }
        return VendorPricingMetadataRepository.loadForCallout(endpoints[0].Id);
    }

    public static VendorPricingHttpTransport.Response send(
        VendorPricingMetadataRepository.CalloutConfiguration config, String body
    ) {
        return VendorPricingAuthenticationService.appliesTo(config)
            ? VendorPricingAuthenticationService.send(config, body)
            : VendorPricingHttpTransport.send(config, body, null);
    }

    public static Map<String, Object> requireJson(VendorPricingHttpTransport.Response response, String stage) {
        if (response == null || response.success != true) {
            String code = response == null ? 'NO_RESPONSE' : response.code;
            throw new PricingException(stage + ' failed (' + code + ').');
        }
        Object raw;
        try {
            raw = JSON.deserializeUntyped(response.body);
        } catch (Exception error) {
            throw new PricingException(stage + ' returned invalid JSON.');
        }
        Map<String, Object> data = asMap(raw);
        if (data.isEmpty() || data.get('error') != null || data.get('succeeded') == false ||
            String.isNotBlank(toText(data.get('errorMessage')))) {
            throw new PricingException(stage + ' returned a vendor error.');
        }
        return data;
    }

    public static Map<String, Object> asMap(Object raw) {
        return raw instanceof Map<String, Object> ? (Map<String, Object>) raw : new Map<String, Object>();
    }

    public static List<Object> asList(Object raw) {
        return raw instanceof List<Object> ? (List<Object>) raw : new List<Object>();
    }

    public static String toText(Object raw) {
        if (raw instanceof String || raw instanceof Decimal || raw instanceof Integer || raw instanceof Long) {
            String value = String.valueOf(raw).trim();
            return String.isBlank(value) ? null : value;
        }
        return null;
    }

    public static Decimal toNumber(Object raw) {
        String value = toText(raw);
        if (value == null) return null;
        try {
            return Decimal.valueOf(value);
        } catch (System.TypeException error) {
            return null;
        }
    }

    public static Object at(Object node, String path) {
        if (String.isBlank(path)) return node;
        for (String key : path.split('[.]')) {
            node = asMap(node).get(key);
        }
        return node;
    }

    public static String countryCode(String raw) {
        String value = String.isBlank(raw) ? 'US' : raw.trim().toUpperCase();
        if (new Set<String>{'USA', 'UNITED STATES', 'UNITED STATES OF AMERICA'}.contains(value)) return 'US';
        if (value == 'CANADA') return 'CA';
        if (Pattern.compile('[A-Z]{2}').matcher(value).matches()) return value;
        throw new PricingException('Enter an ISO country code for the Repair Shop.');
    }

    public static void log(String vendor, String stage, String code, Integer status) {
        System.debug(LoggingLevel.WARN, 'VENDOR_PRICING ' + JSON.serialize(new Map<String, Object>{
            'vendor' => vendor, 'stage' => stage, 'code' => code, 'status' => status
        }));
    }
}