trigger ReinsuranceAllocationConfigTrigger
on Reinsurance_Allocation_Configuration__c
(before insert, before update) {

    if (Trigger.isBefore) {

        if (Trigger.isInsert || Trigger.isUpdate) {

            // Existing overlapping date validation
            ReinsuranceAlloConfigTriggerHandler.validateOverlappingConfigurations(Trigger.new);

            // New duplicate company validation
            ReinsuranceAlloConfigTriggerHandler.validateDuplicateReinsuranceCompanies(Trigger.new);
        }
    }
}