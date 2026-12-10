/**
 * MIB-130: tests for ContractSummaryTableController. They read the deployed
 * Contract_Summary_Field__mdt records (custom metadata is visible in tests).
 */
@isTest
private class ContractSummaryTableControllerTest {

    @isTest
    static void commissionsTableHasAllRowsInOrder() {
        Test.startTest();
        ContractSummaryTableController.SummaryTable table = ContractSummaryTableController.getTableConfig('Commissions');
        Test.stopTest();

        System.assertEquals(new List<String>{ 'Written', 'Cancel', 'Net', 'Earned', 'Unearned' }, table.columns, 'Commissions columns');
        System.assertEquals(22, table.rows.size(), 'Commissions has 19 fee types plus Reserve, Dealer Cost and Retail Cost');
        System.assertEquals('Admin Fee', table.rows[0].label, 'Admin Fee comes first');
        System.assertEquals('Retail Cost', table.rows[21].label, 'Retail Cost comes last');
        for (Integer i = 1; i < table.rows.size(); i++) {
            System.assert(table.rows[i - 1].rowOrder <= table.rows[i].rowOrder, 'Rows are sorted by Row Order');
        }
    }

    @isTest
    static void fieldsThatBreakThePatternAreMapped() {
        Map<String, ContractSummaryTableController.SummaryRow> rows = rowsByLabel('Commissions');

        System.assertEquals('Admin_Cost__c', rows.get('Admin Fee').fields.get('Written'), 'Admin Fee written');
        System.assertEquals('Agent_Commision__c', rows.get('Agent Commission').fields.get('Written'), 'Misspelled API name used as is');
        System.assertEquals('Cancelled_CLIP_Fee__c', rows.get('CLIP Fee').fields.get('Cancel'), 'CLIP cancel');
        System.assertEquals('Ceding_Cancel_Fee__c', rows.get('Ceding Fee').fields.get('Cancel'), 'Ceding cancel');
        System.assertEquals('Ceding_Earned__c', rows.get('Ceding Fee').fields.get('Earned'), 'Ceding earned');
        System.assertEquals('PremiumAmount', rows.get('Retail Cost').fields.get('Written'), 'Retail Cost written');
        System.assertEquals('Net_Dealer_Cost1__c', rows.get('Dealer Cost').fields.get('Net'), 'Dealer Cost net');
        System.assert(!rows.containsKey('MBI Seller Commission'), 'MBI Seller Commission is the same as Seller Commission, so only Seller Commission shows');
        System.assertEquals('Seller_Commission__c', rows.get('Seller Commission').fields.get('Written'), 'Seller Commission written');
    }

    @isTest
    static void fundingTableLeavesOutRowsWithoutFundingFields() {
        Map<String, ContractSummaryTableController.SummaryRow> rows = rowsByLabel('Funding');

        System.assertEquals(20, rows.size(), '19 fee types plus Reserve');
        System.assert(!rows.containsKey('MBI Seller Commission'), 'No MBI Seller Commission row');
        System.assert(!rows.containsKey('Dealer Cost'), 'No funding fields for Dealer Cost');
        System.assert(!rows.containsKey('Retail Cost'), 'No funding fields for Retail Cost');
        System.assertEquals('Funded_Reserve__c', rows.get('Reserve').fields.get('Net Funded'), 'Reserve net funded');
        System.assertEquals('Reserve_Recievable__c', rows.get('Reserve').fields.get('Receivable'), 'Reserve receivable');
    }

    @isTest
    static void everyConfiguredFieldExistsOnTheContract() {
        Map<String, Schema.SObjectField> contractFields = Schema.SObjectType.InsurancePolicy.fields.getMap();
        List<Schema.SObjectField> columnFields = new List<Schema.SObjectField>{
            Contract_Summary_Field__mdt.Written_Field__c, Contract_Summary_Field__mdt.Cancel_Field__c,
            Contract_Summary_Field__mdt.Net_Field__c, Contract_Summary_Field__mdt.Earned_Field__c,
            Contract_Summary_Field__mdt.Unearned_Field__c, Contract_Summary_Field__mdt.Net_Funded_Field__c,
            Contract_Summary_Field__mdt.Receivable_Field__c
        };
        Integer cells = 0;
        for (Contract_Summary_Field__mdt rowConfig : Contract_Summary_Field__mdt.getAll().values()) {
            for (Schema.SObjectField columnField : columnFields) {
                String apiName = (String) rowConfig.get(columnField);
                if (String.isNotBlank(apiName)) {
                    System.assert(contractFields.containsKey(apiName.toLowerCase()),
                        'Contract field missing: ' + apiName + ' (' + rowConfig.DeveloperName + ')');
                    cells++;
                }
            }
        }
        System.assertEquals(22, Contract_Summary_Field__mdt.getAll().size(), '22 fee and commission types');
        System.assertEquals(150, cells, '22 rows x 5 Commissions columns + 20 rows x 2 Funding columns');
    }

    @isTest
    static void unknownTableIsRejected() {
        Boolean failed = false;
        try {
            ContractSummaryTableController.getTableConfig('Bogus');
        } catch (AuraHandledException e) {
            failed = true;
        }
        System.assert(failed, 'An unknown table name should be rejected');

        failed = false;
        try {
            ContractSummaryTableController.getTableConfig(null);
        } catch (AuraHandledException e) {
            failed = true;
        }
        System.assert(failed, 'A blank table name should be rejected');
    }

    private static Map<String, ContractSummaryTableController.SummaryRow> rowsByLabel(String tableName) {
        Map<String, ContractSummaryTableController.SummaryRow> rows = new Map<String, ContractSummaryTableController.SummaryRow>();
        for (ContractSummaryTableController.SummaryRow row : ContractSummaryTableController.getTableConfig(tableName).rows) {
            rows.put(row.label, row);
        }
        return rows;
    }
}