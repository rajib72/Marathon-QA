/**
 * @description MIB-150 Stage 3. Differences report (dry run): classifies every VIN Detail against one guide's
 * active rules WITHOUT saving anything, compares the result with the VIN Class that rating reads today
 * (same guide name), and saves a CSV file on the guide, grouped by outcome, make, model and classes.
 * On an inactive guide it also fills Matched VIN Count on its rules and Unclassified VIN Count on the guide,
 * so rules that win no VIN stand out. Started after a migration, or by the guide's "Differences Report" action.
 *
 * Outcomes:
 *  - Class changes: the VIN has a class today and the rules give another one.
 *  - Loses class: the VIN has a class today and no rule matches it.
 *  - Gets a class (blank today): the VIN has a row with no class today; a rule gives it one.
 *  - Gets a class (no row today): the VIN has no class for this guide today; a rule gives it one.
 *  - Still unclassified: no class today and no rule matches.
 *  - Same class: counted only (not listed).
 */
public without sharing class ClassGuideDifferencesBatch implements Database.Batchable<SObject>, Database.Stateful {

    public static final Integer SCOPE_SIZE = 400;
    @TestVisible static Integer maxLines = 10000;

    public static final String CHANGES = 'Class changes';
    public static final String LOSES = 'Loses class (no rule matches)';
    public static final String GETS_BLANK = 'Gets a class (blank today)';
    public static final String GETS_NEW = 'Gets a class (no row today)';
    public static final String STILL = 'Still unclassified';
    public static final String SAME = 'Same class';
    static final List<String> OUTCOME_ORDER = new List<String>{ CHANGES, LOSES, GETS_BLANK, GETS_NEW, STILL };

    @TestVisible Id guideId;
    @TestVisible Map<String, Integer> outcomeCounts = new Map<String, Integer>();
    @TestVisible Map<String, Line> lines = new Map<String, Line>();
    @TestVisible ClassificationEngine.Result total = new ClassificationEngine.Result();
    Boolean truncated = false;

    public class Line {
        public String outcome;
        public String make;
        public String model;
        public String oldClass;
        public String newClass;
        public Id ruleId;
        public Integer count = 0;
        public String minYear;
        public String maxYear;
        public String example;
    }

    public ClassGuideDifferencesBatch(Id guideId) {
        this.guideId = guideId;
    }

    public Database.QueryLocator start(Database.BatchableContext bc) {
        return Database.getQueryLocator('SELECT ' + ClassificationEngine.vinSelectList() + ', MDL_YR__c FROM VIN_Detail__c');
    }

    public void execute(Database.BatchableContext bc, List<VIN_Detail__c> scope) {
        Class_Guide__c g = guide();
        ClassificationEngine.Result r = ClassificationEngine.classify(scope, new List<Class_Guide__c>{ g }, true);
        total.add(r);
        Map<Id, VIN_Detail__c> byId = new Map<Id, VIN_Detail__c>(scope);
        for (ClassificationEngine.Change c : r.changes) {
            String o = outcome(c);
            count(o, 1);
            if (o == SAME) {
                continue;
            }
            addLine(o, byId.get(c.vinId), c);
        }
        // VINs the engine reported nothing for already have this guide's own row with the same class.
        count(SAME, scope.size() - r.changes.size());
    }

    @TestVisible
    static String outcome(ClassificationEngine.Change c) {
        Boolean hadRow = c.action == 'SkippedOld' || c.action == 'Link' || c.action == 'Update' || c.action == 'Delete';
        if (!hadRow) {
            return c.newClass == null ? STILL : GETS_NEW;
        }
        if (c.newClass == null) {
            return String.isBlank(c.oldClass) ? STILL : LOSES;
        }
        if (String.isBlank(c.oldClass)) {
            return GETS_BLANK;
        }
        return c.oldClass.trim().equalsIgnoreCase(c.newClass.trim()) ? SAME : CHANGES;
    }

    void count(String outcome, Integer n) {
        outcomeCounts.put(outcome, (outcomeCounts.containsKey(outcome) ? outcomeCounts.get(outcome) : 0) + n);
    }

    void addLine(String outcome, VIN_Detail__c v, ClassificationEngine.Change c) {
        String make = v == null ? '' : v.MAK_NM__c;
        String model = v == null ? '' : v.MDL_DESC__c;
        String k = outcome + '|' + make + '|' + model + '|' + c.oldClass + '|' + c.newClass + '|' + c.ruleId;
        Line l = lines.get(k);
        if (l == null) {
            if (lines.size() >= maxLines) {
                truncated = true;
                k = outcome + '|*';
                l = lines.get(k);
                if (l == null) {
                    l = new Line();
                    l.outcome = outcome;
                    l.make = '(other makes and models: report line limit reached)';
                    l.model = '';
                    lines.put(k, l);
                }
            } else {
                l = new Line();
                l.outcome = outcome;
                l.make = make;
                l.model = model;
                l.oldClass = c.oldClass;
                l.newClass = c.newClass;
                l.ruleId = c.ruleId;
                lines.put(k, l);
            }
        }
        l.count++;
        String year = v == null ? null : v.MDL_YR__c;
        if (year != null) {
            if (l.minYear == null || year < l.minYear) {
                l.minYear = year;
            }
            if (l.maxYear == null || year > l.maxYear) {
                l.maxYear = year;
            }
        }
        if (l.example == null && v != null) {
            l.example = v.VIN_SIGNI_PATTRN_MASK__c;
        }
    }

    Class_Guide__c guide() {
        return [SELECT Id, Name, Active__c, Partner__c, Purchase_Type__c, Take_Over_Existing_Classes__c
                FROM Class_Guide__c WHERE Id = :guideId];
    }

    public void finish(Database.BatchableContext bc) {
        try {
            Class_Guide__c g = guide();
            Set<Id> ruleIds = new Set<Id>();
            for (Line l : lines.values()) {
                if (l.ruleId != null) {
                    ruleIds.add(l.ruleId);
                }
            }
            Map<Id, Class_Rule__c> rules = new Map<Id, Class_Rule__c>([SELECT Id, Name FROM Class_Rule__c WHERE Id IN :ruleIds]);

            Map<String, Integer> rank = new Map<String, Integer>();
            for (Integer i = 0; i < OUTCOME_ORDER.size(); i++) {
                rank.put(OUTCOME_ORDER[i], i);
            }
            List<String> sortKeys = new List<String>();
            Map<String, Line> bySort = new Map<String, Line>();
            Integer n = 0;
            for (Line l : lines.values()) {
                String sk = String.valueOf(rank.get(l.outcome)) + '|' + (l.make == null ? '' : l.make.toUpperCase()) + '|'
                    + (l.model == null ? '' : l.model.toUpperCase()) + '|' + l.oldClass + '|' + l.newClass + '|' + (n++);
                sortKeys.add(sk);
                bySort.put(sk, l);
            }
            sortKeys.sort();

            List<String> csv = new List<String>{ ClassGuideMigration.csvLine(new List<Object>{
                'Outcome', 'Make', 'Model', 'Years', 'Class today', 'Class from rules', 'Rule', 'VINs', 'Example Squish VIN' }) };
            for (String sk : sortKeys) {
                Line l = bySort.get(sk);
                String years = l.minYear == null ? '' : (l.minYear == l.maxYear ? l.minYear : l.minYear + '-' + l.maxYear);
                csv.add(ClassGuideMigration.csvLine(new List<Object>{
                    l.outcome, l.make, l.model, years, l.oldClass, l.newClass,
                    l.ruleId == null || !rules.containsKey(l.ruleId) ? '' : rules.get(l.ruleId).Name, l.count, l.example }));
            }

            List<String> parts = new List<String>();
            for (String o : new List<String>{ SAME, CHANGES, LOSES, GETS_BLANK, GETS_NEW, STILL }) {
                parts.add(o + ' ' + (outcomeCounts.containsKey(o) ? outcomeCounts.get(o) : 0));
            }
            String summary = 'Differences (dry run, nothing saved) for "' + g.Name + '" on ' + ClassGuideMigration.stamp()
                + ': ' + total.vinCount + ' VINs. ' + String.join(parts, '; ') + '. Rule ties: ' + total.ties + '.'
                + (truncated ? ' Line limit reached: the rest is grouped under "other makes and models".' : '');
            ClassGuideMigration.saveFile(g.Id, 'Differences - ' + g.Name + ' - ' + ClassGuideMigration.stamp(), summary, String.join(csv, ''));

            if (g.Active__c != true) {
                saveCounts(g);
            }
        } catch (Exception e) {
            QDX_Log.error('ClassGuideDifferencesBatch ' + guideId + ' failed: ' + e.getMessage() + ' line ' + e.getLineNumber());
            QDX_Log.publish();
        }
    }

    /** Counts on an inactive guide (an active guide's counts belong to the apply job). */
    void saveCounts(Class_Guide__c g) {
        g.Unclassified_VIN_Count__c = total.unclassifiedTotal.containsKey(g.Id) ? total.unclassifiedTotal.get(g.Id) : 0;
        update g;
        List<Class_Rule__c> rs = [SELECT Id FROM Class_Rule__c WHERE Class_Guide__c = :g.Id];
        for (Class_Rule__c r : rs) {
            r.Matched_VIN_Count__c = total.ruleTotal.containsKey(r.Id) ? total.ruleTotal.get(r.Id) : 0;
        }
        update rs;
    }
}