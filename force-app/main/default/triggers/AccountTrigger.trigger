trigger AccountTrigger on Account (after insert) {
    if (UtilityClass.triggerActiveCheck('Account')) {
        if (Trigger.isAfter && Trigger.isInsert) {
            AccountTriggerHandler.handleAfterInsert(Trigger.new);
        }
    }
}
