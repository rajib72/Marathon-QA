/**
 * @description MIB-150 Stage 3. Reads every old VIN Class of one guide name (no Class Guide lookup), groups the
 * rows by their old Rule text and class, and creates an inactive Class Guide with one Class Rule per old rule.
 * Started by ClassGuideMigration.migrate(name).
 *
 * Choices:
 *  - Old texts that read the same (spacing, letter case, value order aside) become one rule.
 *  - If one old rule has rows with different classes, the class on most rows wins; the others are noted.
 *  - Old rules whose rows have no class at all are migrated with class NO_CLASS_DEFAULT (NE, decided by the
 *    SF admin 2026-12-11: Health CAR's blank-class rows); the rule's Migration Source says so.
 *  - Rules are created most recently applied first. At equal specificity the oldest rule wins, so the
 *    rule the old builder applied last keeps winning, as it did on the VIN Classes.
 */
public without sharing class ClassGuideMigrationBatch implements Database.Batchable<SObject>, Database.Stateful {

    public static final Integer SCOPE_SIZE = 2000;
    static final Integer SOURCE_MAX = 32000;
    /** Class given to old rules whose rows have no class (SF admin, 2026-12-11). */
    public static final String NO_CLASS_DEFAULT = 'NE';

    @TestVisible String guideName;
    Boolean runDifferences;
    @TestVisible Integer rowCount = 0;
    @TestVisible Map<String, RuleGroup> groups = new Map<String, RuleGroup>();
    @TestVisible Map<String, Skipped> skippedRules = new Map<String, Skipped>();
    Map<String, Integer> partners = new Map<String, Integer>();
    @TestVisible Id guideId;
    @TestVisible Integer rulesCreated = 0;

    public class Variant {
        public String cls;
        public Integer rows = 0;
        public Datetime lastApplied;
    }

    public class RuleGroup implements Comparable {
        public Map<String, String> criteria;
        public Boolean allMakes;
        public String sampleText;
        public Integer rows = 0;
        public Datetime lastApplied;
        public Map<String, Variant> byClass = new Map<String, Variant>();

        /** Most recently applied first. */
        public Integer compareTo(Object other) {
            RuleGroup o = (RuleGroup) other;
            if (lastApplied == o.lastApplied) {
                return 0;
            }
            if (lastApplied == null) {
                return 1;
            }
            if (o.lastApplied == null) {
                return -1;
            }
            return lastApplied > o.lastApplied ? -1 : 1;
        }
    }

    public class Skipped {
        public String reason;
        public String text;
        public String cls;
        public Integer rows = 0;
    }

    public ClassGuideMigrationBatch(String guideName, Boolean runDifferences) {
        this.guideName = guideName;
        this.runDifferences = runDifferences == true;
    }

    public Database.QueryLocator start(Database.BatchableContext bc) {
        String name = guideName;
        return Database.getQueryLocator([
            SELECT Id, Rule__c, Class__c, Partner__c, LastModifiedDate
            FROM VIN_Class__c
            WHERE Class_Guide_Name__c = :name AND Class_Guide__c = null]);
    }

    public void execute(Database.BatchableContext bc, List<VIN_Class__c> scope) {
        Map<String, ClassGuideMigration.ParsedRule> cache = new Map<String, ClassGuideMigration.ParsedRule>();
        for (VIN_Class__c vc : scope) {
            rowCount++;
            if (vc.Partner__c != null) {
                partners.put(vc.Partner__c, (partners.containsKey(vc.Partner__c) ? partners.get(vc.Partner__c) : 0) + 1);
            }
            String text = vc.Rule__c == null ? '' : vc.Rule__c;
            ClassGuideMigration.ParsedRule p = cache.get(text);
            if (p == null) {
                p = ClassGuideMigration.parse(text);
                cache.put(text, p);
            }
            String cls = vc.Class__c == null ? '' : vc.Class__c.trim();
            if (!p.isValid()) {
                skip(String.join(p.problems, '; '), text, cls, 1);
                continue;
            }
            String k = p.key();
            RuleGroup g = groups.get(k);
            if (g == null) {
                g = new RuleGroup();
                g.criteria = p.criteria;
                g.allMakes = p.allMakes;
                g.sampleText = text;
                groups.put(k, g);
            }
            g.rows++;
            if (g.lastApplied == null || vc.LastModifiedDate > g.lastApplied) {
                g.lastApplied = vc.LastModifiedDate;
            }
            Variant v = g.byClass.get(cls.toUpperCase());
            if (v == null) {
                v = new Variant();
                v.cls = cls;
                g.byClass.put(cls.toUpperCase(), v);
            }
            v.rows++;
            if (v.lastApplied == null || vc.LastModifiedDate > v.lastApplied) {
                v.lastApplied = vc.LastModifiedDate;
            }
        }
    }

    void skip(String reason, String text, String cls, Integer rows) {
        String k = reason + '\u0001' + text + '\u0001' + cls;
        Skipped s = skippedRules.get(k);
        if (s == null) {
            s = new Skipped();
            s.reason = reason;
            s.text = text;
            s.cls = cls;
            skippedRules.put(k, s);
        }
        s.rows += rows;
    }

    public void finish(Database.BatchableContext bc) {
        List<String> log = new List<String>{ ClassGuideMigration.csvLine(new List<Object>{
            'Outcome', 'Rule', 'Class', 'Old VIN Classes', 'Notes', 'Old rule text' }) };
        try {
            Class_Guide__c guide = guideRecord();
            guideId = guide.Id;

            List<RuleGroup> ordered = groups.values();
            ordered.sort();
            List<Class_Rule__c> rules = new List<Class_Rule__c>();
            List<RuleGroup> ruleGroups = new List<RuleGroup>();
            List<String> ruleNotes = new List<String>();
            List<Integer> ruleRows = new List<Integer>();
            String todayText = System.today().format();

            for (RuleGroup g : ordered) {
                Variant win = null;
                List<String> notes = new List<String>();
                for (Variant v : g.byClass.values()) {
                    if (v.cls == '') {
                        continue;
                    }
                    if (win == null || v.rows > win.rows || (v.rows == win.rows && v.lastApplied > win.lastApplied)) {
                        win = v;
                    }
                }
                for (Variant v : g.byClass.values()) {
                    if (v.cls != '' && v !== win) {
                        notes.add('also class ' + v.cls + ' on ' + v.rows + ' old rows');
                    }
                }
                Variant noClass = g.byClass.get('');
                if (noClass != null) {
                    if (win == null) {
                        win = new Variant();
                        win.cls = NO_CLASS_DEFAULT;
                        win.rows = noClass.rows;
                        win.lastApplied = noClass.lastApplied;
                        notes.add('the old rows had no class; migrated as class ' + NO_CLASS_DEFAULT);
                    } else {
                        notes.add(String.valueOf(noClass.rows) + ' old rows had no class');
                    }
                }
                if (win == null) {
                    continue;
                }
                List<String> makes = new List<String>{ null };
                if (g.allMakes) {
                    makes = ClassGuideMigration.makesFor(g.criteria.get('Ethnicity__c'));
                    if (makes.isEmpty()) {
                        skip('All Makes: no makes in Ethnicity Lookup for ' + g.criteria.get('Ethnicity__c'),
                            g.sampleText, win.cls, win.rows);
                        continue;
                    }
                    notes.add('All Makes: one rule per make (' + makes.size() + ')');
                }
                String note = String.join(notes, '; ');
                String source = 'Migrated ' + todayText + ' from old guide "' + guideName + '": ' + win.rows
                    + ' old VIN Classes had this rule with class ' + win.cls + (note == '' ? '' : ' (' + note + ')')
                    + '.\nOld rule text:\n' + g.sampleText;
                for (String mk : makes) {
                    Class_Rule__c r = new Class_Rule__c(
                        Class_Guide__c = guide.Id, Class__c = win.cls.left(5), Active__c = true,
                        Migration_Source__c = source.left(SOURCE_MAX));
                    for (String f : g.criteria.keySet()) {
                        r.put(f, g.criteria.get(f));
                    }
                    if (mk != null) {
                        r.Makes__c = mk;
                    }
                    rules.add(r);
                    ruleGroups.add(g);
                    ruleNotes.add(note);
                    ruleRows.add(win.rows);
                }
            }

            List<Database.SaveResult> results = Database.insert(rules, false);
            Set<Id> newIds = new Set<Id>();
            for (Database.SaveResult sr : results) {
                if (sr.isSuccess()) {
                    newIds.add(sr.getId());
                }
            }
            Map<Id, Class_Rule__c> names = new Map<Id, Class_Rule__c>([SELECT Id, Name FROM Class_Rule__c WHERE Id IN :newIds]);
            for (Integer i = 0; i < rules.size(); i++) {
                RuleGroup g = ruleGroups[i];
                Class_Rule__c r = rules[i];
                Integer winRows = ruleRows[i];
                if (results[i].isSuccess()) {
                    rulesCreated++;
                    log.add(ClassGuideMigration.csvLine(new List<Object>{
                        'Created', names.get(results[i].getId()).Name, r.Class__c, winRows,
                        ruleNotes[i] + (r.Makes__c != null && g.allMakes ? '; make ' + r.Makes__c : ''), g.sampleText }));
                } else {
                    log.add(ClassGuideMigration.csvLine(new List<Object>{
                        'Not migrated', '', r.Class__c, winRows,
                        'Save failed: ' + results[i].getErrors()[0].getMessage(), g.sampleText }));
                }
            }
            Integer skippedRows = 0;
            for (Skipped s : skippedRules.values()) {
                skippedRows += s.rows;
                log.add(ClassGuideMigration.csvLine(new List<Object>{
                    'Not migrated', '', s.cls, s.rows, s.reason, s.text }));
            }
            String summary = 'Migration of "' + guideName + '" on ' + ClassGuideMigration.stamp() + ': '
                + rowCount + ' old VIN Classes read, ' + groups.size() + ' distinct old rules, ' + rulesCreated
                + ' Class Rules created, ' + skippedRows + ' old rows not covered by a migrated rule. '
                + 'The guide is inactive; nothing changed on VIN Classes.';
            ClassGuideMigration.saveFile(guide.Id, 'Migration log - ' + guideName + ' - ' + ClassGuideMigration.stamp(), summary, String.join(log, ''));

            if (runDifferences && rulesCreated > 0) {
                Database.executeBatch(new ClassGuideDifferencesBatch(guide.Id), ClassGuideDifferencesBatch.SCOPE_SIZE);
            }
        } catch (Exception e) {
            QDX_Log.error('ClassGuideMigrationBatch "' + guideName + '" failed: ' + e.getMessage() + ' line ' + e.getLineNumber());
            QDX_Log.publish();
            if (guideId != null) {
                try {
                    ClassGuideMigration.saveFile(guideId, 'Migration log - ' + guideName + ' - FAILED',
                        'Migration failed: ' + e.getMessage(), String.join(log, ''));
                } catch (Exception ignored) {
                    System.debug(LoggingLevel.ERROR, ignored.getMessage());
                }
            }
        }
    }

    /** The inactive guide to migrate into: an existing one with no rules, or a new one. */
    Class_Guide__c guideRecord() {
        List<Class_Guide__c> existing = [
            SELECT Id, Active__c, (SELECT Id FROM Class_Rules__r LIMIT 1) FROM Class_Guide__c WHERE Name = :guideName LIMIT 1];
        if (!existing.isEmpty()) {
            if (!existing[0].Class_Rules__r.isEmpty()) {
                throw new ClassGuideMigration.MigrationException('Class Guide "' + guideName + '" already has rules.');
            }
            if (existing[0].Active__c == true) {
                throw new ClassGuideMigration.MigrationException('Class Guide "' + guideName + '" is active; deactivate it first.');
            }
            return existing[0];
        }
        String partner = null;
        Integer best = -1;
        for (String p : partners.keySet()) {
            if (partners.get(p) > best) {
                best = partners.get(p);
                partner = p;
            }
        }
        Class_Guide__c g = new Class_Guide__c(Name = guideName, Partner__c = partner, Active__c = false);
        insert g;
        return g;
    }
}