@isTest
private class ProgramSetupMappingServiceTest {
    private static List<DecisionMatrixMapping__mdt> existing() {
        return new List<DecisionMatrixMapping__mdt>{
            new DecisionMatrixMapping__mdt(DeveloperName = 'X1', Decision_Matrix_Name__c = 'Mx_A'),
            new DecisionMatrixMapping__mdt(DeveloperName = 'X168', Decision_Matrix_Name__c = 'Mx_B'),
            new DecisionMatrixMapping__mdt(DeveloperName = 'Other', Decision_Matrix_Name__c = 'Mx_C')
        };
    }

    @isTest
    static void plansNamesFromThisOrgsHighestAndSkipsMappedMatrices() {
        ProgramSetupMappingService.testExisting = existing();
        Map<String, ProgramSetupMappingService.Mapping> planned = ProgramSetupMappingService.plan(
            new List<ProgramSetupMappingService.Mapping>{
                new ProgramSetupMappingService.Mapping('Mx_A', 'T', 'Elite'),
                new ProgramSetupMappingService.Mapping('Mx_New1', 'T', 'Elite'),
                new ProgramSetupMappingService.Mapping('Mx_New2', 'T', null),
                new ProgramSetupMappingService.Mapping('Mx_New2', 'T', null)
            });
        Assert.areEqual(new Set<String>{ 'X169', 'X170' }, planned.keySet());
        Assert.areEqual('Mx_New1', planned.get('X169').matrixName);
    }

    @isTest
    static void buildsTheCustomMetadataRecords() {
        ProgramSetupMappingService.testExisting = existing();
        Id job = ProgramSetupMappingService.deploy(new List<ProgramSetupMappingService.Mapping>{
            new ProgramSetupMappingService.Mapping('Mx_New1', 'New Table', 'Elite')
        }, null);
        Assert.isNull(job, 'No deploy in tests');
        Metadata.CustomMetadata rec = (Metadata.CustomMetadata) ProgramSetupMappingService.lastContainer.getMetadata()[0];
        Assert.areEqual('DecisionMatrixMapping.X169', rec.fullName);
        Assert.areEqual('169', rec.label);
        Assert.areEqual(3, rec.values.size());

        ProgramSetupMappingService.lastContainer = null;
        Assert.isNull(ProgramSetupMappingService.deploy(new List<ProgramSetupMappingService.Mapping>{
            new ProgramSetupMappingService.Mapping('Mx_A', 'T', 'Elite')
        }, null));
        Assert.isNull(ProgramSetupMappingService.lastContainer, 'Nothing to add');
    }

    @isTest
    static void callbackUpdatesTheStep() {
        Program_Setup__c ps = new Program_Setup__c(Setup_Type__c = 'Partial', Contract_Type__c = 'Auto',
            Effective_Date__c = Date.newInstance(2027, 1, 1));
        Database.insert(ps, AccessLevel.SYSTEM_MODE);
        Program_Setup_Step__c step = new Program_Setup_Step__c(Program_Setup__c = ps.Id,
            Step__c = 'Report_Request_Mapping', Status__c = 'Running');
        Database.insert(step, AccessLevel.SYSTEM_MODE);

        Metadata.DeployResult ok = new Metadata.DeployResult();
        ok.status = Metadata.DeployStatus.Succeeded;
        ok.numberComponentsDeployed = 2;
        new ProgramSetupMappingService.Callback(step.Id).handleResult(ok, null);
        Assert.areEqual('Done', [SELECT Status__c FROM Program_Setup_Step__c WHERE Id = :step.Id WITH SYSTEM_MODE].Status__c);

        Metadata.DeployResult bad = new Metadata.DeployResult();
        bad.status = Metadata.DeployStatus.Failed;
        bad.details = new Metadata.DeployDetails();
        Metadata.DeployMessage msg = new Metadata.DeployMessage();
        msg.fullName = 'DecisionMatrixMapping.X169';
        msg.problem = 'bad value';
        bad.details.componentFailures = new List<Metadata.DeployMessage>{ msg };
        new ProgramSetupMappingService.Callback(step.Id).handleResult(bad, null);
        Program_Setup_Step__c failedStep = [SELECT Status__c, Message__c FROM Program_Setup_Step__c WHERE Id = :step.Id WITH SYSTEM_MODE];
        Assert.areEqual('Failed', failedStep.Status__c);
        Assert.isTrue(failedStep.Message__c.contains('bad value'));

        new ProgramSetupMappingService.Callback(null).handleResult(ok, null);
    }
}