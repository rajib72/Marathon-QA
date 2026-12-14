/**
 * MIB-130: returns the layout of the contract summary tables from custom metadata
 * Contract_Summary_Field__mdt (one record per fee or commission type, with the
 * contract field for each column), for the LWC contractFinancialSummaryTable.
 *
 * The contract field amounts are read by the component through Lightning Data
 * Service, so field-level security applies to every value. The Funding table's
 * Funding and ROP columns are totals of the contract's Allocation__c records
 * (P = funding, R = ROP) by Descriptor__c, read in user mode by getAllocationTotals.
 */
public with sharing class ContractSummaryTableController {

    // Columns per table, in display order
    @TestVisible
    private static final Map<String, List<String>> COLUMNS = new Map<String, List<String>>{
        'Commissions' => new List<String>{ 'Written', 'Cancel', 'Net', 'Earned', 'Unearned' },
        'Funding' => new List<String>{ 'Funding', 'ROP', 'Net Funded', 'Receivable' }
    };

    // Columns filled from allocation totals (not contract fields): column -> Payment_Return__c value
    @TestVisible
    private static final Map<String, String> ALLOCATION_COLUMNS = new Map<String, String>{
        'Funding' => 'P',
        'ROP' => 'R'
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
        // Columns whose values come from getAllocationTotals (column -> P or R)
        @AuraEnabled public Map<String, String> allocationColumns = new Map<String, String>();
        @AuraEnabled public List<SummaryRow> rows = new List<SummaryRow>();
    }

    public class SummaryRow {
        @AuraEnabled public String label;
        @AuraEnabled public Decimal rowOrder;
        // column name -> contract field API name (a column with no field is left out)
        @AuraEnabled public Map<String, String> fields = new Map<String, String>();
    }

    public class AllocationTotals {
        // false when the user can't read Allocation__c or its fields; the columns then show blank
        @AuraEnabled public Boolean accessible = true;
        // Descriptor__c (matches the row label) -> P or R -> total Allocation_Amount__c
        @AuraEnabled public Map<String, Map<String, Decimal>> totals = new Map<String, Map<String, Decimal>>();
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
                if (!COLUMN_FIELDS.containsKey(column)) {
                    continue; // allocation column, filled by getAllocationTotals
                }
                String apiName = (String) rowConfig.get(COLUMN_FIELDS.get(column));
                if (String.isNotBlank(apiName) && contractFields.containsKey(apiName.trim().toLowerCase())) {
                    row.fields.put(column, apiName.trim());
                }
            }
            // A type is in this table when at least one of its field columns is filled, or when
            // it is marked Show In Funding Table and this table has allocation columns
            // (for example Admin Cancel Fee: Funding and ROP totals only)
            Boolean allocationOnlyRow = rowConfig.Show_In_Funding_Table__c && hasAllocationColumns(tableName);
            if (!row.fields.isEmpty() || allocationOnlyRow) {
                rows.add(row);
            }
        }

        SummaryTable table = new SummaryTable();
        table.name = tableName;
        table.columns.addAll(COLUMNS.get(tableName));
        for (String column : table.columns) {
            if (ALLOCATION_COLUMNS.containsKey(column)) {
                table.allocationColumns.put(column, ALLOCATION_COLUMNS.get(column));
            }
        }
        table.rows = sortRows(rows);
        return table;
    }

    /**
     * Totals of the contract's funding (P) and ROP (R) allocations by Descriptor__c.
     * Runs in user mode, so sharing and field-level security apply. Not cacheable,
     * so a page refresh shows allocations created since the last view.
     */
    @AuraEnabled
    public static AllocationTotals getAllocationTotals(Id contractId) {
        AllocationTotals result = new AllocationTotals();
        if (contractId == null) {
            return result;
        }
        List<String> paymentReturn = ALLOCATION_COLUMNS.values();
        try {
            for (AggregateResult ar : [
                SELECT Descriptor__c descriptor, Payment_Return__c pr, SUM(Allocation_Amount__c) amount
                FROM Allocation__c
                WHERE Contract__c = :contractId
                    AND Payment_Return__c IN :paymentReturn
                    AND Descriptor__c != null
                WITH USER_MODE
                GROUP BY Descriptor__c, Payment_Return__c
            ]) {
                String descriptor = (String) ar.get('descriptor');
                if (!result.totals.containsKey(descriptor)) {
                    result.totals.put(descriptor, new Map<String, Decimal>());
                }
                result.totals.get(descriptor).put((String) ar.get('pr'), (Decimal) ar.get('amount'));
            }
        } catch (System.QueryException e) {
            // No access to Allocation__c or one of its fields: show the columns blank
            result.accessible = false;
            result.totals.clear();
        }
        return result;
    }

    private static Boolean hasAllocationColumns(String tableName) {
        for (String column : COLUMNS.get(tableName)) {
            if (ALLOCATION_COLUMNS.containsKey(column)) {
                return true;
            }
        }
        return false;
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