/**
 * MIB-177: saves Retell call notes. Runs as the Retell integration user
 * (PlatformEventSubscriberConfig RetellCallNoteTriggerConfig).
 */
trigger RetellCallNoteTrigger on Retell_Call_Note__e (after insert) {
    RetellCallNoteTriggerHandler.handleAfterInsert(Trigger.new);
}