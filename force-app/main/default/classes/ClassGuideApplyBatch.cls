/**
 * @description MIB-150. Background apply of Class Rules to VIN Details. One job runs at a time;
 * dispatch() starts the next piece of waiting work and each job calls it again when it finishes.
 *
 * Work, in order of priority:
 *  1. GUIDE: a guide waiting for a full apply (Apply_Status__c = Pending: just activated or Re-apply Guide).
 *     Re-checks every VIN Detail; sets exact counts on the guide and its rules.
 *  2. RULES: rules waiting to be applied (saved, edited, deactivated) on active guides.
 *     Re-checks the VINs whose ethnicity and make match the rules' new or old values.
 *  3. PENDING_VINS: VIN Details flagged Classification_Pending__c by a large load.
 * CLEAR (Stage 2) comes first: a deactivated guide (inactive, Apply_Status__c = Pending) is taken off
 * the VINs' Unclassified_Guides__c lists. Its VIN Classes stay, because rating still reads them.
 */
public without sharing class ClassGuideApplyBatch implements Database.Batchable<SObject>, Database.Stateful {

    public enum ApplyMode { CLEAR, GUIDE, RULES, PENDING_VINS }

    public static final Integer SCOPE_SIZE = 400;
    public static final String STATUS_PENDING = 'Pending';
    public static final String STATUS_APPLYING = 'Applying';
    public static final String STATUS_APPLIED = 'Applied';
    public static final String STATUS_ERROR = 'Error';
    static final String SCOPE_SEPARATOR = ' || ';

    /** Tests can switch dispatch off to unit test the engine alone. */
    @TestVisible static Boolean dispatchDisabled = false;
    static Boolean inFinish = false;

    @TestVisible ApplyMode jobMode;
    @TestVisible Set<Id> guideIds = new Set<Id>();
    @TestVisible Set<Id> ruleIds = new Set<Id>();
    @TestVisible Set<String> ethnicities = new Set<String>();
    @TestVisible Set<String> makes = new Set<String>();
    @TestVisible String clearName;
    @TestVisible ClassificationEngine.Result total = new ClassificationEngine.Result();

    public ClassGuideApplyBatch(ApplyMode jobMode) {
        this.jobMode = jobMode;
    }

    // ------------------------------------------------------------------ dispatch

    /**
     * Starts the next waiting job unless one is already running. Safe to call from triggers.
     * knownPendingVins: the caller has just flagged VIN Details as pending (avoids a VIN Detail
     * query in trigger context, where a non-selective query on a large object fails).
     */
    public static Id dispatch(Boolean knownPendingVins) {
        return dispatch(knownPendingVins, null);
    }

    static Id dispatch(Boolean knownPendingVins, Id currentJobId) {
        if (dispatchDisabled) {
            return null;
        }
        if ((System.isBatch() && !inFinish) || System.isFuture()) {
            // Can't start a batch from here; the running job's finish, or the next save, picks it up.
            return null;
        }
        Integer running = [
            SELECT COUNT() FROM AsyncApexJob
            WHERE ApexClass.Name = 'ClassGuideApplyBatch' AND JobType = 'BatchApex'
              AND Status IN ('Holding', 'Queued', 'Preparing', 'Processing') AND Id != :currentJobId];
        if (running > 0) {
            return null;
        }

        // 0. Clean-up after a guide is deactivated
        List<Class_Guide__c> cleared = [
            SELECT Id, Name FROM Class_Guide__c
            WHERE Active__c = false AND Apply_Status__c = :STATUS_PENDING
            ORDER BY LastModifiedDate LIMIT 1];
        if (!cleared.isEmpty()) {
            ClassGuideApplyBatch job = new ClassGuideApplyBatch(ApplyMode.CLEAR);
            job.guideIds.add(cleared[0].Id);
            job.clearName = cleared[0].Name;
            return Database.executeBatch(job, 2000);
        }

        // 1. Full guide apply
        List<Class_Guide__c> guides = [
            SELECT Id FROM Class_Guide__c
            WHERE Active__c = true AND Apply_Status__c = :STATUS_PENDING
            ORDER BY LastModifiedDate LIMIT 1];
        if (!guides.isEmpty()) {
            ClassGuideApplyBatch job = new ClassGuideApplyBatch(ApplyMode.GUIDE);
            job.guideIds.add(guides[0].Id);
            return Database.executeBatch(job, SCOPE_SIZE);
        }

        // 2. Rule applies
        List<Class_Rule__c> rules = [
            SELECT Id, Class_Guide__c, Ethnicity__c, Makes__c, Previous_Scope__c FROM Class_Rule__c
            WHERE Apply_Status__c = :STATUS_PENDING AND Class_Guide__r.Active__c = true
              AND Class_Guide__r.Apply_Status__c != :STATUS_PENDING
            ORDER BY LastModifiedDate LIMIT 200];
        if (!rules.isEmpty()) {
            ClassGuideApplyBatch job = new ClassGuideApplyBatch(ApplyMode.RULES);
            for (Class_Rule__c r : rules) {
                job.ruleIds.add(r.Id);
                job.guideIds.add(r.Class_Guide__c);
                job.ethnicities.addAll(ClassificationEngine.parseValues(r.Ethnicity__c));
                job.makes.addAll(ClassificationEngine.parseValues(r.Makes__c));
                for (List<String> s : parseScope(r.Previous_Scope__c)) {
                    job.ethnicities.addAll(ClassificationEngine.parseValues(s[0]));
                    job.makes.addAll(ClassificationEngine.parseValues(s[1]));
                }
            }
            return Database.executeBatch(job, SCOPE_SIZE);
        }

        // 3. VINs flagged by large loads
        Boolean pendingVins = knownPendingVins == true;
        if (!pendingVins && !Trigger.isExecuting) {
            pendingVins = ![SELECT Id FROM VIN_Detail__c WHERE Classification_Pending__c = true LIMIT 1].isEmpty();
        }
        if (pendingVins) {
            return Database.executeBatch(new ClassGuideApplyBatch(ApplyMode.PENDING_VINS), SCOPE_SIZE);
        }
        return null;
    }

    /** One line per edit: "<old ethnicity> || <old makes>". */
    public static String scopeLine(String ethnicity, String makesValue) {
        return (ethnicity == null ? '' : ethnicity) + SCOPE_SEPARATOR + (makesValue == null ? '' : makesValue);
    }

    /**
     * SOQL condition for VIN Details whose Unclassified_Guides__c lists this guide name
     * (names are separated by "; ", so match the whole name, not part of a longer one).
     */
    public static String unclassifiedWhere(String guideName, Map<String, Object> binds) {
        String n = escapeLike(guideName);
        binds.put('ugExact', guideName);
        binds.put('ugFirst', n + '; %');
        binds.put('ugLast', '%; ' + n);
        binds.put('ugMiddle', '%; ' + n + '; %');
        return '(Unclassified_Guides__c = :ugExact OR Unclassified_Guides__c LIKE :ugFirst'
            + ' OR Unclassified_Guides__c LIKE :ugLast OR Unclassified_Guides__c LIKE :ugMiddle)';
    }

    static String escapeLike(String s) {
        return s.replace('\\', '\\\\').replace('%', '\\%').replace('_', '\\_');
    }

    static List<List<String>> parseScope(String raw) {
        List<List<String>> out = new List<List<String>>();
        if (String.isBlank(raw)) {
            return out;
        }
        for (String line : raw.split('\n')) {
            List<String> parts = line.split('\\|\\|');
            if (parts.size() == 2) {
                out.add(new List<String>{ parts[0].trim(), parts[1].trim() });
            }
        }
        return out;
    }

    // ------------------------------------------------------------------ batch

    public Database.QueryLocator start(Database.BatchableContext bc) {
        markApplying();
        if (jobMode == ApplyMode.CLEAR) {
            Map<String, Object> binds = new Map<String, Object>();
            String whereClause = unclassifiedWhere(clearName, binds);
            return Database.getQueryLocatorWithBinds(
                'SELECT Id, Unclassified_Guides__c FROM VIN_Detail__c WHERE ' + whereClause, binds, AccessLevel.SYSTEM_MODE);
        }
        String q = 'SELECT ' + ClassificationEngine.vinSelectList() + ' FROM VIN_Detail__c';
        Set<String> scopeEthnicities = ethnicities;
        Set<String> scopeMakes = makes;
        if (jobMode == ApplyMode.PENDING_VINS) {
            q += ' WHERE Classification_Pending__c = true';
        } else if (jobMode == ApplyMode.RULES) {
            q += ' WHERE Ethnicity__c IN :scopeEthnicities AND MAK_NM__c IN :scopeMakes';
        }
        return Database.getQueryLocator(q);
    }

    public void execute(Database.BatchableContext bc, List<VIN_Detail__c> scope) {
        if (jobMode == ApplyMode.CLEAR) {
            clearScope(scope);
            return;
        }
        List<Class_Guide__c> guides = ClassificationEngine.activeGuides(jobMode == ApplyMode.PENDING_VINS ? null : guideIds);
        total.add(ClassificationEngine.classify(scope, guides, false));
    }

    public void finish(Database.BatchableContext bc) {
        try {
            saveCounts();
            if (total.errors > 0 || total.ties > 0) {
                QDX_Log.error('ClassGuideApplyBatch ' + jobMode + ': ' + total.summary());
                QDX_Log.publish();
            }
        } catch (Exception e) {
            QDX_Log.error('ClassGuideApplyBatch finish failed: ' + e.getMessage() + ' line ' + e.getLineNumber());
            QDX_Log.publish();
        }
        inFinish = true;
        try {
            dispatch(false, bc == null ? null : bc.getJobId());
        } finally {
            inFinish = false;
        }
    }

    void clearScope(List<VIN_Detail__c> scope) {
        String upper = clearName.toUpperCase();
        List<VIN_Detail__c> updates = new List<VIN_Detail__c>();
        for (VIN_Detail__c v : scope) {
            List<String> kept = new List<String>();
            Boolean removed = false;
            for (String t : (v.Unclassified_Guides__c == null ? '' : v.Unclassified_Guides__c).split(';')) {
                String name = t.trim();
                if (name.length() == 0) {
                    continue;
                }
                if (name.toUpperCase() == upper) {
                    removed = true;
                } else {
                    kept.add(name);
                }
            }
            if (removed) {
                updates.add(new VIN_Detail__c(Id = v.Id, Unclassified_Guides__c = kept.isEmpty() ? null : String.join(kept, '; ')));
            }
        }
        Boolean wasRunning = ClassificationEngine.isRunning;
        ClassificationEngine.isRunning = true;
        try {
            for (Database.SaveResult sr : Database.update(updates, false)) {
                if (sr.isSuccess()) {
                    total.updated++;
                } else {
                    total.errors++;
                    if (total.firstError == null) {
                        total.firstError = sr.getErrors()[0].getMessage().left(200);
                    }
                }
            }
        } finally {
            ClassificationEngine.isRunning = wasRunning;
        }
    }

    void markApplying() {
        if (jobMode == ApplyMode.CLEAR) {
            List<Class_Guide__c> gs = [SELECT Id FROM Class_Guide__c WHERE Id IN :guideIds];
            for (Class_Guide__c g : gs) {
                g.Apply_Status__c = STATUS_APPLYING;
            }
            update gs;
        } else if (jobMode == ApplyMode.GUIDE) {
            List<Class_Guide__c> gs = [SELECT Id FROM Class_Guide__c WHERE Id IN :guideIds];
            for (Class_Guide__c g : gs) {
                g.Apply_Status__c = STATUS_APPLYING;
            }
            update gs;
            List<Class_Rule__c> rs = [SELECT Id FROM Class_Rule__c WHERE Class_Guide__c IN :guideIds];
            for (Class_Rule__c r : rs) {
                r.Apply_Status__c = STATUS_APPLYING;
            }
            update rs;
        } else if (jobMode == ApplyMode.RULES) {
            List<Class_Rule__c> rs = [SELECT Id FROM Class_Rule__c WHERE Id IN :ruleIds];
            for (Class_Rule__c r : rs) {
                r.Apply_Status__c = STATUS_APPLYING;
            }
            update rs;
        }
    }

    void saveCounts() {
        Datetime now = System.now();
        String status = total.errors > 0 ? STATUS_ERROR : STATUS_APPLIED;
        String err = total.firstError == null ? null : total.firstError.left(255);

        if (jobMode == ApplyMode.CLEAR) {
            List<Class_Guide__c> gs = [SELECT Id, Apply_Status__c FROM Class_Guide__c WHERE Id IN :guideIds FOR UPDATE];
            for (Class_Guide__c g : gs) {
                if (total.errors == 0) {
                    g.Unclassified_VIN_Count__c = 0;
                }
                if (g.Apply_Status__c == STATUS_APPLYING) {
                    // Cleared: no apply status until the guide is activated again.
                    g.Apply_Status__c = total.errors > 0 ? STATUS_ERROR : null;
                }
            }
            update gs;
            return;
        }

        if (jobMode == ApplyMode.GUIDE) {
            List<Class_Guide__c> gs = [SELECT Id, Apply_Status__c FROM Class_Guide__c WHERE Id IN :guideIds FOR UPDATE];
            for (Class_Guide__c g : gs) {
                g.Unclassified_VIN_Count__c = valueOrZero(total.unclassifiedTotal, g.Id);
                g.Last_Applied__c = now;
                if (g.Apply_Status__c == STATUS_APPLYING) {
                    g.Apply_Status__c = status;
                }
            }
            update gs;
            List<Class_Rule__c> rs = [SELECT Id, Apply_Status__c FROM Class_Rule__c WHERE Class_Guide__c IN :guideIds FOR UPDATE];
            for (Class_Rule__c r : rs) {
                r.Matched_VIN_Count__c = valueOrZero(total.ruleTotal, r.Id);
                if (r.Apply_Status__c == STATUS_APPLYING) {
                    r.Apply_Status__c = status;
                    r.Apply_Error__c = err;
                    r.Last_Applied__c = now;
                    r.Previous_Scope__c = null;
                }
            }
            update rs;
            return;
        }

        // Partial apply: adjust counts by the deltas.
        Set<Id> deltaGuides = total.unclassifiedDelta.keySet();
        List<Class_Guide__c> gs = [SELECT Id, Unclassified_VIN_Count__c FROM Class_Guide__c WHERE Id IN :deltaGuides FOR UPDATE];
        for (Class_Guide__c g : gs) {
            Decimal c = (g.Unclassified_VIN_Count__c == null ? 0 : g.Unclassified_VIN_Count__c) + total.unclassifiedDelta.get(g.Id);
            g.Unclassified_VIN_Count__c = c < 0 ? 0 : c;
        }
        update gs;

        Set<Id> touched = new Set<Id>(total.ruleDelta.keySet());
        touched.addAll(ruleIds);
        List<Class_Rule__c> rs = [
            SELECT Id, Apply_Status__c, Matched_VIN_Count__c FROM Class_Rule__c WHERE Id IN :touched FOR UPDATE];
        for (Class_Rule__c r : rs) {
            if (total.ruleDelta.containsKey(r.Id)) {
                Decimal c = (r.Matched_VIN_Count__c == null ? 0 : r.Matched_VIN_Count__c) + total.ruleDelta.get(r.Id);
                r.Matched_VIN_Count__c = c < 0 ? 0 : c;
            }
            if (ruleIds.contains(r.Id) && r.Apply_Status__c == STATUS_APPLYING) {
                r.Apply_Status__c = status;
                r.Apply_Error__c = err;
                r.Last_Applied__c = now;
                r.Previous_Scope__c = null;
            }
        }
        update rs;
    }

    static Integer valueOrZero(Map<Id, Integer> m, Id k) {
        return m.containsKey(k) ? m.get(k) : 0;
    }
}