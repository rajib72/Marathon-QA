/**
 * @description MIB-150. Trigger on Class Guide. Logic in ClassGuideTriggerHandler.
 */
trigger ClassGuideTrigger on Class_Guide__c (before insert, before update, before delete, after insert, after update) {
    if (UtilityClass.triggerActiveCheck('Class_Guide__c')) {
        if (Trigger.isBefore && Trigger.isInsert) {
            ClassGuideTriggerHandler.beforeInsert(Trigger.new);
        } else if (Trigger.isBefore && Trigger.isUpdate) {
            ClassGuideTriggerHandler.beforeUpdate(Trigger.new, Trigger.oldMap);
        } else if (Trigger.isBefore && Trigger.isDelete) {
            ClassGuideTriggerHandler.beforeDelete(Trigger.old);
        } else if (Trigger.isAfter) {
            ClassGuideTriggerHandler.afterSave(Trigger.new);
        }
    }
}