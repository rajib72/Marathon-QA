/**
 * MIB-100 Program Setup wizard: Report Request mapping records (DecisionMatrixMapping__mdt).
 *
 * Records are named X<number>; the next number is worked out in each org from that org's own highest
 * (X167 in MAC QA, X168 in MAC Prod on 2026-12-08), never copied from another org. A matrix that
 * already has a mapping record is skipped, so a re-run doesn't add it twice.
 * Custom metadata records are deployed in the background; the callback updates the wizard step.
 */
public with sharing class ProgramSetupMappingService {
    public class Mapping {
        public String matrixName;
        public String tableName;
        public String coverageLevel;

        public Mapping(String matrixName, String tableName, String coverageLevel) {
            this.matrixName = matrixName;
            this.tableName = tableName;
            this.coverageLevel = coverageLevel;
        }
    }

    @TestVisible private static List<DecisionMatrixMapping__mdt> testExisting;
    @TestVisible private static Metadata.DeployContainer lastContainer;

    /** Record name => mapping, for the mappings whose matrix has no record yet. */
    public static Map<String, Mapping> plan(List<Mapping> mappings) {
        List<DecisionMatrixMapping__mdt> existing = existing();
        Set<String> mapped = new Set<String>();
        for (DecisionMatrixMapping__mdt m : existing) {
            mapped.add(m.Decision_Matrix_Name__c);
        }
        Integer next = highestNumber(existing) + 1;
        Map<String, Mapping> out = new Map<String, Mapping>();
        for (Mapping m : mappings) {
            if (mapped.contains(m.matrixName)) {
                continue;
            }
            mapped.add(m.matrixName);
            out.put('X' + next, m);
            next++;
        }
        return out;
    }

    /** Queues the deploy of the planned records. Returns the deploy job Id, or null when there's nothing to add. */
    public static Id deploy(List<Mapping> mappings, Id stepId) {
        Map<String, Mapping> planned = plan(mappings);
        if (planned.isEmpty()) {
            return null;
        }
        Metadata.DeployContainer box = new Metadata.DeployContainer();
        for (String name : planned.keySet()) {
            Mapping m = planned.get(name);
            Metadata.CustomMetadata rec = new Metadata.CustomMetadata();
            rec.fullName = 'DecisionMatrixMapping.' + name;
            rec.label = name.removeStart('X');
            rec.values.add(value('Decision_Matrix_Name__c', m.matrixName));
            rec.values.add(value('Table_Name__c', m.tableName));
            rec.values.add(value('Coverage_Level__c', m.coverageLevel));
            box.addMetadata(rec);
        }
        if (Test.isRunningTest()) {
            lastContainer = box;
            return null;
        }
        return Metadata.Operations.enqueueDeployment(box, new Callback(stepId));
    }

    private static Metadata.CustomMetadataValue value(String field, String v) {
        Metadata.CustomMetadataValue cmv = new Metadata.CustomMetadataValue();
        cmv.field = field;
        cmv.value = v;
        return cmv;
    }

    @TestVisible
    private static Integer highestNumber(List<DecisionMatrixMapping__mdt> records) {
        Integer high = 0;
        Pattern p = Pattern.compile('^X(\\d+)$');
        for (DecisionMatrixMapping__mdt m : records) {
            Matcher mt = p.matcher(m.DeveloperName);
            if (mt.matches()) {
                high = Math.max(high, Integer.valueOf(mt.group(1)));
            }
        }
        return high;
    }

    private static List<DecisionMatrixMapping__mdt> existing() {
        if (testExisting != null) {
            return testExisting;
        }
        return [SELECT DeveloperName, Decision_Matrix_Name__c FROM DecisionMatrixMapping__mdt];
    }

    /** Marks the wizard step Done or Failed when the background deploy finishes, and continues the run. */
    public class Callback implements Metadata.DeployCallback {
        private Id stepId;

        public Callback(Id stepId) {
            this.stepId = stepId;
        }

        public void handleResult(Metadata.DeployResult result, Metadata.DeployCallbackContext context) {
            if (stepId == null) {
                return;
            }
            Boolean ok = result.status == Metadata.DeployStatus.Succeeded;
            String message;
            if (ok) {
                message = 'Report Request mapping records added (' + result.numberComponentsDeployed + ').';
            } else {
                List<String> errors = new List<String>();
                if (result.details != null && result.details.componentFailures != null) {
                    for (Metadata.DeployMessage msg : result.details.componentFailures) {
                        errors.add(msg.fullName + ': ' + msg.problem);
                    }
                }
                message = 'Report Request mapping deploy ' + result.status + '. ' + String.join(errors, '; ');
            }
            // Marks the step, logs it and continues the run (wizard-owned fields: saved in system mode).
            ProgramSetupRunner.waitOver(stepId, ok, message);
        }
    }
}