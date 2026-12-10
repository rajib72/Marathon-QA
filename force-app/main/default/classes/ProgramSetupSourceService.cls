/**
 * MIB-100 Program Setup wizard: what the source program uses today.
 *
 * Reads the current Dealer_Code_Lookup version (switched on, started, not ended, highest rank) and
 * returns, for a product and coverage level, the sets the program is routed by: RateSet, OptionSets,
 * SurchargeSets, StateSet, ClassGuide, ClientAllocationTables.
 */
public with sharing class ProgramSetupSourceService {
    public class SourceException extends Exception {}

    public static final String LOOKUP_MATRIX = 'Dealer_Code_Lookup';

    /** Test hook: the lookup's output rows (OutputData as maps). */
    @TestVisible private static List<Map<String, Object>> testRows;
    private static List<Map<String, Object>> cache;

    /** The source program's values for one coverage level. Fails when the product and level aren't found or are ambiguous. */
    public static Map<String, String> sourceFor(String product, String coverageLevel) {
        Map<String, Map<String, String>> distinct = new Map<String, Map<String, String>>();
        for (Map<String, Object> row : rows()) {
            if (String.valueOf(row.get('Product')) == product && String.valueOf(row.get('CoverageLevel')) == coverageLevel) {
                Map<String, String> v = new Map<String, String>();
                for (String k : new List<String>{ 'RateSet', 'OptionSets', 'SurchargeSets', 'StateSet', 'ClassGuide' }) {
                    v.put(k, row.get(k) == null ? null : String.valueOf(row.get(k)));
                }
                distinct.put(v.get('RateSet') + '|' + v.get('OptionSets') + '|' + v.get('SurchargeSets'), v);
            }
        }
        if (distinct.isEmpty()) {
            throw new SourceException('No dealer program in ' + LOOKUP_MATRIX + ' for product "' + product
                + '" and coverage level "' + coverageLevel + '".');
        }
        if (distinct.size() > 1) {
            throw new SourceException('Product "' + product + '" and coverage level "' + coverageLevel
                + '" use more than one rate, option or surcharge set in ' + LOOKUP_MATRIX + ' (' + String.join(new List<String>(distinct.keySet()), '; ')
                + '). Fill in the matrix fields on the coverage to choose.');
        }
        return distinct.values()[0];
    }

    private static List<Map<String, Object>> rows() {
        if (testRows != null) {
            return testRows;
        }
        if (cache != null) {
            return cache;
        }
        Datetime now = System.now();
        List<CalculationMatrixVersion> current = [
            SELECT Id FROM CalculationMatrixVersion
            WHERE CalculationMatrix.Name = :LOOKUP_MATRIX AND IsEnabled = true
              AND StartDateTime <= :now AND (EndDateTime = null OR EndDateTime > :now)
            ORDER BY Rank DESC NULLS LAST, VersionNumber DESC LIMIT 1];
        if (current.isEmpty()) {
            throw new SourceException('No current version of ' + LOOKUP_MATRIX + '.');
        }
        cache = new List<Map<String, Object>>();
        for (CalculationMatrixRow r : [SELECT OutputData FROM CalculationMatrixRow WHERE CalculationMatrixVersionId = :current[0].Id]) {
            if (r.OutputData != null) {
                cache.add((Map<String, Object>) JSON.deserializeUntyped(r.OutputData));
            }
        }
        return cache;
    }
}