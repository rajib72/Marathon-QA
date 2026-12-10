/**
 * MIB-129: finds the VIN Detail record that matches a contract's VIN, so the
 * Auto Warranty contract page can link to it (component contractVinDetailLink).
 *
 * Contracts have no field pointing to VIN Detail. The match reuses
 * VinUtilityBulkified.resolveSquishVINsBulk, so it is identical to the logic
 * that copies VIN data onto contracts today (7 Squish VIN patterns, first match wins).
 */
public with sharing class ContractVinDetailController {

    public class VinDetailLink {
        @AuraEnabled public Id vinDetailId;
        @AuraEnabled public String squishVin;
    }

    /**
     * @param vin the contract's VIN (InsurancePolicy.VIN__c)
     * @return the matching VIN Detail's Id and Squish VIN, or null when the VIN is
     *         blank, isn't 17 characters, or has no VIN Detail match
     */
    @AuraEnabled(cacheable=true)
    public static VinDetailLink getVinDetailLink(String vin) {
        String cleanVin = vin == null ? null : vin.trim();
        if (String.isBlank(cleanVin) || cleanVin.length() != 17) {
            return null;
        }

        String squishVin = VinUtilityBulkified.resolveSquishVINsBulk(new Set<String>{ cleanVin }).get(cleanVin);
        if (squishVin == null) {
            return null;
        }

        List<VIN_Detail__c> details = [
            SELECT Id, VIN_SIGNI_PATTRN_MASK__c
            FROM VIN_Detail__c
            WHERE VIN_SIGNI_PATTRN_MASK__c = :squishVin
            LIMIT 1
        ];
        if (details.isEmpty()) {
            return null;
        }

        VinDetailLink link = new VinDetailLink();
        link.vinDetailId = details[0].Id;
        link.squishVin = details[0].VIN_SIGNI_PATTRN_MASK__c;
        return link;
    }
}