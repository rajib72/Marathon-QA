/**
 * MIB-100 Program Setup wizard: what the programs use today.
 *
 * Reads the current version (switched on, started, not ended, highest rank) of a lookup matrix such as
 * Dealer_Code_Lookup or State_Set_Guide, and returns its rows (inputs and outputs in one map).
 * sourceFor() gives, for a product and coverage level, the sets the program is routed by: RateSet,
 * OptionSets, SurchargeSets, StateSet, ClassGuide.
 */
public with sharing class ProgramSetupSourceService {
    public class SourceException extends Exception {}

    public static final String LOOKUP_MATRIX = 'Dealer_Code_Lookup';
    public static final String STATE_MATRIX = 'State_Set_Guide';

    /** Test hooks: rows per matrix (Dealer_Code_Lookup rows can also be set through testRows). */
    @TestVisible private static List<Map<String, Object>> testRows;
    @TestVisible private static Map<String, List<Map<String, Object>>> testMatrixRows;
    private static Map<String, List<Map<String, Object>>> cache = new Map<String, List<Map<String, Object>>>();

    /** The source program's values for one coverage level. Fails when the product and level aren't found or are ambiguous. */
    public static Map<String, String> sourceFor(String product, String coverageLevel) {
        Map<String, Map<String, String>> distinct = new Map<String, Map<String, String>>();
        for (Map<String, Object> row : currentRows(LOOKUP_MATRIX)) {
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

    /** The rows of the matrix's current version, inputs and outputs merged (column API name => value). */
    public static List<Map<String, Object>> currentRows(String matrixDeveloperName) {
        if (matrixDeveloperName == LOOKUP_MATRIX && testRows != null) {
            return testRows;
        }
        if (testMatrixRows != null) {
            List<Map<String, Object>> rows = testMatrixRows.get(matrixDeveloperName);
            return rows == null ? new List<Map<String, Object>>() : rows;
        }
        if (cache.containsKey(matrixDeveloperName)) {
            return cache.get(matrixDeveloperName);
        }
        List<DecisionMatrixDefinition> defs = [SELECT Id FROM DecisionMatrixDefinition
                                               WHERE DeveloperName = :matrixDeveloperName LIMIT 1];
        if (defs.isEmpty()) {
            throw new SourceException('Matrix not found: ' + matrixDeveloperName + '.');
        }
        Datetime now = System.now();
        List<CalculationMatrixVersion> current = [
            SELECT Id FROM CalculationMatrixVersion
            WHERE CalculationMatrix.DecisionMatrixDefinitionId = :defs[0].Id AND IsEnabled = true
              AND StartDateTime <= :now AND (EndDateTime = null OR EndDateTime > :now)
            ORDER BY Rank DESC NULLS FIRST, VersionNumber DESC LIMIT 1]; // an unranked active version wins, as in lookups
        if (current.isEmpty()) {
            throw new SourceException('No current version of ' + matrixDeveloperName + '.');
        }
        List<Map<String, Object>> rows = mergeRows([SELECT InputData, OutputData FROM CalculationMatrixRow
                                                WHERE CalculationMatrixVersionId = :current[0].Id]);
        cache.put(matrixDeveloperName, rows);
        return rows;
    }

    /** Each row's inputs and outputs in one map (column API name => value). */
    @TestVisible
    private static List<Map<String, Object>> mergeRows(List<CalculationMatrixRow> matrixRows) {
        List<Map<String, Object>> rows = new List<Map<String, Object>>();
        for (CalculationMatrixRow r : matrixRows) {
            Map<String, Object> row = new Map<String, Object>();
            if (r.InputData != null) {
                row.putAll((Map<String, Object>) JSON.deserializeUntyped(r.InputData));
            }
            if (r.OutputData != null) {
                row.putAll((Map<String, Object>) JSON.deserializeUntyped(r.OutputData));
            }
            rows.add(row);
        }
        return rows;
    }
}