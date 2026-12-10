/**
 * MIB-130: returns the layout of the contract summary tables from custom metadata
 * Contract_Summary_Field__mdt (one record per fee or commission type, with the
 * contract field for each column), for the LWC contractFinancialSummaryTable.
 *
 * Only the layout comes from Apex. The amounts are read by the component through
 * Lightning Data Service, so field-level security applies to every value.
 */
public with sharing class ContractSummaryTableController {

    // Columns per table, in display order
    @TestVisible
    private static final Map<String, List<String>> COLUMNS = new Map<String, List<String>>{
        'Commissions' => new List<String>{ 'Written', 'Cancel', 'Net', 'Earned', 'Unearned' },
        'Funding' => new List<String>{ 'Net Funded', 'Receivable' }
    };

    // Column -> custom metadata field holding the contract field API name
    private static final Map<String, Schema.SObjectField> COLUMN_FIELDS = new Map<String, Schema.SObjectField>{
        'Written' => Contract_Summary_Field__mdt.Written_Field__c,
        'Cancel' => Contract_Summary_Field__mdt.Cancel_Field__c,
        'Net' => Contract_Summary_Field__mdt.Net_Field__c,
        'Earned' => Contract_Summary_Field__mdt.Earned_Field__c,
        'Unearned' => Contract_Summary_Field__mdt.Unearned_Field__c,
        'Net Funded' => Contract_Summary_Field__mdt.Net_Funded_Field__c,
        'Receivable' => Contract_Summary_Field__mdt.Receivable_Field__c
    };

    public class SummaryTable {
        @AuraEnabled public String name;
        @AuraEnabled public List<String> columns = new List<String>();
        @AuraEnabled public List<SummaryRow> rows = new List<SummaryRow>();
    }

    public class SummaryRow {
        @AuraEnabled public String label;
        @AuraEnabled public Decimal rowOrder;
        // column name -> contract field API name (a column with no field is left out)
        @AuraEnabled public Map<String, String> fields = new Map<String, String>();
    }

    /**
     * @param tableName Commissions or Funding
     * @return the table's columns and its rows in order; fields that don't exist
     *         on the contract are skipped, so a bad metadata record can't break the page
     */
    @AuraEnabled(cacheable=true)
    public static SummaryTable getTableConfig(String tableName) {
        if (String.isBlank(tableName) || !COLUMNS.containsKey(tableName)) {
            throw new AuraHandledException('Unknown summary table: ' + tableName);
        }

        Map<String, Schema.SObjectField> contractFields = Schema.SObjectType.InsurancePolicy.fields.getMap();
        List<SummaryRow> rows = new List<SummaryRow>();

        for (Contract_Summary_Field__mdt rowConfig : Contract_Summary_Field__mdt.getAll().values()) {
            SummaryRow row = new SummaryRow();
            row.label = rowConfig.MasterLabel;
            row.rowOrder = rowConfig.Row_Order__c;
            for (String column : COLUMNS.get(tableName)) {
                String apiName = (String) rowConfig.get(COLUMN_FIELDS.get(column));
                if (String.isNotBlank(apiName) && contractFields.containsKey(apiName.trim().toLowerCase())) {
                    row.fields.put(column, apiName.trim());
                }
            }
            // A type is in this table only when at least one of its columns is filled
            if (!row.fields.isEmpty()) {
                rows.add(row);
            }
        }

        SummaryTable table = new SummaryTable();
        table.name = tableName;
        table.columns.addAll(COLUMNS.get(tableName));
        table.rows = sortRows(rows);
        return table;
    }

    private static List<SummaryRow> sortRows(List<SummaryRow> rows) {
        List<RowSorter> sorters = new List<RowSorter>();
        for (SummaryRow row : rows) {
            sorters.add(new RowSorter(row));
        }
        sorters.sort();
        List<SummaryRow> sorted = new List<SummaryRow>();
        for (RowSorter sorter : sorters) {
            sorted.add(sorter.row);
        }
        return sorted;
    }

    private class RowSorter implements Comparable {
        SummaryRow row;
        RowSorter(SummaryRow row) {
            this.row = row;
        }
        public Integer compareTo(Object other) {
            SummaryRow that = ((RowSorter) other).row;
            Decimal a = row.rowOrder == null ? 9999 : row.rowOrder;
            Decimal b = that.rowOrder == null ? 9999 : that.rowOrder;
            if (a != b) {
                return a < b ? -1 : 1;
            }
            return row.label.compareTo(that.label);
        }
    }
}