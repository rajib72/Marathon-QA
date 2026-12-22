/**
* @description: Prevents overlapping active Reinsurance
* Allocation Configuration records for the same Client
* and Product.
*/
public with sharing class ReinsuranceAlloConfigTriggerHandler {

    public static void validateOverlappingConfigurations(
        List<Reinsurance_Allocation_Configuration__c> newRecords
    ) {

        Set<Id> accountIds = new Set<Id>();
        Set<String> products = new Set<String>();
        Set<Id> configurationIds = new Set<Id>();

        List<Reinsurance_Allocation_Configuration__c> activeRecords =
            new List<Reinsurance_Allocation_Configuration__c>();

        for (Reinsurance_Allocation_Configuration__c rec : newRecords) {

            if (rec.Id != null) {
                configurationIds.add(rec.Id);
            }

            if (rec.Active__c != true) {
                continue;
            }

            if (rec.Account__c == null ||
                String.isBlank(rec.Product__c) ||
                rec.Start_Date__c == null) {

                rec.addError(
                    'Client, Product and Start Date are required ' +
                    'for an active Reinsurance Configuration.'
                );

                continue;
            }

            if (rec.End_Date__c != null &&
                rec.End_Date__c < rec.Start_Date__c) {

                rec.addError(
                    'End Date cannot be earlier than Start Date.'
                );

                continue;
            }

            accountIds.add(rec.Account__c);
            products.add(rec.Product__c);
            activeRecords.add(rec);
        }

        if (activeRecords.isEmpty()) {
            return;
        }

        // Fetch existing active configurations.
        List<Reinsurance_Allocation_Configuration__c> existingRecords = [
            SELECT Id,
                   Name,
                   Account__c,
                   Product__c,
                   Start_Date__c,
                   End_Date__c
            FROM Reinsurance_Allocation_Configuration__c
            WHERE Active__c = true
            AND Account__c IN :accountIds
            AND Product__c IN :products
            AND Id NOT IN :configurationIds
        ];

        // Compare incoming records with existing records.
        for (Reinsurance_Allocation_Configuration__c newRec :
             activeRecords) {

            for (Reinsurance_Allocation_Configuration__c existingRec :
                 existingRecords) {

                if (isOverlapping(newRec, existingRec)) {

                    newRec.addError(
                        'An active Reinsurance Allocation Configuration ' +
                        'already exists for the same Client and Product ' +
                        'with an overlapping date range. ' +
                        'Existing Configuration: ' + existingRec.Name
                    );

                    break;
                }
            }
        }

        // Check overlapping records in the same transaction.
        for (Integer i = 0; i < activeRecords.size(); i++) {

            for (Integer j = i + 1; j < activeRecords.size(); j++) {

                if (isOverlapping(activeRecords[i], activeRecords[j])) {

                    String errorMessage =
                        'Multiple active Reinsurance Configurations ' +
                        'for the same Client and Product cannot have ' +
                        'overlapping date ranges.';

                    activeRecords[i].addError(errorMessage);
                    activeRecords[j].addError(errorMessage);
                }
            }
        }
    }

    private static Boolean isOverlapping(
        Reinsurance_Allocation_Configuration__c firstRec,
        Reinsurance_Allocation_Configuration__c secondRec
    ) {

        if (firstRec.Account__c != secondRec.Account__c ||
            firstRec.Product__c != secondRec.Product__c ||
            firstRec.Start_Date__c == null ||
            secondRec.Start_Date__c == null) {

            return false;
        }

        return (
            (firstRec.End_Date__c == null ||
             secondRec.Start_Date__c <= firstRec.End_Date__c)
            &&
            (secondRec.End_Date__c == null ||
             firstRec.Start_Date__c <= secondRec.End_Date__c)
        );
    }

public static void validateDuplicateReinsuranceCompanies(
    List<Reinsurance_Allocation_Configuration__c> newRecords
) {

    for (Reinsurance_Allocation_Configuration__c rec : newRecords) {

        Set<String> companyNames = new Set<String>();

        for (Integer i = 1; i <= 5; i++) {

            String companyName = (String) rec.get(
                'Reinsurance_Company_' + i + '__c'
            );

            if (String.isBlank(companyName)) {
                continue;
            }

            String normalizedName =
                companyName.trim().toLowerCase();

            if (companyNames.contains(normalizedName)) {

                rec.addError(
                    'Duplicate Reinsurance Company is not allowed: '
                    + companyName
                );

                break;
            }

            companyNames.add(normalizedName);
        }
    }
}
}