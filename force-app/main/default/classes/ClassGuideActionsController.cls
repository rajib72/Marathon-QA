/**
 * @description MIB-150 Stage 2. Actions on a Class Guide:
 *  - Clone Guide: copies the guide and its active rules into a new, inactive guide (rules Pending),
 *    so classes can be adjusted before it is activated.
 *  - Re-apply Guide: queues a full background apply of an active guide.
 *  - Unclassified VINs: count and first VINs that no active rule of the guide matches.
 */
public with sharing class ClassGuideActionsController {

    static final Integer UNCLASSIFIED_ROWS = 50;

    public class GuideInfo {
        @AuraEnabled public Id guideId;
        @AuraEnabled public String name;
        @AuraEnabled public String partner;
        @AuraEnabled public String purchaseType;
        @AuraEnabled public Boolean active;
        @AuraEnabled public String applyStatus;
        @AuraEnabled public Integer activeRuleCount;
        @AuraEnabled public List<String> partnerOptions;
        @AuraEnabled public List<String> purchaseTypeOptions;
    }

    public class Unclassified {
        @AuraEnabled public Integer count;
        @AuraEnabled public List<VIN_Detail__c> rows;
        @AuraEnabled public String guideName;
        @AuraEnabled public Boolean active;
    }

    @AuraEnabled
    public static GuideInfo getGuide(Id guideId) {
        try {
            Class_Guide__c g = [SELECT Id, Name, Partner__c, Purchase_Type__c, Active__c, Apply_Status__c,
                                       (SELECT Id FROM Class_Rules__r WHERE Active__c = true)
                                FROM Class_Guide__c WHERE Id = :guideId];
            GuideInfo i = new GuideInfo();
            i.guideId = g.Id;
            i.name = g.Name;
            i.partner = g.Partner__c;
            i.purchaseType = g.Purchase_Type__c;
            i.active = g.Active__c;
            i.applyStatus = g.Apply_Status__c;
            i.activeRuleCount = g.Class_Rules__r.size();
            i.partnerOptions = picklist(Class_Guide__c.Partner__c.getDescribe());
            i.purchaseTypeOptions = picklist(Class_Guide__c.Purchase_Type__c.getDescribe());
            return i;
        } catch (Exception e) {
            throw auraError(e);
        }
    }

    /** Copies the guide and its active rules. Returns the new guide's Id. */
    @AuraEnabled
    public static Id cloneGuide(Id sourceId, String name, String partner, String purchaseType) {
        Savepoint sp = Database.setSavepoint();
        try {
            if (String.isBlank(name)) {
                throw new ActionException('Enter a name for the new guide.');
            }
            if (String.isBlank(partner)) {
                throw new ActionException('Pick a partner.');
            }
            Class_Guide__c copy = new Class_Guide__c(
                Name = name.trim(), Partner__c = partner, Purchase_Type__c = String.isBlank(purchaseType) ? null : purchaseType,
                Active__c = false, Cloned_From__c = sourceId);
            insert copy;
            List<Class_Rule__c> rules = new List<Class_Rule__c>();
            for (Class_Rule__c r : [
                    SELECT Class__c, Ethnicity__c, Makes__c, Models__c, Body_Styles__c, Trims__c, Engines__c,
                           Cylinders__c, Aspiration__c, Fuels__c, Drives__c, Tonnages__c, VIN_Prefixes__c
                    FROM Class_Rule__c WHERE Class_Guide__c = :sourceId AND Active__c = true ORDER BY CreatedDate, Id]) {
                Class_Rule__c c = r.clone(false, true, false, false);
                c.Class_Guide__c = copy.Id;
                c.Active__c = true;
                rules.add(c);
            }
            insert rules;
            return copy.Id;
        } catch (DmlException e) {
            Database.rollback(sp);
            throw auraError(new ActionException(e.getDmlMessage(0)));
        } catch (Exception e) {
            Database.rollback(sp);
            throw auraError(e);
        }
    }

    /** Queues a full apply of an active guide. */
    @AuraEnabled
    public static String reapplyGuide(Id guideId) {
        try {
            Class_Guide__c g = [SELECT Id, Active__c, Apply_Status__c FROM Class_Guide__c WHERE Id = :guideId];
            if (g.Active__c != true) {
                throw new ActionException('Activate the guide first; activating it applies all its rules.');
            }
            if (g.Apply_Status__c == ClassGuideApplyBatch.STATUS_PENDING || g.Apply_Status__c == ClassGuideApplyBatch.STATUS_APPLYING) {
                return 'A full apply is already ' + g.Apply_Status__c.toLowerCase() + '.';
            }
            g.Apply_Status__c = ClassGuideApplyBatch.STATUS_PENDING;
            update g;
            return 'Full apply queued. Apply Status on the guide shows its progress.';
        } catch (Exception e) {
            throw auraError(e);
        }
    }

    /** VINs that no active rule of the guide matches (count and the first rows). */
    @AuraEnabled
    public static Unclassified getUnclassified(Id guideId) {
        try {
            Class_Guide__c g = [SELECT Name, Active__c FROM Class_Guide__c WHERE Id = :guideId];
            Map<String, Object> binds = new Map<String, Object>();
            String whereClause = ClassGuideApplyBatch.unclassifiedWhere(g.Name, binds);
            Unclassified u = new Unclassified();
            u.guideName = g.Name;
            u.active = g.Active__c;
            u.count = Database.countQueryWithBinds(
                'SELECT COUNT() FROM VIN_Detail__c WHERE ' + whereClause, binds, AccessLevel.SYSTEM_MODE);
            u.rows = (List<VIN_Detail__c>) Database.queryWithBinds(
                'SELECT Id, Name, VIN_SIGNI_PATTRN_MASK__c, Ethnicity__c, MAK_NM__c, MDL_DESC__c, MDL_YR__c, TRIM_DESC__c '
                + 'FROM VIN_Detail__c WHERE ' + whereClause + ' ORDER BY MAK_NM__c, MDL_DESC__c, MDL_YR__c DESC LIMIT '
                + UNCLASSIFIED_ROWS, binds, AccessLevel.SYSTEM_MODE);
            return u;
        } catch (Exception e) {
            throw auraError(e);
        }
    }

    static List<String> picklist(Schema.DescribeFieldResult d) {
        List<String> out = new List<String>();
        for (Schema.PicklistEntry e : d.getPicklistValues()) {
            if (e.isActive()) {
                out.add(e.getValue());
            }
        }
        return out;
    }

    static AuraHandledException auraError(Exception e) {
        String msg = e instanceof ActionException ? e.getMessage() : 'Something went wrong: ' + e.getMessage();
        AuraHandledException a = new AuraHandledException(msg);
        a.setMessage(msg);
        return a;
    }

    public class ActionException extends Exception {}
}