/**
 * @description MIB-150. Trigger on Class Rule. Logic in ClassRuleTriggerHandler.
 */
trigger ClassRuleTrigger on Class_Rule__c (before insert, before update, before delete, after insert, after update) {
    if (UtilityClass.triggerActiveCheck('Class_Rule__c')) {
        if (Trigger.isBefore && Trigger.isInsert) {
            ClassRuleTriggerHandler.beforeInsert(Trigger.new);
        } else if (Trigger.isBefore && Trigger.isUpdate) {
            ClassRuleTriggerHandler.beforeUpdate(Trigger.new, Trigger.oldMap);
        } else if (Trigger.isBefore && Trigger.isDelete) {
            ClassRuleTriggerHandler.beforeDelete(Trigger.old);
        } else if (Trigger.isAfter) {
            ClassRuleTriggerHandler.afterSave(Trigger.new);
        }
    }
}