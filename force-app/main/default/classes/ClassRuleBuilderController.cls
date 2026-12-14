/**
 * @description MIB-150 Stage 2. Server side of the Rule Builder (LWC classRuleBuilder), used by the
 * "New Rule" action on Class Guide and the "Edit Rule" action on Class Rule.
 *  - Criteria come from the values found on VIN Details (with counts), scoped by the other criteria.
 *  - Preview counts matching VINs with COUNT() and shows a sample, so there is no 50,000 cap.
 *  - An active rule can't be saved while it overlaps another active rule of the same specificity
 *    in the guide (the engine would have to pick the oldest rule).
 * Criteria are passed as JSON: { "<Class_Rule__c field>": ["value", ...] }. "(blank)" means an
 * empty VIN Detail value, as in the engine.
 */
public with sharing class ClassRuleBuilderController {

    /** Class Rule criterion -> VIN Detail field, for the plain value criteria. */
    static final Map<String, String> VIN_FIELD = new Map<String, String>{
        'Ethnicity__c' => 'Ethnicity__c',
        'Makes__c' => 'MAK_NM__c',
        'Models__c' => 'MDL_DESC__c',
        'Body_Styles__c' => 'BODY_STYLE_DESC__c',
        'Trims__c' => 'TRIM_DESC__c',
        'Engines__c' => 'ENG_MDL_DESC__c',
        'Cylinders__c' => 'ENG_CLNDR_RTR_CNT__c',
        'Fuels__c' => 'ENG_FUEL_DESC__c',
        'Drives__c' => 'DRV_TYP_CD__c',
        'Tonnages__c' => 'TRK_TNG_RAT_CD__c'
    };
    static final String BLANK = '(blank)';
    static final Integer SAMPLE_SIZE = 10;
    static final Integer MAX_VALUES = 2000;
    @TestVisible static final Integer OVERLAP_CHECK_MAX = 40;

    // ------------------------------------------------------------------ results

    public class Context {
        @AuraEnabled public Id guideId;
        @AuraEnabled public String guideName;
        @AuraEnabled public Boolean guideActive;
        @AuraEnabled public Id ruleId;
        @AuraEnabled public String ruleName;
        @AuraEnabled public String cls;
        @AuraEnabled public Boolean active;
        @AuraEnabled public String applyStatus;
        @AuraEnabled public Map<String, List<String>> criteria;
        @AuraEnabled public List<String> ethnicities;
    }

    public class ValueCount {
        @AuraEnabled public String value;
        @AuraEnabled public Integer count;
        ValueCount(String value, Integer count) {
            this.value = value;
            this.count = count;
        }
    }

    public class Overlap {
        @AuraEnabled public Id ruleId;
        @AuraEnabled public String ruleName;
        @AuraEnabled public String cls;
        @AuraEnabled public Integer count;
        /** The overlapping rule's criteria in words, e.g. "American; FORD; models F150, F350; trims XLT". */
        @AuraEnabled public String summary;
    }

    public class Preview {
        @AuraEnabled public Integer matchCount;
        @AuraEnabled public Integer specificity;
        @AuraEnabled public List<VIN_Detail__c> sample;
        @AuraEnabled public List<Overlap> overlaps;
        @AuraEnabled public Boolean overlapCheckIncomplete = false;
    }

    public class ApplyStatus {
        @AuraEnabled public String status;
        @AuraEnabled public Decimal matchedCount;
        @AuraEnabled public Datetime lastApplied;
        @AuraEnabled public String error;
        @AuraEnabled public Boolean guideActive;
    }

    // ------------------------------------------------------------------ Aura methods

    @AuraEnabled
    public static Context getContext(Id recordId) {
        try {
            Context c = new Context();
            c.ethnicities = new List<String>();
            for (Schema.PicklistEntry e : VIN_Detail__c.Ethnicity__c.getDescribe().getPicklistValues()) {
                if (e.isActive()) {
                    c.ethnicities.add(e.getValue());
                }
            }
            c.criteria = new Map<String, List<String>>();
            c.active = true;
            Id guideId = recordId;
            if (recordId.getSObjectType() == Class_Rule__c.SObjectType) {
                Class_Rule__c r = [
                    SELECT Id, Name, Class_Guide__c, Class__c, Active__c, Apply_Status__c, Ethnicity__c, Makes__c,
                           Models__c, Body_Styles__c, Trims__c, Engines__c, Cylinders__c, Aspiration__c, Fuels__c,
                           Drives__c, Tonnages__c, VIN_Prefixes__c
                    FROM Class_Rule__c WHERE Id = :recordId];
                c.ruleId = r.Id;
                c.ruleName = r.Name;
                c.cls = r.Class__c;
                c.active = r.Active__c;
                c.applyStatus = r.Apply_Status__c;
                c.criteria = criteriaOf(r);
                guideId = r.Class_Guide__c;
            }
            Class_Guide__c g = [SELECT Id, Name, Active__c FROM Class_Guide__c WHERE Id = :guideId];
            c.guideId = g.Id;
            c.guideName = g.Name;
            c.guideActive = g.Active__c;
            return c;
        } catch (Exception e) {
            throw auraError(e);
        }
    }

    /** Makes for an ethnicity: the Ethnicity_Lookup list plus any make found on VIN Details, with VIN counts. */
    @AuraEnabled
    public static List<ValueCount> getMakes(String ethnicity) {
        try {
            Map<String, Integer> counts = new Map<String, Integer>();
            for (Ethnicity_Lookup__mdt m : [SELECT Label FROM Ethnicity_Lookup__mdt WHERE Ethnicity__c = :ethnicity]) {
                if (m.Label != 'All Makes') {
                    counts.put(m.Label.toUpperCase(), 0);
                }
            }
            for (AggregateResult ar : [
                    SELECT MAK_NM__c v, COUNT(Id) n FROM VIN_Detail__c
                    WHERE Ethnicity__c = :ethnicity GROUP BY MAK_NM__c LIMIT 2000]) {
                String v = (String) ar.get('v');
                if (v != null) {
                    counts.put(v.toUpperCase(), (Integer) ar.get('n'));
                }
            }
            List<String> names = new List<String>(counts.keySet());
            names.sort();
            List<ValueCount> out = new List<ValueCount>();
            for (String n : names) {
                out.add(new ValueCount(n, counts.get(n)));
            }
            return out;
        } catch (Exception e) {
            throw auraError(e);
        }
    }

    /**
     * Values found on VIN Details for one criterion, with counts, among the VINs that match all the
     * other criteria filled in. Needs Ethnicity and Makes.
     */
    @AuraEnabled
    public static List<ValueCount> getValues(String criteriaJson, String ruleField) {
        try {
            String vinField = VIN_FIELD.get(ruleField);
            if (vinField == null || ruleField == 'Ethnicity__c' || ruleField == 'Makes__c') {
                throw new BuilderException('Values can\'t be listed for ' + ruleField + '.');
            }
            Map<String, List<String>> criteria = parse(criteriaJson);
            criteria.remove(ruleField);
            if (!hasScope(criteria)) {
                return new List<ValueCount>();
            }
            Map<String, Object> binds = new Map<String, Object>();
            String whereClause = buildWhere(criteria, binds, 'c');
            String q = 'SELECT ' + vinField + ' v, COUNT(Id) n FROM VIN_Detail__c WHERE ' + whereClause
                + ' GROUP BY ' + vinField + ' ORDER BY ' + vinField + ' LIMIT ' + MAX_VALUES;
            List<ValueCount> out = new List<ValueCount>();
            for (AggregateResult ar : (List<AggregateResult>) Database.queryWithBinds(q, binds, AccessLevel.SYSTEM_MODE)) {
                String v = ar.get('v') == null ? BLANK : String.valueOf(ar.get('v'));
                out.add(new ValueCount(v, (Integer) ar.get('n')));
            }
            return out;
        } catch (Exception e) {
            throw auraError(e);
        }
    }

    /** Matching VIN count, a sample and overlapping rules for the criteria as they stand in the builder. */
    @AuraEnabled
    public static Preview preview(Id guideId, Id ruleId, String criteriaJson) {
        try {
            return buildPreview(guideId, ruleId, parse(criteriaJson), true);
        } catch (Exception e) {
            throw auraError(e);
        }
    }

    /** Creates or updates the rule. The Class Rule trigger queues the background apply. */
    @AuraEnabled
    public static Id saveRule(Id guideId, Id ruleId, String criteriaJson, String cls, Boolean active) {
        try {
            if (!Schema.sObjectType.Class_Rule__c.isUpdateable() || !Schema.sObjectType.Class_Rule__c.isCreateable()) {
                throw new BuilderException('You don\'t have access to change Class Rules.');
            }
            Map<String, List<String>> criteria = parse(criteriaJson);
            if (!hasScope(criteria)) {
                throw new BuilderException('Pick an ethnicity and at least one make.');
            }
            String classValue = cls == null ? '' : cls.trim();
            if (classValue.length() == 0 || classValue.length() > 5) {
                throw new BuilderException('Class must be 1 to 5 characters.');
            }
            if (active == true) {
                Preview p = buildPreview(guideId, ruleId, criteria, false);
                if (!p.overlaps.isEmpty()) {
                    List<String> names = new List<String>();
                    for (Overlap o : p.overlaps) {
                        names.add(o.ruleName + ' (class ' + o.cls + ': ' + o.summary + '; ' + o.count + ' VINs in common)');
                    }
                    throw new BuilderException('This rule overlaps ' + String.join(names, ' and ')
                        + ' at the same specificity. Narrow one of the rules, or add a criterion, before saving.');
                }
            }
            Class_Rule__c r = ruleId != null ? new Class_Rule__c(Id = ruleId) : new Class_Rule__c(Class_Guide__c = guideId);
            for (String f : ClassificationEngine.RULE_CRITERIA_FIELDS) {
                List<String> values = clean(criteria.get(f));
                r.put(f, values.isEmpty() ? null : String.join(values, '; '));
            }
            r.Class__c = classValue;
            r.Active__c = active == true;
            upsert r;
            return r.Id;
        } catch (DmlException e) {
            throw auraError(new BuilderException(e.getDmlMessage(0)));
        } catch (Exception e) {
            throw auraError(e);
        }
    }

    @AuraEnabled
    public static ApplyStatus getApplyStatus(Id ruleId) {
        try {
            Class_Rule__c r = [
                SELECT Apply_Status__c, Matched_VIN_Count__c, Last_Applied__c, Apply_Error__c, Class_Guide__r.Active__c
                FROM Class_Rule__c WHERE Id = :ruleId];
            ApplyStatus s = new ApplyStatus();
            s.status = r.Apply_Status__c;
            s.matchedCount = r.Matched_VIN_Count__c;
            s.lastApplied = r.Last_Applied__c;
            s.error = r.Apply_Error__c;
            s.guideActive = r.Class_Guide__r.Active__c;
            return s;
        } catch (Exception e) {
            throw auraError(e);
        }
    }

    // ------------------------------------------------------------------ preview and overlaps

    static Preview buildPreview(Id guideId, Id ruleId, Map<String, List<String>> criteria, Boolean withSample) {
        Preview p = new Preview();
        p.overlaps = new List<Overlap>();
        p.sample = new List<VIN_Detail__c>();
        p.specificity = specificity(criteria);
        if (!hasScope(criteria)) {
            return p;
        }
        Map<String, Object> binds = new Map<String, Object>();
        String mine = buildWhere(criteria, binds, 'a');
        p.matchCount = Database.countQueryWithBinds(
            'SELECT COUNT() FROM VIN_Detail__c WHERE ' + mine, binds, AccessLevel.SYSTEM_MODE);
        if (withSample && p.matchCount > 0) {
            p.sample = (List<VIN_Detail__c>) Database.queryWithBinds(
                'SELECT Id, Name, VIN_SIGNI_PATTRN_MASK__c, MAK_NM__c, MDL_DESC__c, MDL_YR__c, TRIM_DESC__c, '
                + 'ENG_MDL_DESC__c, BODY_STYLE_DESC__c FROM VIN_Detail__c WHERE ' + mine
                + ' ORDER BY MDL_YR__c DESC LIMIT ' + SAMPLE_SIZE, binds, AccessLevel.SYSTEM_MODE);
        }
        if (p.matchCount == 0) {
            return p;
        }

        // Other active rules of the guide with the same specificity that could share VINs.
        Set<String> myEth = ClassificationEngine.parseValues(String.join(criteria.get('Ethnicity__c'), ';'));
        Set<String> myMakes = ClassificationEngine.parseValues(String.join(criteria.get('Makes__c'), ';'));
        List<Class_Rule__c> candidates = new List<Class_Rule__c>();
        Decimal spec = p.specificity;
        for (Class_Rule__c o : [
                SELECT Id, Name, Class__c, Ethnicity__c, Makes__c, Models__c, Body_Styles__c, Trims__c, Engines__c,
                       Cylinders__c, Aspiration__c, Fuels__c, Drives__c, Tonnages__c, VIN_Prefixes__c
                FROM Class_Rule__c
                WHERE Class_Guide__c = :guideId AND Active__c = true AND Id != :ruleId
                  AND Specificity__c = :spec
                ORDER BY CreatedDate]) {
            if (intersects(myEth, ClassificationEngine.parseValues(o.Ethnicity__c))
                    && intersects(myMakes, ClassificationEngine.parseValues(o.Makes__c))) {
                candidates.add(o);
            }
        }
        Integer i = 0;
        for (Class_Rule__c o : candidates) {
            if (i >= OVERLAP_CHECK_MAX) {
                p.overlapCheckIncomplete = true;
                break;
            }
            Map<String, Object> both = new Map<String, Object>(binds);
            String theirs = buildWhere(criteriaOf(o), both, 'o' + i);
            Integer n = Database.countQueryWithBinds(
                'SELECT COUNT() FROM VIN_Detail__c WHERE (' + mine + ') AND (' + theirs + ')', both, AccessLevel.SYSTEM_MODE);
            if (n > 0) {
                Overlap ov = new Overlap();
                ov.ruleId = o.Id;
                ov.ruleName = o.Name;
                ov.cls = o.Class__c;
                ov.count = n;
                ov.summary = describe(criteriaOf(o));
                p.overlaps.add(ov);
            }
            i++;
        }
        return p;
    }

    static final List<String> DESCRIBE_ORDER = new List<String>{
        'Ethnicity__c', 'Makes__c', 'Models__c', 'Body_Styles__c', 'Trims__c', 'Engines__c', 'Cylinders__c',
        'Aspiration__c', 'Fuels__c', 'Drives__c', 'Tonnages__c', 'VIN_Prefixes__c'
    };
    static final Map<String, String> DESCRIBE_LABEL = new Map<String, String>{
        'Models__c' => 'models', 'Body_Styles__c' => 'body styles', 'Trims__c' => 'trims', 'Engines__c' => 'engines',
        'Cylinders__c' => 'cylinders', 'Aspiration__c' => 'aspiration', 'Fuels__c' => 'fuels', 'Drives__c' => 'drives',
        'Tonnages__c' => 'tonnages', 'VIN_Prefixes__c' => 'VIN prefixes'
    };
    static final Integer DESCRIBE_MAX_VALUES = 8;

    /** A rule's criteria in words, for overlap messages. Long lists are cut after 8 values. */
    @TestVisible
    static String describe(Map<String, List<String>> criteria) {
        List<String> parts = new List<String>();
        for (String f : DESCRIBE_ORDER) {
            List<String> values = clean(criteria.get(f));
            if (values.isEmpty()) {
                if (f == 'Models__c') {
                    parts.add('all models');
                }
                continue;
            }
            List<String> shown = new List<String>();
            for (Integer i = 0; i < values.size() && i < DESCRIBE_MAX_VALUES; i++) {
                shown.add(values[i]);
            }
            String text = String.join(shown, ', ');
            if (values.size() > DESCRIBE_MAX_VALUES) {
                text += ' and ' + (values.size() - DESCRIBE_MAX_VALUES) + ' more';
            }
            parts.add(DESCRIBE_LABEL.containsKey(f) ? DESCRIBE_LABEL.get(f) + ' ' + text : text);
        }
        return String.join(parts, '; ');
    }

    static Boolean intersects(Set<String> a, Set<String> b) {
        if (a.isEmpty() || b.isEmpty()) {
            return true;
        }
        for (String v : a) {
            if (b.contains(v)) {
                return true;
            }
        }
        return false;
    }

    // ------------------------------------------------------------------ WHERE clause

    /**
     * SOQL condition matching the same VIN Details as the engine would for these criteria.
     * Bind variables are added to binds with the given prefix, so several rules can share one query.
     */
    @TestVisible
    static String buildWhere(Map<String, List<String>> criteria, Map<String, Object> binds, String prefix) {
        List<String> parts = new List<String>();
        for (String ruleField : VIN_FIELD.keySet()) {
            List<String> values = clean(criteria.get(ruleField));
            if (values.isEmpty()) {
                continue;
            }
            String vinField = VIN_FIELD.get(ruleField);
            Boolean withBlank = false;
            List<String> plain = new List<String>();
            for (String v : values) {
                if (v.equalsIgnoreCase(BLANK)) {
                    withBlank = true;
                } else {
                    plain.add(v);
                }
            }
            String bind = prefix + '_' + ruleField.removeEnd('__c');
            List<String> alternatives = new List<String>();
            if (!plain.isEmpty()) {
                binds.put(bind, plain);
                alternatives.add(vinField + ' IN :' + bind);
            }
            if (withBlank) {
                alternatives.add(vinField + ' = null');
            }
            parts.add('(' + String.join(alternatives, ' OR ') + ')');
        }

        Set<String> asp = ClassificationEngine.parseAspiration(String.join(clean(criteria.get('Aspiration__c')), ';'));
        if (!asp.isEmpty()) {
            List<String> alternatives = new List<String>();
            if (asp.contains(ClassificationEngine.ASP_NORMAL)) {
                alternatives.add('(ENG_ASP_SUP_CHGR_CD__c = false AND ENG_ASP_TRBL_CHGR_CD__c = false)');
            }
            if (asp.contains(ClassificationEngine.ASP_SUPER)) {
                alternatives.add('ENG_ASP_SUP_CHGR_CD__c = true');
            }
            if (asp.contains(ClassificationEngine.ASP_TURBO)) {
                alternatives.add('ENG_ASP_TRBL_CHGR_CD__c = true');
            }
            parts.add(alternatives.isEmpty() ? 'Id = null' : '(' + String.join(alternatives, ' OR ') + ')');
        }

        List<String> prefixes = clean(criteria.get('VIN_Prefixes__c'));
        if (!prefixes.isEmpty()) {
            List<String> alternatives = new List<String>();
            Integer i = 0;
            for (String px : prefixes) {
                String bind = prefix + '_px' + i++;
                binds.put(bind, escapeLike(px.toUpperCase()) + '%');
                alternatives.add('VIN_SIGNI_PATTRN_MASK__c LIKE :' + bind);
            }
            parts.add('(' + String.join(alternatives, ' OR ') + ')');
        }
        return parts.isEmpty() ? 'Id != null' : String.join(parts, ' AND ');
    }

    @TestVisible
    static String escapeLike(String s) {
        return s.replace('\\', '\\\\').replace('%', '\\%').replace('_', '\\_');
    }

    // ------------------------------------------------------------------ helpers

    static Map<String, List<String>> parse(String criteriaJson) {
        Map<String, List<String>> out = new Map<String, List<String>>();
        if (String.isBlank(criteriaJson)) {
            return out;
        }
        Map<String, Object> raw = (Map<String, Object>) JSON.deserializeUntyped(criteriaJson);
        Set<String> allowed = new Set<String>(ClassificationEngine.RULE_CRITERIA_FIELDS);
        for (String k : raw.keySet()) {
            if (!allowed.contains(k) || raw.get(k) == null) {
                continue;
            }
            List<String> values = new List<String>();
            Object v = raw.get(k);
            if (v instanceof List<Object>) {
                for (Object o : (List<Object>) v) {
                    if (o != null) {
                        values.add(String.valueOf(o));
                    }
                }
            } else {
                values.addAll(String.valueOf(v).split(';'));
            }
            out.put(k, clean(values));
        }
        return out;
    }

    static Map<String, List<String>> criteriaOf(Class_Rule__c r) {
        Map<String, List<String>> out = new Map<String, List<String>>();
        for (String f : ClassificationEngine.RULE_CRITERIA_FIELDS) {
            String raw = (String) r.get(f);
            out.put(f, raw == null ? new List<String>() : clean(raw.split('[;\\n]')));
        }
        return out;
    }

    /** Trims values, drops empty and repeated ones (case ignored), keeps the first spelling. */
    static List<String> clean(List<String> values) {
        List<String> out = new List<String>();
        if (values == null) {
            return out;
        }
        Set<String> seen = new Set<String>();
        for (String v : values) {
            String t = v == null ? '' : v.trim();
            if (t.length() > 0 && !seen.contains(t.toUpperCase())) {
                seen.add(t.toUpperCase());
                out.add(t);
            }
        }
        return out;
    }

    static Boolean hasScope(Map<String, List<String>> criteria) {
        return !clean(criteria.get('Ethnicity__c')).isEmpty() && !clean(criteria.get('Makes__c')).isEmpty();
    }

    static Integer specificity(Map<String, List<String>> criteria) {
        Integer n = 0;
        for (String f : ClassificationEngine.RULE_CRITERIA_FIELDS) {
            if (!clean(criteria.get(f)).isEmpty()) {
                n++;
            }
        }
        return n;
    }

    static AuraHandledException auraError(Exception e) {
        String msg = e instanceof BuilderException ? e.getMessage() : 'Something went wrong: ' + e.getMessage();
        AuraHandledException a = new AuraHandledException(msg);
        a.setMessage(msg);
        return a;
    }

    public class BuilderException extends Exception {}
}