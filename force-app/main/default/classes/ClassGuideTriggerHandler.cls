/**
 * @description MIB-150. Class Guide trigger logic: guide names must be unique (rating finds VIN
 * Classes by name), activating a guide queues a full apply, deactivating it queues the clean-up of its
 * unclassified flags (Stage 2), and active guides can't be deleted.
 */
public without sharing class ClassGuideTriggerHandler {

    public static void beforeInsert(List<Class_Guide__c> guides) {
        checkUniqueNames(guides);
        for (Class_Guide__c g : guides) {
            g.Apply_Status__c = g.Active__c == true ? ClassGuideApplyBatch.STATUS_PENDING : null;
        }
    }

    public static void beforeUpdate(List<Class_Guide__c> guides, Map<Id, Class_Guide__c> oldMap) {
        List<Class_Guide__c> renamed = new List<Class_Guide__c>();
        for (Class_Guide__c g : guides) {
            Class_Guide__c old = oldMap.get(g.Id);
            if (ClassificationEngine.differs(g.Name, old.Name)) {
                renamed.add(g);
            }
            if (g.Active__c == true && old.Active__c != true) {
                g.Apply_Status__c = ClassGuideApplyBatch.STATUS_PENDING;
            } else if (g.Active__c != true && old.Active__c == true) {
                // Deactivated: the background job takes the guide off the VINs' unclassified lists.
                // Its VIN Classes stay, because rating still reads them by guide name.
                g.Apply_Status__c = ClassGuideApplyBatch.STATUS_PENDING;
            }
        }
        checkUniqueNames(renamed);
    }

    public static void beforeDelete(List<Class_Guide__c> guides) {
        for (Class_Guide__c g : guides) {
            if (g.Active__c == true) {
                g.addError('Deactivate the class guide before deleting it.');
            }
        }
    }

    public static void afterSave(List<Class_Guide__c> guides) {
        for (Class_Guide__c g : guides) {
            if (g.Apply_Status__c == ClassGuideApplyBatch.STATUS_PENDING) {
                ClassGuideApplyBatch.dispatch(false);
                return;
            }
        }
    }

    static void checkUniqueNames(List<Class_Guide__c> guides) {
        if (guides.isEmpty()) {
            return;
        }
        Map<String, Class_Guide__c> byName = new Map<String, Class_Guide__c>();
        for (Class_Guide__c g : guides) {
            String n = g.Name == null ? '' : g.Name.trim().toUpperCase();
            if (byName.containsKey(n)) {
                g.Name.addError('Another class guide in this save has the same name.');
            } else {
                byName.put(n, g);
            }
        }
        Set<String> names = byName.keySet();
        for (Class_Guide__c other : [SELECT Id, Name FROM Class_Guide__c WHERE Name IN :names]) {
            Class_Guide__c g = byName.get(other.Name.toUpperCase());
            if (g != null && g.Id != other.Id) {
                g.Name.addError('A class guide with this name already exists. Rating finds classes by guide name, so names must be unique.');
            }
        }
    }
}