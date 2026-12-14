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
        System.assert(table.allocationColumns.isEmpty(), 'Commissions has no allocation columns');
        System.assertEquals(22, table.rows.size(), 'Commissions has 19 fee types plus Reserve, Dealer Cost and Retail Cost');
        System.assertEquals('Admin Fee', table.rows[0].label, 'Admin Fee comes first');
        System.assertEquals('Retail Cost', table.rows[21].label, 'Retail Cost comes last');
        for (ContractSummaryTableController.SummaryRow row : table.rows) {
            System.assertNotEquals('Admin Cancel Fee', row.label, 'Admin Cancel Fee has no contract fields, so it is not in Commissions');
        }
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
        ContractSummaryTableController.SummaryTable table = ContractSummaryTableController.getTableConfig('Funding');
        System.assertEquals(new List<String>{ 'Funding', 'ROP', 'Net Funded', 'Receivable' }, table.columns, 'Funding columns');
        System.assertEquals('P', table.allocationColumns.get('Funding'), 'Funding column = funding (P) allocations');
        System.assertEquals('R', table.allocationColumns.get('ROP'), 'ROP column = ROP (R) allocations');

        Map<String, ContractSummaryTableController.SummaryRow> rows = rowsByLabel('Funding');
        System.assertEquals(21, rows.size(), '19 fee types plus Reserve, plus Admin Cancel Fee (allocations only)');
        System.assert(rows.containsKey('Admin Cancel Fee'), 'Admin Cancel Fee row is shown for its Funding and ROP totals');
        System.assert(rows.get('Admin Cancel Fee').fields.isEmpty(), 'Admin Cancel Fee has no Net Funded or Receivable field');
        System.assertEquals('Admin Fee', table.rows[0].label, 'Admin Fee first');
        System.assertEquals('Admin Cancel Fee', table.rows[1].label, 'Admin Cancel Fee right after Admin Fee');
        System.assert(!rows.containsKey('MBI Seller Commission'), 'No MBI Seller Commission row');
        System.assert(!rows.containsKey('Dealer Cost'), 'No funding fields for Dealer Cost');
        System.assert(!rows.containsKey('Retail Cost'), 'No funding fields for Retail Cost');
        System.assertEquals('Funded_Reserve__c', rows.get('Reserve').fields.get('Net Funded'), 'Reserve net funded');
        System.assertEquals('Reserve_Recievable__c', rows.get('Reserve').fields.get('Receivable'), 'Reserve receivable');
        System.assert(!rows.get('Reserve').fields.containsKey('Funding'), 'Allocation columns carry no contract field');
    }

    @isTest
    static void allocationTotalsAreSummedByDescriptorAndType() {
        // Sold_Contract_Validation needs a phone or email on the customer and Sale_Date__c
        // on a new contract; TestDataFactory leaves both blank, so they are set here.
        Account acc = TestDataFactory.createAccount(false);
        acc.Phone = '5555550100';
        insert acc;
        InsurancePolicy contract = TestDataFactory.createInsurancePolicy(false, acc.Id);
        contract.Sale_Date__c = Date.today();
        insert contract;
        insert new List<Allocation__c>{
            new Allocation__c(Contract__c = contract.Id, Descriptor__c = 'Admin Fee', Payment_Return__c = 'P', Allocation_Amount__c = 300),
            new Allocation__c(Contract__c = contract.Id, Descriptor__c = 'Admin Fee', Payment_Return__c = 'P', Allocation_Amount__c = 200.42),
            new Allocation__c(Contract__c = contract.Id, Descriptor__c = 'Admin Fee', Payment_Return__c = 'R', Allocation_Amount__c = -230.42),
            new Allocation__c(Contract__c = contract.Id, Descriptor__c = 'Reserve', Payment_Return__c = 'P', Allocation_Amount__c = 971.18),
            // Not counted: no Payment/Return, or no Descriptor
            new Allocation__c(Contract__c = contract.Id, Descriptor__c = 'Reserve', Allocation_Amount__c = 999),
            new Allocation__c(Contract__c = contract.Id, Payment_Return__c = 'P', Allocation_Amount__c = 999)
        };

        Test.startTest();
        ContractSummaryTableController.AllocationTotals result = ContractSummaryTableController.getAllocationTotals(contract.Id);
        Test.stopTest();

        System.assert(result.accessible, 'Admin can read allocations');
        System.assertEquals(500.42, result.totals.get('Admin Fee').get('P'), 'Admin Fee funding');
        System.assertEquals(-230.42, result.totals.get('Admin Fee').get('R'), 'Admin Fee ROP');
        System.assertEquals(971.18, result.totals.get('Reserve').get('P'), 'Reserve funding, rows without P/R left out');
        System.assert(!result.totals.get('Reserve').containsKey('R'), 'No Reserve ROP');
        System.assertEquals(2, result.totals.size(), 'Only rows with a Descriptor are counted');
    }

    @isTest
    static void allocationTotalsForBlankContract() {
        ContractSummaryTableController.AllocationTotals result = ContractSummaryTableController.getAllocationTotals(null);
        System.assert(result.accessible, 'Nothing to read');
        System.assert(result.totals.isEmpty(), 'No totals without a contract');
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
        System.assertEquals(23, Contract_Summary_Field__mdt.getAll().size(), '22 fee and commission types plus Admin Cancel Fee');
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