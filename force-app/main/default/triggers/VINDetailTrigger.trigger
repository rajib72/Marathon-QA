/**
* @author Waidehee Kuradkar
* @dateModified 2025-05-19
* @description Trigger on Vin Detail object
* MIB-150: before insert/update added for the Class Rules engine hand-off (see VINDetailTriggerHandler).
*/
trigger VINDetailTrigger on VIN_Detail__c (before insert, before update, after insert, after update) {
    if(UtilityClass.triggerActiveCheck('VIN_Detail__c') ){
        if (Trigger.isBefore && Trigger.isInsert){
            VINDetailTriggerHandler.handleBeforeInsert(Trigger.new);
        }

        if (Trigger.isBefore && Trigger.isUpdate){
            VINDetailTriggerHandler.handleBeforeUpdate(Trigger.new, Trigger.oldMap);
        }

        if (Trigger.isAfter && Trigger.isInsert){
            VINDetailTriggerHandler.handleAfterInsert(Trigger.new, Trigger.oldMap, Trigger.isUpdate); 
        }  
        
        if (Trigger.isAfter && Trigger.isUpdate){
            VINDetailTriggerHandler.handleAfterUpdate(Trigger.new, Trigger.oldMap, Trigger.isUpdate); 
        }             
    }

}