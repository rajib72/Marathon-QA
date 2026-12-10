/**
 * MIB-100 Program Setup wizard: runs a setup's steps in the background, one job at a time.
 *
 * start() creates a step record for each selected step (in the order of ORDER) and queues the first
 * job. Each job runs one phase of the next unfinished step, saves what happened (status, message,
 * phase, state, created items, a line in the setup's log) and queues the next job. A step that waits
 * for a load is checked again a minute later; a step that waits for a deploy is continued by the
 * deploy's callback (waitOver). Steps the wizard doesn't automate yet are marked Manual with
 * instructions. When every step is finished the setup becomes Completed, Completed_Manual_Steps or Failed;
 * a failed step stops the run and can be run again with rerun().
 */
public with sharing class ProgramSetupRunner implements Queueable, Database.AllowsCallouts {
    public class RunnerException extends Exception {}

    /** The order steps run in (same as the Program_Setup_Steps value set). */
    public static final List<String> ORDER = new List<String>{
        'Client', 'Coverage_Levels', 'Picklist_Values', 'Dealer_Code_Lookup', 'Matrices', 'State_Set',
        'Class_Guide', 'Allocations', 'Shared_Tables', 'Report_Request_Mapping', 'Expression_Sets', 'Program_Check'
    };

    /** Steps with code; every other step is Manual. */
    public static final Map<String, Type> HANDLERS = new Map<String, Type>{
        'Matrices' => ProgramSetupMatricesStep.class,
        'Expression_Sets' => ProgramSetupExpressionSetsStep.class
    };

    public static final Integer LOG_LIMIT = 131072;

    /** Test hooks: handlers to use instead of HANDLERS, and how many jobs would have been queued. */
    @TestVisible private static Map<String, ProgramSetupStep> testHandlers;
    @TestVisible private static Integer queued = 0;

    private Id setupId;

    public ProgramSetupRunner(Id setupId) {
        this.setupId = setupId;
    }

    // ------------------------------------------------------------------ entry points

    /** Creates the missing step records for the selected steps and starts the run. */
    public static void start(Id setupId) {
        Program_Setup__c setup = [SELECT Id, Status__c, Steps_Selected__c,
                                  (SELECT Step__c FROM Steps__r) FROM Program_Setup__c WHERE Id = :setupId WITH SYSTEM_MODE];
        if (setup.Status__c == 'In_Progress') {
            throw new RunnerException('This setup is already running.');
        }
        if (String.isBlank(setup.Steps_Selected__c)) {
            throw new RunnerException('Select at least one step.');
        }
        Set<String> selected = new Set<String>(setup.Steps_Selected__c.split(';'));
        Set<String> existing = new Set<String>();
        for (Program_Setup_Step__c s : setup.Steps__r) {
            existing.add(s.Step__c);
        }
        List<Program_Setup_Step__c> steps = new List<Program_Setup_Step__c>();
        for (Integer i = 0; i < ORDER.size(); i++) {
            String name = ORDER[i];
            if (selected.contains(name) && !existing.contains(name)) {
                steps.add(new Program_Setup_Step__c(Program_Setup__c = setupId, Step__c = name,
                    Sequence__c = (i + 1) * 10, Status__c = 'Not_Started'));
            }
        }
        Database.insert(steps, AccessLevel.SYSTEM_MODE);
        Database.update(new Program_Setup__c(Id = setupId, Status__c = 'In_Progress',
            Log__c = appendLog(setup.Id, 'Run started.')), AccessLevel.SYSTEM_MODE);
        enqueue(setupId, 0);
    }

    /** Runs a finished or failed step again from its first phase, then carries on with the rest. */
    public static void rerun(Id stepId) {
        Program_Setup_Step__c step = [SELECT Id, Step__c, Program_Setup__c, Program_Setup__r.Status__c
                                      FROM Program_Setup_Step__c WHERE Id = :stepId WITH SYSTEM_MODE];
        if (step.Program_Setup__r.Status__c == 'In_Progress') {
            throw new RunnerException('This setup is already running.');
        }
        Database.update(new Program_Setup_Step__c(Id = stepId, Status__c = 'Not_Started', Phase__c = null,
            State__c = null, Message__c = null, Started__c = null, Finished__c = null), AccessLevel.SYSTEM_MODE);
        Database.update(new Program_Setup__c(Id = step.Program_Setup__c, Status__c = 'In_Progress',
            Log__c = appendLog(step.Program_Setup__c, 'Re-run of ' + step.Step__c + '.')), AccessLevel.SYSTEM_MODE);
        enqueue(step.Program_Setup__c, 0);
    }

    /** Called when a background deploy a step waited for has finished. */
    public static void waitOver(Id stepId, Boolean success, String message) {
        Program_Setup_Step__c step = [SELECT Id, Step__c, Program_Setup__c FROM Program_Setup_Step__c
                                      WHERE Id = :stepId WITH SYSTEM_MODE];
        String status = success ? 'Done' : 'Failed';
        Database.update(new Program_Setup_Step__c(Id = stepId, Status__c = status, Message__c = message.left(32000),
            Finished__c = System.now()), AccessLevel.SYSTEM_MODE);
        Program_Setup__c setup = new Program_Setup__c(Id = step.Program_Setup__c,
            Log__c = appendLog(step.Program_Setup__c, step.Step__c + ': ' + status + '. ' + message));
        if (!success) {
            setup.Status__c = 'Failed';
        }
        Database.update(setup, AccessLevel.SYSTEM_MODE);
        if (success) {
            enqueue(step.Program_Setup__c, 0);
        }
    }

    // ------------------------------------------------------------------ one job

    public void execute(QueueableContext qc) {
        runOnce();
    }

    /** Runs one phase of the next unfinished step. */
    @TestVisible
    private void runOnce() {
        Program_Setup__c setup = [
            SELECT Id, Name, Setup_Type__c, Status__c, Contract_Type__c, Client__c, New_Client_Name__c,
                   New_Client_Account_Number__c, Source_Product__c, Product__c, Rate_Set__c, Option_Set__c,
                   Surcharge_Set__c, State_Set__c, Class_Guide__c, Effective_Date__c, Steps_Selected__c
            FROM Program_Setup__c WHERE Id = :setupId WITH SYSTEM_MODE];
        if (setup.Status__c != 'In_Progress') {
            return;
        }
        List<Program_Setup_Step__c> open = [
            SELECT Id, Step__c, Status__c, Phase__c, State__c, Started__c, Created_Items__c, Sequence__c
            FROM Program_Setup_Step__c
            WHERE Program_Setup__c = :setupId AND Status__c IN ('Not_Started', 'Running')
            WITH SYSTEM_MODE ORDER BY Sequence__c LIMIT 1];
        if (open.isEmpty()) {
            finish(setup);
            return;
        }
        Program_Setup_Step__c step = open[0];

        ProgramSetupStep.Context c = new ProgramSetupStep.Context();
        c.setup = setup;
        c.coverages = coverages(setupId);
        c.step = step;
        c.phase = step.Phase__c == null ? 0 : Integer.valueOf(step.Phase__c);
        c.state = String.isBlank(step.State__c) ? new Map<String, Object>()
            : (Map<String, Object>) JSON.deserializeUntyped(step.State__c);

        ProgramSetupStep.Result r;
        try {
            ProgramSetupStep handler = handlerFor(step.Step__c);
            r = handler == null ? ProgramSetupStep.manual(ProgramSetupStep.HOW_TO.get(step.Step__c)) : handler.run(c);
        } catch (Exception e) {
            r = ProgramSetupStep.failed(e.getTypeName() + ': ' + e.getMessage());
        }
        save(setup, step, r);
    }

    private void save(Program_Setup__c setup, Program_Setup_Step__c step, ProgramSetupStep.Result r) {
        Boolean finished = r.status == ProgramSetupStep.DONE || r.status == ProgramSetupStep.FAILED
            || r.status == ProgramSetupStep.MANUAL || r.status == ProgramSetupStep.SKIPPED;
        Program_Setup_Step__c upd = new Program_Setup_Step__c(Id = step.Id,
            Status__c = finished ? r.status : 'Running',
            Message__c = r.message == null ? null : r.message.left(32000),
            Phase__c = r.nextPhase,
            State__c = r.state == null ? null : JSON.serialize(r.state));
        if (step.Started__c == null) {
            upd.Started__c = System.now();
        }
        if (finished) {
            upd.Finished__c = System.now();
            upd.Phase__c = null;
            upd.State__c = null;
        }
        if (!r.createdItems.isEmpty()) {
            List<Object> items = String.isBlank(step.Created_Items__c) ? new List<Object>()
                : (List<Object>) JSON.deserializeUntyped(step.Created_Items__c);
            items.addAll(r.createdItems);
            upd.Created_Items__c = JSON.serialize(items).left(LOG_LIMIT);
        }
        if (upd.State__c != null && upd.State__c.length() > LOG_LIMIT) {
            upd.Status__c = 'Failed';
            upd.Finished__c = System.now();
            upd.Message__c = 'The step\'s saved state is too large (over ' + LOG_LIMIT + ' characters).';
            upd.State__c = null;
            r.status = ProgramSetupStep.FAILED;
        }

        Savepoint sp = Database.setSavepoint();
        try {
            if (!r.recordUpdates.isEmpty() && r.status != ProgramSetupStep.FAILED) {
                Database.update(r.recordUpdates, AccessLevel.SYSTEM_MODE);
            }
        } catch (Exception e) {
            Database.rollback(sp);
            upd.Status__c = 'Failed';
            upd.Finished__c = System.now();
            upd.Message__c = ('Could not save the step\'s record changes: ' + e.getMessage() + ' ' + r.message).left(32000);
            r.status = ProgramSetupStep.FAILED;
        }
        Database.update(upd, AccessLevel.SYSTEM_MODE);

        Program_Setup__c s = new Program_Setup__c(Id = setup.Id,
            Log__c = appendLog(setup.Id, step.Step__c + ': ' + r.status + (r.message == null ? '' : '. ' + r.message)));
        if (r.status == ProgramSetupStep.FAILED) {
            s.Status__c = 'Failed';
        }
        Database.update(s, AccessLevel.SYSTEM_MODE);

        if (r.status == ProgramSetupStep.RETRY) {
            enqueue(setup.Id, 1);
        } else if (r.status != ProgramSetupStep.FAILED && r.status != ProgramSetupStep.WAIT) {
            enqueue(setup.Id, 0);
        }
    }

    /** No unfinished steps left: sets the setup's final status. */
    private static void finish(Program_Setup__c setup) {
        Set<String> statuses = new Set<String>();
        for (Program_Setup_Step__c s : [SELECT Status__c FROM Program_Setup_Step__c
                                        WHERE Program_Setup__c = :setup.Id WITH SYSTEM_MODE]) {
            statuses.add(s.Status__c);
        }
        String status = statuses.contains('Failed') ? 'Failed'
            : statuses.contains('Manual') ? 'Completed_Manual_Steps' : 'Completed';
        Database.update(new Program_Setup__c(Id = setup.Id, Status__c = status,
            Log__c = appendLog(setup.Id, 'Run finished: ' + status + '.')), AccessLevel.SYSTEM_MODE);
    }

    // ------------------------------------------------------------------ helpers

    public static List<Program_Setup_Coverage__c> coverages(Id setupId) {
        return [SELECT Id, Name, Sequence__c, Source_Coverage_Level__c, Source_Coverage_Level__r.Name,
                       New_Coverage_Level_Name__c, Coverage_Level__c, Coverage_Level__r.Name, Dealer_Program_Id__c,
                       Rate_Matrix__c, Option_Matrix__c, Surcharge_Matrix__c, Rate_File__c, Option_File__c, Surcharge_File__c
                FROM Program_Setup_Coverage__c WHERE Program_Setup__c = :setupId WITH SYSTEM_MODE
                ORDER BY Sequence__c NULLS LAST, Name];
    }

    private static ProgramSetupStep handlerFor(String stepName) {
        if (testHandlers != null) {
            return testHandlers.get(stepName);
        }
        Type t = HANDLERS.get(stepName);
        return t == null ? null : (ProgramSetupStep) t.newInstance();
    }

    /** The setup's log with a time-stamped line added (oldest lines dropped past the field size). */
    private static String appendLog(Id setupId, String line) {
        String log = [SELECT Log__c FROM Program_Setup__c WHERE Id = :setupId WITH SYSTEM_MODE].Log__c;
        String stamp = System.now().format('yyyy-MM-dd HH:mm:ss', ProgramSetupApi.ORG_TIME_ZONE);
        String out = (log == null ? '' : log + '\n') + stamp + '  ' + line.left(4000);
        return out.length() > LOG_LIMIT ? out.right(LOG_LIMIT) : out;
    }

    private static void enqueue(Id setupId, Integer delayMinutes) {
        if (Test.isRunningTest()) {
            queued++;
            return;
        }
        if (delayMinutes > 0) {
            System.enqueueJob(new ProgramSetupRunner(setupId), delayMinutes);
        } else {
            System.enqueueJob(new ProgramSetupRunner(setupId));
        }
    }
}