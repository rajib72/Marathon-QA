@isTest
private class ProgramSetupRunnerTest {
    /** A step that does what the test tells it, one answer per call. */
    private class FakeStep extends ProgramSetupStep {
        private List<String> answers;
        public List<Integer> phasesSeen = new List<Integer>();
        public List<Map<String, Object>> statesSeen = new List<Map<String, Object>>();

        FakeStep(List<String> answers) {
            this.answers = answers;
        }

        public override ProgramSetupStep.Result run(ProgramSetupStep.Context c) {
            phasesSeen.add(c.phase);
            statesSeen.add(c.state);
            String a = answers.remove(0);
            if (a == 'throw') {
                throw new ProgramSetupRunner.RunnerException('boom');
            }
            if (a == ProgramSetupStep.NEXT) {
                return ProgramSetupStep.next(c.phase + 1, new Map<String, Object>{ 'n' => c.phase + 1 }, 'phase ' + c.phase);
            }
            if (a == ProgramSetupStep.RETRY) {
                return ProgramSetupStep.retry(c.phase, c.state, 'waiting');
            }
            if (a == ProgramSetupStep.WAIT) {
                return ProgramSetupStep.waitFor(c.state, 'deploying');
            }
            ProgramSetupStep.Result r = ProgramSetupStep.done('all good');
            r.createdItems.add(new Map<String, Object>{ 'type' => 'Test' });
            r.recordUpdates.add(new Program_Setup_Coverage__c(Id = c.coverages[0].Id, Rate_Matrix__c = 'Done_Mx'));
            return r;
        }
    }

    private static Program_Setup__c newSetup(String steps) {
        Program_Setup__c ps = new Program_Setup__c(Setup_Type__c = 'Partial', Contract_Type__c = 'Auto',
            Effective_Date__c = Date.newInstance(2027, 1, 1), Steps_Selected__c = steps);
        Database.insert(ps, AccessLevel.SYSTEM_MODE);
        Database.insert(new Program_Setup_Coverage__c(Program_Setup__c = ps.Id, New_Coverage_Level_Name__c = 'Gold',
            Sequence__c = 1), AccessLevel.SYSTEM_MODE);
        return ps;
    }

    private static Program_Setup__c reload(Id id) {
        return [SELECT Status__c, Log__c FROM Program_Setup__c WHERE Id = :id WITH SYSTEM_MODE];
    }

    private static Program_Setup_Step__c stepOf(Id setupId, String step) {
        return [SELECT Id, Status__c, Message__c, Phase__c, State__c, Started__c, Finished__c, Created_Items__c, Sequence__c
                FROM Program_Setup_Step__c WHERE Program_Setup__c = :setupId AND Step__c = :step WITH SYSTEM_MODE];
    }

    @isTest
    static void startCreatesTheStepsInOrderAndQueuesTheRun() {
        Program_Setup__c ps = newSetup('Matrices;Client');
        ProgramSetupRunner.start(ps.Id);

        Assert.areEqual(10, stepOf(ps.Id, 'Client').Sequence__c);
        Assert.areEqual(50, stepOf(ps.Id, 'Matrices').Sequence__c);
        Assert.areEqual('In_Progress', reload(ps.Id).Status__c);
        Assert.isTrue(reload(ps.Id).Log__c.contains('Run started.'));
        Assert.areEqual(1, ProgramSetupRunner.queued);
        try {
            ProgramSetupRunner.start(ps.Id);
            Assert.fail('A running setup can\'t be started again');
        } catch (ProgramSetupRunner.RunnerException e) {
            Assert.isTrue(e.getMessage().contains('already running'));
        }
    }

    @isTest
    static void startNeedsSelectedSteps() {
        Program_Setup__c ps = newSetup(null);
        try {
            ProgramSetupRunner.start(ps.Id);
            Assert.fail('No steps selected');
        } catch (ProgramSetupRunner.RunnerException e) {
            Assert.isTrue(e.getMessage().contains('Select at least one step'));
        }
    }

