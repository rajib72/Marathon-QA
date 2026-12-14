/**
* @author Waidehee Kuradkar
* @dateModified 2025-05-19
* @description Test Class for VINDetailTriggerHandler
* MIB-150 (2026-12): added tests for the Class Rules engine hand-off.
*/
@isTest
public class VINDetailTriggerHandlerTest {
    // Create new Vindetail records and checks whether correct number of vinClass records are automatically created.
    // Runs with the rule engine switch off (the look-alike copy).
    @isTest
    public static void createVinClassesTest(){
        ClassificationEngine.settingOverride = new Class_Guide_Setting__mdt(Rule_Engine_Ingestion__c = false, Inline_Limit__c = 200);
        VIN_Detail__c vinDetailRec = TestDataFactory.createVinDetail(true);
        VIN_Class__c vinClassRec = TestDataFactory.createVinClass(true, vinDetailRec.Id);
        VIN_Detail__c vinDetailRecToInsert = TestDataFactory.createVinDetail(false);
        Test.startTest();
        vinDetailRecToInsert.VIN_SIGNI_PATTRN_MASK__c = 'AAAAAAAAAA**';
        insert vinDetailRecToInsert;   
        
        List<VIN_Class__c> vinClassRecCreated = [SELECT Id from VIN_Class__c where Squish_VIN__c = :vinDetailRecToInsert.Id];
        System.assertEquals(vinClassRecCreated.size(), 1 , 'Successfully created VinClass records');
 
        update vinDetailRecToInsert;     
        Test.stopTest();
    }

    // MIB-150: with the switch on, new VINs are classified by the Class Rules engine, not copied from a look-alike.
    @isTest
    public static void ruleEngineReplacesLookAlikeCopy(){
        if(!UtilityClass.triggerActiveCheck('VIN_Detail__c')){
            return;
        }
        ClassGuideApplyBatch.dispatchDisabled = true;
        ClassificationEngine.settingOverride = new Class_Guide_Setting__mdt(Rule_Engine_Ingestion__c = true, Inline_Limit__c = 200);
        VIN_Detail__c lookAlike = TestDataFactory.createVinDetail(true);
        TestDataFactory.createVinClass(true, lookAlike.Id);
        Class_Guide__c guide = new Class_Guide__c(Name = 'TEST HANDLER GUIDE', Partner__c = 'MBI', Active__c = true);
        insert guide;
        insert new Class_Rule__c(Class_Guide__c = guide.Id, Class__c = '7', Ethnicity__c = lookAlike.Ethnicity__c,
            Makes__c = lookAlike.MAK_NM__c, Active__c = true);

        Test.startTest();
        VIN_Detail__c newVin = TestDataFactory.createVinDetail(false);
        newVin.VIN_SIGNI_PATTRN_MASK__c = 'BBBBBBBBBB**';
        insert newVin;
        Test.stopTest();

        List<VIN_Class__c> classes = [SELECT Class__c, Class_Guide__c FROM VIN_Class__c WHERE Squish_VIN__c = :newVin.Id];
        System.assertEquals(1, classes.size(), 'Only the rule engine class, no look-alike copy');
        System.assertEquals(guide.Id, classes[0].Class_Guide__c, 'Class comes from the guide');
        System.assertEquals('7', classes[0].Class__c, 'Class from the rule');
    }

    // MIB-150: with the switch on, saves bigger than the inline limit are flagged for the background job.
    @isTest
    public static void largeSaveIsFlaggedPending(){
        if(!UtilityClass.triggerActiveCheck('VIN_Detail__c')){
            return;
        }
        ClassGuideApplyBatch.dispatchDisabled = true;
        ClassificationEngine.settingOverride = new Class_Guide_Setting__mdt(Rule_Engine_Ingestion__c = true, Inline_Limit__c = 0);
        VIN_Detail__c v = TestDataFactory.createVinDetail(false);
        v.VIN_SIGNI_PATTRN_MASK__c = 'CCCCCCCCCC**';
        insert v;
        System.assertEquals(true, [SELECT Classification_Pending__c FROM VIN_Detail__c WHERE Id = :v.Id].Classification_Pending__c,
            'Flagged for the background job');

        // A change that doesn't affect classification doesn't flag it again.
        ClassificationEngine.settingOverride = new Class_Guide_Setting__mdt(Rule_Engine_Ingestion__c = true, Inline_Limit__c = 200);
        update new VIN_Detail__c(Id = v.Id, Classification_Pending__c = false);
        update new VIN_Detail__c(Id = v.Id, MFG_DESC__c = 'TEST MANUFACTURER');
        System.assertEquals(false, [SELECT Classification_Pending__c FROM VIN_Detail__c WHERE Id = :v.Id].Classification_Pending__c,
            'Non-classification change: not flagged');
    }
}