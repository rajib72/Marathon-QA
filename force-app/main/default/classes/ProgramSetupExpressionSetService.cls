/**
 * MIB-100 Program Setup wizard: expression sets (Rate_Sets, Options_Sets, Surcharge_Sets,
 * State_Insurance_Guide).
 *
 * Each program and coverage level is routed by a condition step (set name = X and coverage level = Y,
 * with a Boolean result variable condition_output__N) whose child step looks up one decision matrix.
 * An active expression set version can't be changed (MAC QA spike, 2026-12-08), so a new program is
 * added as a NEW version: a copy of the current version plus copies of the source program's
 * condition and matrix steps, with the new names. The new version is saved Active (number = highest + 1,
 * same start date as the version it replaces); switching the old version off is a separate record
 * update (switchOff), done after the test quotes pass.
 */
public with sharing class ProgramSetupExpressionSetService {
    public class ExpressionSetException extends Exception {}

    /** Copy the routing of (sourceSetValue, sourceCoverage) to (newSetValue, newCoverage) -> newMatrix. */
    public class StepCopy {
        public String sourceSetValue;
        public String sourceCoverage;
        public String newSetValue;
        public String newCoverage;
        public String newMatrix;

        public StepCopy(String sourceSetValue, String sourceCoverage, String newSetValue, String newCoverage, String newMatrix) {
            this.sourceSetValue = sourceSetValue;
            this.sourceCoverage = sourceCoverage;
            this.newSetValue = newSetValue;
            this.newCoverage = newCoverage;
            this.newMatrix = newMatrix;
        }
    }

    public class Result {
        public String setName;
        public String oldVersion;
        public String newVersion;
        public Integer added = 0;
        public List<String> skipped = new List<String>();
    }

    /** An expression set version (ExpressionSetVersion record). */
    public class SetVersion {
        public Id id;
        public String apiName;
        public Integer versionNumber;
        public Boolean active;
        public Datetime startAt;
        public Datetime endAt;

        public SetVersion(Id id, String apiName, Integer versionNumber, Boolean active, Datetime startAt, Datetime endAt) {
            this.id = id;
            this.apiName = apiName;
            this.versionNumber = versionNumber;
            this.active = active == true;
            this.startAt = startAt;
            this.endAt = endAt;
        }
    }

    @TestVisible private static List<SetVersion> testVersions;
    @TestVisible private static List<ExpressionSetVersion> testUpdates;
    /** Test hook: set name => routing key (set value + '|' + coverage) => matrix. */
    @TestVisible private static Map<String, Map<String, String>> testRouting;
    private static Map<String, Map<String, String>> routeCache = new Map<String, Map<String, String>>();

    // ------------------------------------------------------------------ add a program (callouts)

    /**
     * Saves a new active version of setName with the copies added. Copies whose new matrix step already
     * exists are skipped (so a re-run doesn't add them twice). Returns null when nothing was added.
     */
    public static Result addProgram(String setName, List<StepCopy> copies, String tag) {
        String def = ProgramSetupApi.readMetadata('ExpressionSetDefinition', setName);
        if (def == null) {
            throw new ExpressionSetException('Expression set not found: ' + setName);
        }
        SetVersion base = baseVersion(setName);
        String baseName = base.apiName;
        String baseXml = ProgramSetupApi.findBlock(def, 'versions', '<fullName>' + baseName + '</fullName>');
        if (baseXml == null) {
            throw new ExpressionSetException('Version ' + baseName + ' not found in ' + setName);
        }

        Result r = new Result();
        r.setName = setName;
        r.oldVersion = baseName;
        String newXml = withCopies(baseXml, copies, tag, r);
        if (r.added == 0) {
            return null;
        }
        Integer newNumber = highestVersionNumber(setName) + 1;
        r.newVersion = uniqueName(def, setName + '_V' + (newNumber * 10));
        newXml = ProgramSetupApi.setFirst(newXml, 'fullName', r.newVersion);
        newXml = ProgramSetupApi.setFirst(newXml, 'label', setName.replace('_', ' ') + ' V' + newNumber);
        newXml = ProgramSetupApi.setFirst(newXml, 'status', 'Active');
        newXml = ProgramSetupApi.setFirst(newXml, 'versionNumber', String.valueOf(newNumber));

        Integer i = def.lastIndexOf('</versions>') + '</versions>'.length();
        ProgramSetupApi.updateMetadata('ExpressionSetDefinition', def.substring(0, i) + newXml + def.substring(i));
        return r;
    }

    /** The version XML with the copied steps and variables added. Fills r.added and r.skipped. */
    @TestVisible
    private static String withCopies(String versionXml, List<StepCopy> copies, String tag, Result r) {
        List<String> steps = ProgramSetupApi.blocks(versionXml, 'steps');
        Set<String> stepNames = new Set<String>();
        Integer topSequence = 0;
        Integer outputNumber = 0;
        for (String s : steps) {
            stepNames.add(stepName(s));
            if (!s.contains('<parentStep>')) {
                topSequence = Math.max(topSequence, Integer.valueOf(ProgramSetupApi.firstValue(s, 'sequenceNumber', '0')));
            }
        }
        Matcher m = Pattern.compile('condition_output__(\\d+)').matcher(versionXml);
        while (m.find()) {
            outputNumber = Math.max(outputNumber, Integer.valueOf(m.group(1)));
        }

        String newBranchName = uniqueStep('Branch_' + tag, stepNames);
        String newBranch;
        String addedSteps = '';
        String addedVariables = '';
        Integer n = 0;
        for (StepCopy c : copies) {
            if (stepNames.contains(c.newMatrix)) {
                r.skipped.add(c.newMatrix + ' (already in ' + r.setName + ')');
                continue;
            }
            String cond = conditionStep(steps, c.sourceSetValue, c.sourceCoverage);
            if (cond == null) {
                throw new ExpressionSetException('No condition for ' + c.sourceSetValue + ' / ' + c.sourceCoverage
                    + ' in ' + r.setName);
            }
            String condName = stepName(cond);
            String bkm = childStep(steps, condName);
            if (bkm == null) {
                throw new ExpressionSetException('No matrix step under ' + condName + ' in ' + r.setName);
            }
            String sourceMatrix = stepName(bkm);
            if (newBranch == null) {
                String branch = namedStep(steps, ProgramSetupApi.firstValue(cond, 'parentStep', ''));
                newBranch = replaceStepName(branch, newBranchName);
                newBranch = ProgramSetupApi.setFirst(newBranch, 'sequenceNumber', String.valueOf(topSequence + 1));
                stepNames.add(newBranchName);
            }
            n++;
            outputNumber++;
            String newCondName = uniqueStep('Condition_' + tag + '_' + n, stepNames);
            stepNames.add(newCondName);
            String oldOutput = ProgramSetupApi.firstValue(cond, 'resultParameter', '');
            String newOutput = 'condition_output__' + outputNumber;

            String newCond = replaceStepName(cond, newCondName)
                .replace('<parentStep>' + ProgramSetupApi.firstValue(cond, 'parentStep', '') + '</parentStep>',
                         '<parentStep>' + newBranchName + '</parentStep>')
                .replace(literal(c.sourceSetValue), literal(c.newSetValue))
                .replace(literal(c.sourceCoverage), literal(c.newCoverage))
                .replace('<resultParameter>' + oldOutput + '</resultParameter>', '<resultParameter>' + newOutput + '</resultParameter>');

            String newBkm = replaceStepName(bkm, c.newMatrix)
                .replace('<label>' + sourceMatrix + '</label>', '<label>' + c.newMatrix + '</label>')
                .replace('<decisionTableName>' + sourceMatrix + '</decisionTableName>', '<decisionTableName>' + c.newMatrix + '</decisionTableName>')
                .replace('<parentStep>' + condName + '</parentStep>', '<parentStep>' + newCondName + '</parentStep>');
            stepNames.add(c.newMatrix);
            addedSteps += newCond + newBkm;

            String condVar = ProgramSetupApi.findBlock(versionXml, 'variables', '<resultStep>' + condName + '</resultStep>');
            if (condVar != null) {
                addedVariables += condVar.replace(oldOutput + '<', newOutput + '<')
                    .replace('<resultStep>' + condName + '</resultStep>', '<resultStep>' + newCondName + '</resultStep>');
            }
            String matrixVar = ProgramSetupApi.findBlock(versionXml, 'variables', '<name>' + sourceMatrix + '</name>');
            if (matrixVar != null) {
                addedVariables += matrixVar.replace('>' + sourceMatrix + '<', '>' + c.newMatrix + '<');
            }
            r.added++;
        }
        if (r.added == 0) {
            return versionXml;
        }
        Integer i = versionXml.lastIndexOf('</steps>') + '</steps>'.length();
        String xml = versionXml.substring(0, i) + newBranch + addedSteps + versionXml.substring(i);
        if (addedVariables != '') {
            Integer j = xml.lastIndexOf('</variables>');
            if (j < 0) {
                throw new ExpressionSetException('No variables in ' + r.setName + '; can\'t add the condition variables.');
            }
            j += '</variables>'.length();
            xml = xml.substring(0, j) + addedVariables + xml.substring(j);
        }
        return xml;
    }

    // ------------------------------------------------------------------ routing lookup (callout)

    /**
     * The matrix the current version of setName looks up for (setValue, coverage), or null when that
     * program and coverage level isn't routed.
     */
    public static String matrixFor(String setName, String setValue, String coverage) {
        return routes(setName).get(setValue + '|' + coverage);
    }

    /**
     * Every route in the current version of setName: 'set value|coverage level' => matrix. Read once per
     * transaction. A condition with two text values is stored under both orders, so the lookup doesn't
     * depend on which value the condition names first.
     */
    public static Map<String, String> routes(String setName) {
        if (testRouting != null) {
            Map<String, String> r = testRouting.get(setName);
            return r == null ? new Map<String, String>() : r;
        }
        if (routeCache.containsKey(setName)) {
            return routeCache.get(setName);
        }
        String def = ProgramSetupApi.readMetadata('ExpressionSetDefinition', setName);
        if (def == null) {
            throw new ExpressionSetException('Expression set not found: ' + setName);
        }
        Map<String, String> out = new Map<String, String>();
        String versionXml = ProgramSetupApi.findBlock(def, 'versions', '<fullName>' + baseVersion(setName).apiName + '</fullName>');
        if (versionXml != null) {
            List<String> steps = ProgramSetupApi.blocks(versionXml, 'steps');
            Map<String, String> matrixByParent = new Map<String, String>();
            for (String st : steps) {
                if (st.contains('<stepType>BusinessKnowledgeModel</stepType>')) {
                    String parent = ProgramSetupApi.firstValue(st, 'parentStep', null);
                    if (parent != null) {
                        matrixByParent.put(parent, ProgramSetupApi.firstValue(st, 'decisionTableName', stepName(st)));
                    }
                }
            }
            Pattern p = Pattern.compile('&apos;(.*?)&apos;');
            for (String st : steps) {
                if (!st.contains('<stepType>AdvancedCondition</stepType>')) {
                    continue;
                }
                String matrix = matrixByParent.get(stepName(st));
                if (matrix == null) {
                    continue;
                }
                List<String> values = new List<String>();
                Matcher m = p.matcher(st);
                while (m.find()) {
                    String v = m.group(1).replace('&lt;', '<').replace('&gt;', '>').replace('&amp;', '&');
                    if (!values.contains(v)) {
                        values.add(v);
                    }
                }
                if (values.size() == 2) {
                    out.put(values[0] + '|' + values[1], matrix);
                    out.put(values[1] + '|' + values[0], matrix);
                }
            }
        }
        routeCache.put(setName, out);
        return out;
    }

    // ------------------------------------------------------------------ step helpers

    /** The step's own name (not a mapping's name inside it). */
    @TestVisible
    private static String stepName(String step) {
        Integer cut = Math.max(step.lastIndexOf('</decisionTable>'), step.lastIndexOf('</advancedCondition>'));
        String tail = cut >= 0 ? step.substring(cut) : step;
        return ProgramSetupApi.firstValue(tail, 'name', null);
    }

    private static String replaceStepName(String step, String newName) {
        String oldName = stepName(step);
        Integer cut = Math.max(step.lastIndexOf('</decisionTable>'), step.lastIndexOf('</advancedCondition>'));
        Integer startAt = cut >= 0 ? cut : 0;
        return step.substring(0, startAt)
            + step.substring(startAt).replace('<name>' + oldName + '</name>', '<name>' + newName + '</name>');
    }

    private static String conditionStep(List<String> steps, String setValue, String coverage) {
        for (String s : steps) {
            if (s.contains('<stepType>AdvancedCondition</stepType>')
                && s.contains(literal(setValue)) && s.contains(literal(coverage))) {
                return s;
            }
        }
        return null;
    }

    private static String childStep(List<String> steps, String parentName) {
        for (String s : steps) {
            if (s.contains('<parentStep>' + parentName + '</parentStep>')
                && s.contains('<stepType>BusinessKnowledgeModel</stepType>')) {
                return s;
            }
        }
        return null;
    }

    private static String namedStep(List<String> steps, String name) {
        for (String s : steps) {
            if (stepName(s) == name) {
                return s;
            }
        }
        throw new ExpressionSetException('Step not found: ' + name);
    }

    private static String uniqueStep(String wanted, Set<String> taken) {
        String name = wanted;
        Integer i = 2;
        while (taken.contains(name)) {
            name = wanted + '_' + i++;
        }
        return name;
    }

    /** A text value as written in a condition, e.g. &apos;Elite - FL&apos;. */
    @TestVisible
    private static String literal(String value) {
        return '&apos;' + value.replace('&', '&amp;').replace('<', '&lt;').replace('>', '&gt;') + '&apos;';
    }

    private static String uniqueName(String def, String wanted) {
        String name = wanted;
        Integer i = 2;
        while (def.contains('<fullName>' + name + '</fullName>')) {
            name = wanted + '_' + i++;
        }
        return name;
    }

    // ------------------------------------------------------------------ versions (queries and record updates)

    /** The version a new program is added to: the open-ended active version with the latest start. */
    @TestVisible
    private static SetVersion baseVersion(String setName) {
        SetVersion best;
        for (SetVersion v : versions(setName)) {
            if (v.active && v.endAt == null
                && (best == null || later(v.startAt, best.startAt))) {
                best = v;
            }
        }
        if (best == null) {
            throw new ExpressionSetException('No open-ended active version in ' + setName);
        }
        return best;
    }

    private static Boolean later(Datetime a, Datetime b) {
        return b == null ? a != null : (a != null && a > b);
    }

    private static Integer highestVersionNumber(String setName) {
        Integer n = 0;
        for (SetVersion v : versions(setName)) {
            n = Math.max(n, v.versionNumber);
        }
        return n;
    }

    /** Switches a version off (record update; allowed on an active version). */
    public static void switchOff(String setName, String versionApiName) {
        setActive(setName, versionApiName, false);
    }

    /** Switches a version back on (used to undo when the test quotes don't match). */
    public static void switchOn(String setName, String versionApiName) {
        setActive(setName, versionApiName, true);
    }

    private static void setActive(String setName, String versionApiName, Boolean active) {
        for (SetVersion v : versions(setName)) {
            if (v.apiName == versionApiName) {
                ExpressionSetVersion change = new ExpressionSetVersion(Id = v.id, IsActive = active);
                if (testUpdates != null) {
                    testUpdates.add(change);
                } else {
                    update change;
                }
                return;
            }
        }
        throw new ExpressionSetException('Version not found: ' + versionApiName);
    }

    public static List<SetVersion> versions(String setName) {
        if (testVersions != null) {
            return testVersions;
        }
        List<SetVersion> out = new List<SetVersion>();
        for (ExpressionSetVersion v : [SELECT Id, ApiName, VersionNumber, IsActive, StartDateTime, EndDateTime
                                       FROM ExpressionSetVersion WHERE ExpressionSet.Name = :setName
                                       ORDER BY VersionNumber]) {
            out.add(new SetVersion(v.Id, v.ApiName, Integer.valueOf(v.VersionNumber), v.IsActive, v.StartDateTime, v.EndDateTime));
        }
        return out;
    }

    // ------------------------------------------------------------------ run (callout)

    /** Runs the expression set like a quote; returns the first output's results (variable => value). */
    public static Map<String, Object> run(String setName, Map<String, Object> inputs, Date effectiveDate) {
        Map<String, Object> payload = new Map<String, Object>{ 'inputs' => new List<Object>{ inputs } };
        if (effectiveDate != null) {
            payload.put('options', new Map<String, Object>{
                'effectiveDate' => ProgramSetupApi.isoGmt(ProgramSetupApi.startOfDay(effectiveDate).addHours(12))
            });
        }
        Map<String, Object> res = (Map<String, Object>) ProgramSetupApi.postJson(
            '/connect/business-rules/expressionSet/' + setName, payload);
        List<Object> outputs = res == null ? null : (List<Object>) res.get('outputs');
        if (outputs == null || outputs.isEmpty()) {
            return new Map<String, Object>();
        }
        Object results = ((Map<String, Object>) outputs[0]).get('results');
        return results == null ? new Map<String, Object>() : (Map<String, Object>) results;
    }
}