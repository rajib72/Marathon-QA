/**
 * @description MIB-150. Rule-driven vehicle classification.
 * For a set of VIN Details and a set of active Class Guides, finds the most specific matching
 * active Class Rule per guide and keeps VIN Class in step: at most one VIN Class per VIN per guide
 * (Guide_VIN_Key__c = guide Id + VIN Detail Id). Rating keeps reading VIN_Class__c.Class__c by
 * Class_Guide_Name__c, so the engine always writes the guide's name there.
 *
 * Rules:
 *  - A rule matches when every criterion it fills in matches (values separated by semicolons,
 *    case ignored, "(blank)" matches an empty VIN Detail value, VIN Prefixes are prefix matches
 *    on the Squish VIN).
 *  - Most specific rule wins (Specificity = criteria filled in). Ties: oldest rule, then lowest Id.
 *  - No match: the guide's VIN Class is deleted and the VIN is listed as unclassified for the guide.
 *  - Old VIN Classes (no Class Guide lookup) are left alone unless the guide has
 *    Take_Over_Existing_Classes__c ticked (switch-over after the migration review).
 */
public without sharing class ClassificationEngine {

    /** True while the engine writes VIN Details, so the VIN Detail trigger ignores those saves. */
    public static Boolean isRunning = false;
    @TestVisible static Class_Guide_Setting__mdt settingOverride;

    public static final String BLANK_TOKEN = '(BLANK)';
    public static final String ASP_NORMAL = 'NORMALLY ASPIRATED';
    public static final String ASP_SUPER = 'SUPERCHARGED';
    public static final String ASP_TURBO = 'TURBOCHARGED';
    static final Integer UNCLASSIFIED_MAX = 255;

    /** VIN Detail fields that decide a classification. */
    public static final List<String> VIN_CRITERIA_FIELDS = new List<String>{
        'Ethnicity__c', 'MAK_NM__c', 'MDL_DESC__c', 'BODY_STYLE_DESC__c', 'TRIM_DESC__c',
        'ENG_MDL_DESC__c', 'ENG_CLNDR_RTR_CNT__c', 'ENG_ASP_SUP_CHGR_CD__c', 'ENG_ASP_TRBL_CHGR_CD__c',
        'ENG_FUEL_DESC__c', 'DRV_TYP_CD__c', 'TRK_TNG_RAT_CD__c', 'VIN_SIGNI_PATTRN_MASK__c'
    };

    /** Class Rule criteria fields (each filled-in field adds 1 to Specificity). */
    public static final List<String> RULE_CRITERIA_FIELDS = new List<String>{
        'Ethnicity__c', 'Makes__c', 'Models__c', 'Body_Styles__c', 'Trims__c', 'Engines__c',
        'Cylinders__c', 'Aspiration__c', 'Fuels__c', 'Drives__c', 'Tonnages__c', 'VIN_Prefixes__c'
    };

    // ------------------------------------------------------------------ settings and queries

    public static Class_Guide_Setting__mdt getSetting() {
        if (settingOverride != null) {
            return settingOverride;
        }
        Class_Guide_Setting__mdt s = Class_Guide_Setting__mdt.getInstance('Default');
        return s != null ? s : new Class_Guide_Setting__mdt(Rule_Engine_Ingestion__c = false, Inline_Limit__c = 200);
    }

    public static Boolean ingestionEnabled() {
        return getSetting().Rule_Engine_Ingestion__c == true;
    }

    public static Integer inlineLimit() {
        Decimal l = getSetting().Inline_Limit__c;
        return l == null ? 200 : l.intValue();
    }

    /** SELECT list for VIN Details passed to classify(). */
    public static String vinSelectList() {
        List<String> f = new List<String>{ 'Id', 'Unclassified_Guides__c', 'Classification_Pending__c' };
        f.addAll(VIN_CRITERIA_FIELDS);
        return String.join(f, ', ');
    }

    /** Active guides; all of them when guideIds is null. */
    public static List<Class_Guide__c> activeGuides(Set<Id> guideIds) {
        if (guideIds == null) {
            return [SELECT Id, Name, Partner__c, Purchase_Type__c, Take_Over_Existing_Classes__c
                    FROM Class_Guide__c WHERE Active__c = true ORDER BY Name];
        }
        return [SELECT Id, Name, Partner__c, Purchase_Type__c, Take_Over_Existing_Classes__c
                FROM Class_Guide__c WHERE Active__c = true AND Id IN :guideIds ORDER BY Name];
    }

    static Map<Id, List<Rule>> loadRules(Set<Id> guideIds) {
        Map<Id, List<Rule>> out = new Map<Id, List<Rule>>();
        for (Class_Rule__c r : [
                SELECT Id, Class_Guide__c, Class__c, Specificity__c, CreatedDate, Ethnicity__c, Makes__c,
                       Models__c, Body_Styles__c, Trims__c, Engines__c, Cylinders__c, Aspiration__c, Fuels__c,
                       Drives__c, Tonnages__c, VIN_Prefixes__c
                FROM Class_Rule__c
                WHERE Class_Guide__c IN :guideIds AND Active__c = true
                ORDER BY CreatedDate, Id]) {
            if (!out.containsKey(r.Class_Guide__c)) {
                out.put(r.Class_Guide__c, new List<Rule>());
            }
            out.get(r.Class_Guide__c).add(new Rule(r));
        }
        return out;
    }

    // ------------------------------------------------------------------ value helpers

    /** Splits a criterion into upper-case values. "(blank)" becomes ''. */
    public static Set<String> parseValues(String raw) {
        Set<String> out = new Set<String>();
        if (String.isBlank(raw)) {
            return out;
        }
        for (String part : raw.split('[;\\n]')) {
            String v = part.trim().toUpperCase();
            if (v.length() > 0) {
                out.add(v == BLANK_TOKEN ? '' : v);
            }
        }
        return out;
    }

    /** Aspiration values with the old builder's labels accepted too. */
    public static Set<String> parseAspiration(String raw) {
        Set<String> out = new Set<String>();
        for (String v : parseValues(raw)) {
            // The old builder saved "Is Supercharged", "Is Turbocharged", "Normally Aspirated".
            String c = v.replace('_', ' ').removeStart('IS ').trim();
            if (c.startsWith('SUPERCHARGED')) {
                out.add(ASP_SUPER);
            } else if (c.startsWith('TURBOCHARGED')) {
                out.add(ASP_TURBO);
            } else if (c.startsWith('NORMALLY ASPIRATED')) {
                out.add(ASP_NORMAL);
            } else {
                out.add(c);
            }
        }
        return out;
    }

    public static String norm(Object v) {
        return v == null ? '' : String.valueOf(v).trim().toUpperCase();
    }

    /** Case-sensitive "has it changed" check (Apex == on Strings ignores case). */
    public static Boolean differs(Object a, Object b) {
        if (a == null || b == null) {
            return a != b;
        }
        return !String.valueOf(a).equals(String.valueOf(b));
    }

    public static Integer specificity(Class_Rule__c r) {
        Integer n = 0;
        for (String f : RULE_CRITERIA_FIELDS) {
            if (String.isNotBlank((String) r.get(f))) {
                n++;
            }
        }
        return n;
    }

    public static String key(Id guideId, Id vinId) {
        return String.valueOf(guideId) + String.valueOf(vinId);
    }

    // ------------------------------------------------------------------ rule

    public class Rule {
        public Id id;
        public Id guideId;
        public String cls;
        public Integer specificity;
        public Datetime created;
        Set<String> eth, makes, models, bodies, trims, engines, cylinders, aspiration, fuels, drives, tonnages;
        List<String> prefixes;

        public Rule(Class_Rule__c r) {
            id = r.Id;
            guideId = r.Class_Guide__c;
            cls = r.Class__c;
            specificity = r.Specificity__c != null ? r.Specificity__c.intValue() : ClassificationEngine.specificity(r);
            created = r.CreatedDate;
            eth = parseValues(r.Ethnicity__c);
            makes = parseValues(r.Makes__c);
            models = parseValues(r.Models__c);
            bodies = parseValues(r.Body_Styles__c);
            trims = parseValues(r.Trims__c);
            engines = parseValues(r.Engines__c);
            cylinders = parseValues(r.Cylinders__c);
            aspiration = parseAspiration(r.Aspiration__c);
            fuels = parseValues(r.Fuels__c);
            drives = parseValues(r.Drives__c);
            tonnages = parseValues(r.Tonnages__c);
            prefixes = new List<String>(parseValues(r.VIN_Prefixes__c));
        }

        public Boolean matches(VIN_Detail__c v) {
            return has(eth, v.Ethnicity__c) && has(makes, v.MAK_NM__c) && has(models, v.MDL_DESC__c)
                && has(bodies, v.BODY_STYLE_DESC__c) && has(trims, v.TRIM_DESC__c)
                && has(engines, v.ENG_MDL_DESC__c) && has(cylinders, v.ENG_CLNDR_RTR_CNT__c)
                && has(fuels, v.ENG_FUEL_DESC__c) && has(drives, v.DRV_TYP_CD__c)
                && has(tonnages, v.TRK_TNG_RAT_CD__c) && aspirationMatches(v) && prefixMatches(v);
        }

        Boolean has(Set<String> values, Object vinValue) {
            return values.isEmpty() || values.contains(norm(vinValue));
        }

        Boolean aspirationMatches(VIN_Detail__c v) {
            if (aspiration.isEmpty()) {
                return true;
            }
            Boolean sup = v.ENG_ASP_SUP_CHGR_CD__c == true;
            Boolean turbo = v.ENG_ASP_TRBL_CHGR_CD__c == true;
            if (!sup && !turbo) {
                return aspiration.contains(ASP_NORMAL);
            }
            return (sup && aspiration.contains(ASP_SUPER)) || (turbo && aspiration.contains(ASP_TURBO));
        }

        Boolean prefixMatches(VIN_Detail__c v) {
            if (prefixes.isEmpty()) {
                return true;
            }
            String squish = norm(v.VIN_SIGNI_PATTRN_MASK__c);
            for (String p : prefixes) {
                if (p.length() > 0 && squish.startsWith(p)) {
                    return true;
                }
            }
            return false;
        }

        /** True when this rule should win over the other one. */
        public Boolean beats(Rule other) {
            if (other == null) {
                return true;
            }
            if (specificity != other.specificity) {
                return specificity > other.specificity;
            }
            if (created != other.created && created != null && other.created != null) {
                return created < other.created;
            }
            return String.valueOf(id) < String.valueOf(other.id);
        }
    }

    // ------------------------------------------------------------------ results

    public class Change {
        public Id vinId;
        public Id guideId;
        public String oldClass;
        public String newClass;
        public Id ruleId;
        /** Insert, Update (class changes), Link (same class, row taken over), Delete, Unclassified, SkippedOld */
        public String action;
        Change(Id vinId, Id guideId, String oldClass, String newClass, Id ruleId, String action) {
            this.vinId = vinId;
            this.guideId = guideId;
            this.oldClass = oldClass;
            this.newClass = newClass;
            this.ruleId = ruleId;
            this.action = action;
        }
    }

    public class Result {
        /** Change in the guide's unclassified count (partial applies). */
        public Map<Id, Integer> unclassifiedDelta = new Map<Id, Integer>();
        /** VINs in this run with no match, per guide (exact count after a full apply). */
        public Map<Id, Integer> unclassifiedTotal = new Map<Id, Integer>();
        /** Change in each rule's matched VIN count (partial applies). */
        public Map<Id, Integer> ruleDelta = new Map<Id, Integer>();
        /** VINs in this run won by each rule (exact count after a full apply). */
        public Map<Id, Integer> ruleTotal = new Map<Id, Integer>();
        public Integer vinCount = 0;
        public Integer inserted = 0;
        public Integer updated = 0;
        public Integer deleted = 0;
        public Integer skippedOld = 0;
        public Integer ties = 0;
        public Integer errors = 0;
        public String firstError;
        /** Filled only on a dry run. */
        public List<Change> changes = new List<Change>();

        public void add(Result o) {
            addAll(unclassifiedDelta, o.unclassifiedDelta);
            addAll(unclassifiedTotal, o.unclassifiedTotal);
            addAll(ruleDelta, o.ruleDelta);
            addAll(ruleTotal, o.ruleTotal);
            vinCount += o.vinCount;
            inserted += o.inserted;
            updated += o.updated;
            deleted += o.deleted;
            skippedOld += o.skippedOld;
            ties += o.ties;
            errors += o.errors;
            if (firstError == null) {
                firstError = o.firstError;
            }
        }

        public String summary() {
            return 'VINs ' + vinCount + ', inserted ' + inserted + ', updated ' + updated + ', deleted ' + deleted
                + ', old rows left alone ' + skippedOld + ', ties ' + ties + ', errors ' + errors
                + (firstError != null ? ' (first: ' + firstError + ')' : '');
        }
    }

    static void tally(Map<Id, Integer> m, Id k, Integer n) {
        if (k == null) {
            return;
        }
        m.put(k, (m.containsKey(k) ? m.get(k) : 0) + n);
    }

    static void addAll(Map<Id, Integer> target, Map<Id, Integer> source) {
        for (Id k : source.keySet()) {
            tally(target, k, source.get(k));
        }
    }

    // ------------------------------------------------------------------ classify

    /**
     * Classifies the VIN Details against the guides and saves the result (unless dryRun).
     * The VIN Details must carry the fields in vinSelectList().
     */
    public static Result classify(List<VIN_Detail__c> vins, List<Class_Guide__c> guides, Boolean dryRun) {
        Result res = new Result();
        if (vins == null || vins.isEmpty() || guides == null || guides.isEmpty()) {
            return res;
        }
        res.vinCount = vins.size();

        Map<Id, Class_Guide__c> guideById = new Map<Id, Class_Guide__c>(guides);
        Map<String, Class_Guide__c> guideByName = new Map<String, Class_Guide__c>();
        for (Class_Guide__c g : guides) {
            guideByName.put(g.Name.toUpperCase(), g);
        }
        Map<Id, List<Rule>> rulesByGuide = loadRules(guideById.keySet());
        Set<Id> vinIds = new Map<Id, VIN_Detail__c>(vins).keySet();
        Set<String> guideNames = guideByName.keySet();

        // Existing VIN Classes for these VINs and guide names (ours and old ones).
        Map<String, VIN_Class__c> existing = new Map<String, VIN_Class__c>();
        List<VIN_Class__c> toDelete = new List<VIN_Class__c>();
        for (VIN_Class__c vc : [
                SELECT Id, Squish_VIN__c, Class_Guide_Name__c, Class_Guide__c, Class_Rule__c, Class__c,
                       Guide_VIN_Key__c, Partner__c, Purchase_Type__c
                FROM VIN_Class__c
                WHERE Squish_VIN__c IN :vinIds AND Class_Guide_Name__c IN :guideNames
                ORDER BY CreatedDate, Id]) {
            Class_Guide__c g = guideByName.get(vc.Class_Guide_Name__c.toUpperCase());
            if (g == null) {
                continue;
            }
            String k = key(g.Id, vc.Squish_VIN__c);
            VIN_Class__c kept = existing.get(k);
            if (kept == null) {
                existing.put(k, vc);
                continue;
            }
            // More than one row for the same VIN and guide (from the old look-alike copy).
            Boolean takeOver = g.Take_Over_Existing_Classes__c == true;
            Boolean vcIsOurs = vc.Class_Guide__c != null;
            Boolean keptIsOurs = kept.Class_Guide__c != null;
            if (vcIsOurs && !keptIsOurs) {
                existing.put(k, vc);
                if (takeOver) {
                    toDelete.add(kept);
                }
            } else if (takeOver || vcIsOurs) {
                toDelete.add(vc);
            }
        }

        List<VIN_Class__c> toInsert = new List<VIN_Class__c>();
        List<VIN_Class__c> toUpdate = new List<VIN_Class__c>();
        List<VIN_Detail__c> vinUpdates = new List<VIN_Detail__c>();

        for (VIN_Detail__c v : vins) {
            List<String> tokens = splitGuideNames(v.Unclassified_Guides__c);
            Set<String> tokenUpper = upperSet(tokens);

            for (Class_Guide__c g : guides) {
                Rule win = null;
                Integer best = -1;
                Integer atBest = 0;
                List<Rule> rules = rulesByGuide.get(g.Id);
                if (rules != null) {
                    for (Rule r : rules) {
                        if (!r.matches(v)) {
                            continue;
                        }
                        if (r.specificity > best) {
                            best = r.specificity;
                            atBest = 1;
                        } else if (r.specificity == best) {
                            atBest++;
                        }
                        if (r.beats(win)) {
                            win = r;
                        }
                    }
                }
                if (atBest > 1) {
                    res.ties++;
                }

                String k = key(g.Id, v.Id);
                VIN_Class__c ex = existing.get(k);
                Boolean exIsOld = ex != null && ex.Class_Guide__c == null;
                Boolean mayTouch = ex == null || !exIsOld || g.Take_Over_Existing_Classes__c == true;
                String guideUpper = g.Name.toUpperCase();
                Boolean wasUnclassified = tokenUpper.contains(guideUpper);

                if (win != null) {
                    tally(res.ruleTotal, win.id, 1);
                    if (wasUnclassified) {
                        removeToken(tokens, guideUpper);
                        tokenUpper.remove(guideUpper);
                        tally(res.unclassifiedDelta, g.Id, -1);
                    }
                    if (!mayTouch) {
                        res.skippedOld++;
                        if (dryRun) {
                            res.changes.add(new Change(v.Id, g.Id, ex.Class__c, win.cls, win.id,
                                differs(ex.Class__c, win.cls) ? 'SkippedOld' : 'Link'));
                        }
                        continue;
                    }
                    if (ex == null) {
                        toInsert.add(new VIN_Class__c(
                            Squish_VIN__c = v.Id, Class_Guide_Name__c = g.Name, Class_Guide__c = g.Id,
                            Class_Rule__c = win.id, Class__c = win.cls, Partner__c = g.Partner__c,
                            Purchase_Type__c = g.Purchase_Type__c, Guide_VIN_Key__c = k));
                        tally(res.ruleDelta, win.id, 1);
                        if (dryRun) {
                            res.changes.add(new Change(v.Id, g.Id, null, win.cls, win.id, 'Insert'));
                        }
                    } else if (differs(ex.Class__c, win.cls) || ex.Class_Rule__c != win.id || ex.Class_Guide__c != g.Id
                            || differs(ex.Guide_VIN_Key__c, k) || differs(ex.Class_Guide_Name__c, g.Name)
                            || differs(ex.Partner__c, g.Partner__c) || differs(ex.Purchase_Type__c, g.Purchase_Type__c)) {
                        if (ex.Class_Rule__c != win.id) {
                            tally(res.ruleDelta, ex.Class_Rule__c, -1);
                            tally(res.ruleDelta, win.id, 1);
                        }
                        toUpdate.add(new VIN_Class__c(
                            Id = ex.Id, Class_Guide_Name__c = g.Name, Class_Guide__c = g.Id, Class_Rule__c = win.id,
                            Class__c = win.cls, Partner__c = g.Partner__c, Purchase_Type__c = g.Purchase_Type__c,
                            Guide_VIN_Key__c = k));
                        if (dryRun) {
                            res.changes.add(new Change(v.Id, g.Id, ex.Class__c, win.cls, win.id,
                                differs(ex.Class__c, win.cls) ? 'Update' : 'Link'));
                        }
                    }
                } else {
                    tally(res.unclassifiedTotal, g.Id, 1);
                    if (!wasUnclassified) {
                        tokens.add(g.Name);
                        tokenUpper.add(guideUpper);
                        tally(res.unclassifiedDelta, g.Id, 1);
                    }
                    if (ex != null && mayTouch) {
                        toDelete.add(ex);
                        tally(res.ruleDelta, ex.Class_Rule__c, -1);
                        if (dryRun) {
                            res.changes.add(new Change(v.Id, g.Id, ex.Class__c, null, null, 'Delete'));
                        }
                    } else if (ex != null) {
                        res.skippedOld++;
                        if (dryRun) {
                            res.changes.add(new Change(v.Id, g.Id, ex.Class__c, null, null, 'SkippedOld'));
                        }
                    } else if (dryRun) {
                        res.changes.add(new Change(v.Id, g.Id, null, null, null, 'Unclassified'));
                    }
                }
            }

            String newTokens = joinGuideNames(tokens, v.Id);
            if (differs(newTokens, v.Unclassified_Guides__c) || v.Classification_Pending__c == true) {
                vinUpdates.add(new VIN_Detail__c(Id = v.Id, Unclassified_Guides__c = newTokens,
                    Classification_Pending__c = false));
            }
        }

        if (dryRun) {
            res.inserted = toInsert.size();
            res.updated = toUpdate.size();
            res.deleted = toDelete.size();
            return res;
        }

        Boolean wasRunning = isRunning;
        isRunning = true;
        try {
            // Deletes first, so a duplicate row's key can't block the update of the row we keep.
            if (!toDelete.isEmpty()) {
                for (Database.DeleteResult dr : Database.delete(toDelete, false)) {
                    if (dr.isSuccess()) { res.deleted++; } else { noteError(res, dr.getErrors()); }
                }
            }
            if (!toUpdate.isEmpty()) {
                for (Database.SaveResult sr : Database.update(toUpdate, false)) {
                    if (sr.isSuccess()) { res.updated++; } else { noteError(res, sr.getErrors()); }
                }
            }
            if (!toInsert.isEmpty()) {
                for (Database.SaveResult sr : Database.insert(toInsert, false)) {
                    if (sr.isSuccess()) { res.inserted++; } else { noteError(res, sr.getErrors()); }
                }
            }
            if (!vinUpdates.isEmpty()) {
                for (Database.SaveResult sr : Database.update(vinUpdates, false)) {
                    if (!sr.isSuccess()) { noteError(res, sr.getErrors()); }
                }
            }
        } finally {
            isRunning = wasRunning;
        }
        if (res.errors > 0) {
            QDX_Log.error('ClassificationEngine: ' + res.summary());
            QDX_Log.publish();
        }
        return res;
    }

    static void noteError(Result res, List<Database.Error> errs) {
        res.errors++;
        if (res.firstError == null && errs != null && !errs.isEmpty()) {
            res.firstError = errs[0].getMessage().left(200);
        }
    }

    // ------------------------------------------------------------------ Unclassified_Guides__c

    static List<String> splitGuideNames(String raw) {
        List<String> out = new List<String>();
        if (String.isBlank(raw)) {
            return out;
        }
        for (String p : raw.split(';')) {
            if (String.isNotBlank(p)) {
                out.add(p.trim());
            }
        }
        return out;
    }

    static Set<String> upperSet(List<String> values) {
        Set<String> out = new Set<String>();
        for (String v : values) {
            out.add(v.toUpperCase());
        }
        return out;
    }

    static void removeToken(List<String> tokens, String upper) {
        for (Integer i = tokens.size() - 1; i >= 0; i--) {
            if (tokens[i].toUpperCase() == upper) {
                tokens.remove(i);
            }
        }
    }

    static String joinGuideNames(List<String> tokens, Id vinId) {
        if (tokens.isEmpty()) {
            return null;
        }
        String out = '';
        for (String t : tokens) {
            String next = out == '' ? t : out + '; ' + t;
            if (next.length() > UNCLASSIFIED_MAX) {
                QDX_Log.error('ClassificationEngine: Unclassified_Guides__c is full for VIN Detail ' + vinId
                    + '; left out ' + t);
                continue;
            }
            out = next;
        }
        return out;
    }
}