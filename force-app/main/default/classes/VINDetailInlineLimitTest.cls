/**
 * @description MIB-150. The inline limit (Class_Guide_Setting.Default.Inline_Limit__c) counts per transaction, so a
 * large load sent in one transaction (Data Loader / Bulk API batches arrive as several 200-row trigger chunks)
 * classifies at most that many VINs inline and leaves the rest to the background job.
 */
@isTest
private class VINDetailInlineLimitTest {

    static VIN_Detail__c vin(String model, String squish) {
        return new VIN_Detail__c(
            Ethnicity__c = 'American', MAK_NM__c = 'FORD', MDL_DESC__c = model, TRIM_DESC__c = 'XLT',
            BDY_STYLE_CD__c = 'PK', BODY_STYLE_DESC__c = 'PICKUP', DRV_TYP_CD__c = '4WD',
            ENG_FUEL_DESC__c = 'GAS', MDL_YR__c = '2027', NCI_MAK_ABBR_CD__c = 'FORD',
            VIN_SIGNI_PATTRN_MASK__c = squish);
    }

    @isTest
    static void inlineLimitIsPerTransaction() {
        ClassGuideApplyBatch.dispatchDisabled = true;
        ClassificationEngine.settingOverride = new Class_Guide_Setting__mdt(Rule_Engine_Ingestion__c = true, Inline_Limit__c = 2);
        Class_Guide__c g = new Class_Guide__c(Name = 'INLINE LIMIT TEST GUIDE', Partner__c = 'MBI', Active__c = true);
        insert g;
        insert new Class_Rule__c(Class_Guide__c = g.Id, Class__c = '3', Ethnicity__c = 'American', Makes__c = 'FORD', Active__c = true);

        List<VIN_Detail__c> first = new List<VIN_Detail__c>{ vin('F150', '1FTFW1E5*RF******'), vin('F250', '1FT7W2B6*RE******') };
        insert first;
        List<VIN_Detail__c> second = new List<VIN_Detail__c>{ vin('RANGER', '1FTER4FH*RL******'), vin('MAVERICK', '3FTTW8E3*RR******') };
        insert second;

        System.assertEquals(2, [SELECT COUNT() FROM VIN_Class__c WHERE Class_Guide__c = :g.Id AND Squish_VIN__c IN :first],
            'First save classified inline');
        System.assertEquals(0, [SELECT COUNT() FROM VIN_Detail__c WHERE Id IN :first AND Classification_Pending__c = true]);
        System.assertEquals(2, [SELECT COUNT() FROM VIN_Detail__c WHERE Id IN :second AND Classification_Pending__c = true],
            'Second save in the same transaction is over the limit: left for the background job');
        System.assertEquals(0, [SELECT COUNT() FROM VIN_Class__c WHERE Class_Guide__c = :g.Id AND Squish_VIN__c IN :second]);
    }
}