    @isTest
    static void runsStepsPhaseByPhaseAndFinishes() {
        Program_Setup__c ps = newSetup('Client;Matrices');
        ProgramSetupRunner.start(ps.Id);
        FakeStep fake = new FakeStep(new List<String>{ ProgramSetupStep.NEXT, ProgramSetupStep.RETRY, ProgramSetupStep.DONE });
        ProgramSetupRunner.testHandlers = new Map<String, ProgramSetupStep>{ 'Matrices' => fake };
        ProgramSetupRunner runner = new ProgramSetupRunner(ps.Id);

        runner.runOnce(); // Client: no code yet -> Manual with instructions
        Program_Setup_Step__c client = stepOf(ps.Id, 'Client');
        Assert.areEqual('Manual', client.Status__c);
        Assert.isTrue(client.Message__c.contains('Selling Agency'));
        Assert.isNotNull(client.Finished__c);

        runner.runOnce(); // Matrices phase 0 -> Next
        Program_Setup_Step__c m = stepOf(ps.Id, 'Matrices');
        Assert.areEqual('Running', m.Status__c);
        Assert.areEqual(1, m.Phase__c);
        Assert.isTrue(m.State__c.contains('"n":1'));
        Assert.isNotNull(m.Started__c);

        Test.startTest();
        runner.runOnce(); // phase 1 -> Retry (queued again with a delay)
        Assert.areEqual(1, fake.statesSeen[1].get('n'), 'Saved state comes back');
        runner.runOnce(); // phase 1 again -> Done
        Test.stopTest();
        Assert.areEqual(new List<Integer>{ 0, 1, 1 }, fake.phasesSeen);
        m = stepOf(ps.Id, 'Matrices');
        Assert.areEqual('Done', m.Status__c);
        Assert.isNull(m.Phase__c);
        Assert.isNull(m.State__c);
        Assert.isTrue(m.Created_Items__c.contains('"type":"Test"'));
        Assert.areEqual('Done_Mx', [SELECT Rate_Matrix__c FROM Program_Setup_Coverage__c WHERE Program_Setup__c = :ps.Id WITH SYSTEM_MODE].Rate_Matrix__c);

        runner.runOnce(); // nothing left
        Program_Setup__c after = reload(ps.Id);
        Assert.areEqual('Completed_Manual_Steps', after.Status__c);
        Assert.isTrue(after.Log__c.contains('Matrices: Done. all good'));
        Assert.isTrue(after.Log__c.contains('Run finished: Completed_Manual_Steps.'));
        Assert.areEqual(5, ProgramSetupRunner.queued, 'start + one per finished or unfinished phase');
    }

    @isTest
    static void aFailedStepStopsTheRunAndCanBeRunAgain() {
        Program_Setup__c ps = newSetup('Matrices');
        ProgramSetupRunner.start(ps.Id);
        ProgramSetupRunner.testHandlers = new Map<String, ProgramSetupStep>{
            'Matrices' => new FakeStep(new List<String>{ 'throw', ProgramSetupStep.DONE })
        };
        ProgramSetupRunner runner = new ProgramSetupRunner(ps.Id);

        runner.runOnce();
        Program_Setup_Step__c m = stepOf(ps.Id, 'Matrices');
        Assert.areEqual('Failed', m.Status__c);
        Assert.isTrue(m.Message__c.contains('boom'));
        Assert.areEqual('Failed', reload(ps.Id).Status__c);
        Assert.areEqual(1, ProgramSetupRunner.queued, 'Nothing queued after a failure');

        runner.runOnce(); // setup is Failed: nothing runs
        Assert.areEqual('Failed', stepOf(ps.Id, 'Matrices').Status__c);

        ProgramSetupRunner.rerun(m.Id);
        Assert.areEqual('Not_Started', stepOf(ps.Id, 'Matrices').Status__c);
        Assert.areEqual('In_Progress', reload(ps.Id).Status__c);
        runner.runOnce();
        runner.runOnce();
        Assert.areEqual('Completed', reload(ps.Id).Status__c);
        Assert.isTrue(reload(ps.Id).Log__c.contains('Re-run of Matrices.'));
    }

    @isTest
    static void aWaitingStepIsContinuedByItsCallback() {
        Program_Setup__c ps = newSetup('Matrices;Program_Check');
        ProgramSetupRunner.start(ps.Id);
        ProgramSetupRunner.testHandlers = new Map<String, ProgramSetupStep>{
            'Matrices' => new FakeStep(new List<String>{ ProgramSetupStep.WAIT })
        };
        new ProgramSetupRunner(ps.Id).runOnce();
        Program_Setup_Step__c m = stepOf(ps.Id, 'Matrices');
        Assert.areEqual('Running', m.Status__c);
        Assert.areEqual(1, ProgramSetupRunner.queued, 'Waits for the callback');

        ProgramSetupRunner.waitOver(m.Id, true, 'deployed');
        Assert.areEqual('Done', stepOf(ps.Id, 'Matrices').Status__c);
        Assert.areEqual(2, ProgramSetupRunner.queued);

        ProgramSetupRunner.waitOver(m.Id, false, 'deploy failed');
        Assert.areEqual('Failed', reload(ps.Id).Status__c);
    }

    @isTest
    static void rerunRefusesARunningSetup() {
        Program_Setup__c ps = newSetup('Matrices');
        ProgramSetupRunner.start(ps.Id);
        Id stepId = stepOf(ps.Id, 'Matrices').Id;
        try {
            ProgramSetupRunner.rerun(stepId);
            Assert.fail('Running');
        } catch (ProgramSetupRunner.RunnerException e) {
            Assert.isTrue(e.getMessage().contains('already running'));
        }
    }
}