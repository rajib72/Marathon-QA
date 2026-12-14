/**
 * @description MIB-150. Class Rule trigger logic: tidies the criteria, sets Specificity, and queues
 * the background apply when a rule's criteria, class or Active flag change. Rules can't be deleted.
 */
public without sharing class ClassRuleTriggerHandler {

    /** Fields whose change means the rule must be re-applied. */
    static final List<String> APPLY_FIELDS = new List<String>(ClassificationEngine.RULE_CRITERIA_FIELDS);
    static {
        APPLY_FIELDS.add('Class__c');
        APPLY_FIELDS.add('Active__c');
    }

    public static void beforeInsert(List<Class_Rule__c> rules) {
        for (Class_Rule__c r : rules) {
            tidy(r);
            r.Specificity__c = ClassificationEngine.specificity(r);
            r.Apply_Status__c = ClassGuideApplyBatch.STATUS_PENDING;
            r.Apply_Error__c = null;
            if (r.Matched_VIN_Count__c == null) {
                r.Matched_VIN_Count__c = 0;
            }
        }
    }

    public static void beforeUpdate(List<Class_Rule__c> rules, Map<Id, Class_Rule__c> oldMap) {
        for (Class_Rule__c r : rules) {
            Class_Rule__c old = oldMap.get(r.Id);
            tidy(r);
            r.Specificity__c = ClassificationEngine.specificity(r);
            if (!needsApply(r, old)) {
                continue;
            }
            r.Apply_Status__c = ClassGuideApplyBatch.STATUS_PENDING;
            r.Apply_Error__c = null;
            if (ClassificationEngine.differs(r.Ethnicity__c, old.Ethnicity__c) || ClassificationEngine.differs(r.Makes__c, old.Makes__c)) {
                String line = ClassGuideApplyBatch.scopeLine(old.Ethnicity__c, old.Makes__c);
                String prev = r.Previous_Scope__c;
                r.Previous_Scope__c = String.isBlank(prev) ? line : prev + '\n' + line;
            }
        }
    }

    public static void beforeDelete(List<Class_Rule__c> rules) {
        for (Class_Rule__c r : rules) {
            r.addError('Class Rules can\'t be deleted. Untick Active instead, so the change is applied to the VINs.');
        }
    }

    public static void afterSave(List<Class_Rule__c> rules) {
        for (Class_Rule__c r : rules) {
            if (r.Apply_Status__c == ClassGuideApplyBatch.STATUS_PENDING) {
                ClassGuideApplyBatch.dispatch(false);
                return;
            }
        }
    }

    static Boolean needsApply(Class_Rule__c r, Class_Rule__c old) {
        for (String f : APPLY_FIELDS) {
            if (ClassificationEngine.differs(r.get(f), old.get(f))) {
                return true;
            }
        }
        return false;
    }

    /** Trims each value, drops empty and repeated values, and joins them with "; ". */
    @TestVisible
    static void tidy(Class_Rule__c r) {
        for (String f : ClassificationEngine.RULE_CRITERIA_FIELDS) {
            String raw = (String) r.get(f);
            if (raw == null) {
                continue;
            }
            List<String> kept = new List<String>();
            Set<String> seen = new Set<String>();
            for (String part : raw.split('[;\\n]')) {
                String v = part.trim();
                if (v.length() > 0 && !seen.contains(v.toUpperCase())) {
                    seen.add(v.toUpperCase());
                    kept.add(v);
                }
            }
            r.put(f, kept.isEmpty() ? null : String.join(kept, '; '));
        }
        if (r.Class__c != null) {
            r.Class__c = r.Class__c.trim();
        }
    }
}