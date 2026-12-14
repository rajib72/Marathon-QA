/**
 * MIB-100 Program Setup wizard: decision matrices.
 *
 * What the spike proved in MAC QA (dev/mib-100-program-setup-spike.md) and this class follows:
 * - A matrix's structure is metadata (DecisionMatrixDefinition + DecisionMatrixDefinitionVersion);
 *   its rows are records loaded per version through the Connect API.
 * - New versions are created as Draft with a start date, filled, then switched on.
 * - Version API names are unique across the whole org.
 * - Where two active versions cover the same date, the higher Rank wins, so a new version gets
 *   the matrix's highest active rank + 1 and the current version stays as it is.
 * - An active version with NO rank beats every ranked one (MAC QA, 2026-12-10: V1 without a rank
 *   kept winning over V2 rank 1 and V3 rank 2 until V1 got rank 0). So when a new version is switched
 *   on, active versions without a rank get a rank below the ranked ones.
 * - An enabled version can't be updated by record update (INVALID_INPUT, MAC QA 2026-12-10), so such a
 *   version is switched off, ranked and switched on again. All in one transaction: lookups never see it off.
 *
 * Callouts (create, load) and record updates (activate) must run in separate transactions.
 */
public with sharing class ProgramSetupMatrixService {
    public class MatrixException extends Exception {}

    public static final Integer ROWS_PER_CALL = 200;

    /** A version as defined in metadata (DecisionMatrixDefinitionVersion). */
    public class DefinitionVersion {
        public String apiName;
        public Integer versionNumber;
        public String status;

        public DefinitionVersion(String apiName, Integer versionNumber, String status) {
            this.apiName = apiName;
            this.versionNumber = versionNumber;
            this.status = status;
        }
    }

    /** A version as a record (CalculationMatrixVersion): what rating and row loads use. */
    public class MatrixVersion {
        public Id id;
        public Id matrixId;
        public String apiName;
        public Integer rank;
        public Boolean active;
        public String loadStatus;

        public MatrixVersion(Id id, Id matrixId, String apiName, Integer rank, Boolean active, String loadStatus) {
            this.id = id;
            this.matrixId = matrixId;
            this.apiName = apiName;
            this.rank = rank;
            this.active = active == true;
            this.loadStatus = loadStatus;
        }
    }

    // Test hooks: lists the service would otherwise query from the org.
    @TestVisible private static Map<String, List<DefinitionVersion>> testDefinitionVersions;
    @TestVisible private static Map<String, List<MatrixVersion>> testCalcVersions;
    @TestVisible private static Set<String> testTakenVersionNames;
    @TestVisible private static List<CalculationMatrixVersion> testUpdates;
    @TestVisible private static Map<String, Set<String>> testColumns;
    @TestVisible private static Map<String, Integer> testRowCounts;

    // ------------------------------------------------------------------ structure (callouts)

    /**
     * Copies sourceMatrix's columns into a new matrix newMatrix (skipped if it already exists), and
     * creates its first Draft version starting at start. Returns the new version's API name.
     */
    public static String cloneMatrix(String sourceMatrix, String newMatrix, Datetime start) {
        String def = ProgramSetupApi.readMetadata('DecisionMatrixDefinition', sourceMatrix);
        if (def == null) {
            throw new MatrixException('Source matrix not found: ' + sourceMatrix);
        }
        if (ProgramSetupApi.readMetadata('DecisionMatrixDefinition', newMatrix) == null) {
            ProgramSetupApi.createMetadata('DecisionMatrixDefinition', renameDefinition(def, newMatrix));
        }
        return createVersion(newMatrix, latestVersionName(sourceMatrix), start, 1);
    }

    /** Adds a Draft version to an existing matrix, starting at start. Returns its API name. */
    public static String addVersion(String matrix, Datetime start) {
        Integer next = 1;
        for (DefinitionVersion v : definitionVersions(matrix)) {
            next = Math.max(next, v.versionNumber + 1);
        }
        return createVersion(matrix, latestVersionName(matrix), start, next);
    }

    private static String createVersion(String matrix, String sourceVersion, Datetime start, Integer versionNumber) {
        String apiName = uniqueVersionName(matrix + '_V' + versionNumber);
        String src = ProgramSetupApi.readMetadata('DecisionMatrixDefinitionVersion', sourceVersion);
        if (src == null) {
            throw new MatrixException('Source version not found: ' + sourceVersion);
        }
        ProgramSetupApi.createMetadata('DecisionMatrixDefinitionVersion',
            versionXml(src, apiName, matrix, start, versionNumber));
        return apiName;
    }

    @TestVisible
    private static String renameDefinition(String definitionXml, String newMatrix) {
        String xml = ProgramSetupApi.removeAll(definitionXml, 'versions');
        xml = ProgramSetupApi.setFirst(xml, 'fullName', newMatrix);
        return ProgramSetupApi.setFirst(xml, 'label', newMatrix);
    }

    @TestVisible
    private static String versionXml(String sourceXml, String apiName, String matrix, Datetime start, Integer versionNumber) {
        if (!sourceXml.contains('<startDate>')) {
            throw new MatrixException('The source version has no start date, so it can\'t be copied: ' + apiName);
        }
        String xml = ProgramSetupApi.setFirst(sourceXml, 'fullName', apiName);
        xml = ProgramSetupApi.setAll(xml, 'decisionMatrixDefinition', matrix);
        xml = ProgramSetupApi.setFirst(xml, 'label', apiName);
        xml = ProgramSetupApi.setAll(xml, 'status', 'Draft');
        xml = ProgramSetupApi.setAll(xml, 'startDate', ProgramSetupApi.isoGmt(start));
        xml = ProgramSetupApi.removeAll(xml, 'endDate');
        xml = ProgramSetupApi.removeAll(xml, 'rank');
        return ProgramSetupApi.setAll(xml, 'versionNumber', String.valueOf(versionNumber));
    }

    /** wanted, or wanted_2, wanted_3 ... if the name is taken anywhere in the org. */
    @TestVisible
    private static String uniqueVersionName(String wanted) {
        Set<String> taken = takenVersionNames(wanted);
        if (!taken.contains(wanted)) {
            return wanted;
        }
        for (Integer i = 2; i < 100; i++) {
            if (!taken.contains(wanted + '_' + i)) {
                return wanted + '_' + i;
            }
        }
        throw new MatrixException('No free version name for ' + wanted);
    }

    private static Set<String> takenVersionNames(String prefix) {
        if (testTakenVersionNames != null) {
            return testTakenVersionNames;
        }
        Set<String> taken = new Set<String>();
        String pattern = prefix + '%';
        for (DecisionMatrixDefinitionVersion v : [SELECT DeveloperName FROM DecisionMatrixDefinitionVersion
                                                  WHERE DeveloperName LIKE :pattern]) {
            taken.add(v.DeveloperName);
        }
        return taken;
    }

    /** The active version with the highest number, or the highest version if none is active. */
    @TestVisible
    private static String latestVersionName(String matrix) {
        DefinitionVersion best;
        DefinitionVersion bestActive;
        for (DefinitionVersion v : definitionVersions(matrix)) {
            if (best == null || v.versionNumber > best.versionNumber) {
                best = v;
            }
            if (v.status == 'Active' && (bestActive == null || v.versionNumber > bestActive.versionNumber)) {
                bestActive = v;
            }
        }
        DefinitionVersion pick = bestActive != null ? bestActive : best;
        if (pick == null) {
            throw new MatrixException('Matrix has no versions: ' + matrix);
        }
        return pick.apiName;
    }

    // ------------------------------------------------------------------ rows (callouts)

    /** Loads a CSV file (header = column API names) into an inactive version. Runs in the background. */
    public static void loadRowsFromFile(String matrix, String versionApiName, Id contentVersionId) {
        MatrixVersion v = inactiveVersion(matrix, versionApiName);
        ProgramSetupApi.postJson(rowsPath(v), new Map<String, Object>{ 'fileId' => contentVersionId });
    }

    /** Loads rows (column API name => value) into an inactive version, in chunks. */
    public static void loadRows(String matrix, String versionApiName, List<Map<String, Object>> rows) {
        MatrixVersion v = inactiveVersion(matrix, versionApiName);
        List<Object> chunk = new List<Object>();
        for (Map<String, Object> r : rows) {
            chunk.add(new Map<String, Object>{ 'rowData' => r });
            if (chunk.size() == ROWS_PER_CALL) {
                ProgramSetupApi.postJson(rowsPath(v), new Map<String, Object>{ 'rows' => chunk });
                chunk = new List<Object>();
            }
        }
        if (!chunk.isEmpty()) {
            ProgramSetupApi.postJson(rowsPath(v), new Map<String, Object>{ 'rows' => chunk });
        }
    }

    private static String rowsPath(MatrixVersion v) {
        return '/connect/omnistudio/decision-matrices/' + v.matrixId + '/versions/' + v.id + '/rows';
    }

    private static MatrixVersion inactiveVersion(String matrix, String versionApiName) {
        MatrixVersion v = findVersion(matrix, versionApiName);
        if (v.active) {
            throw new MatrixException('Rows can only be loaded into an inactive version: ' + versionApiName);
        }
        return v;
    }

    /** Column API names in the CSV header that the matrix doesn't have, and the matrix's columns the header lacks. */
    public static Map<String, Set<String>> compareHeader(Set<String> matrixColumns, String csvHeaderLine) {
        Set<String> header = new Set<String>();
        for (String c : csvHeaderLine.split(',')) {
            header.add(c.trim().removeStart('"').removeEnd('"').trim());
        }
        Set<String> unknown = new Set<String>(header);
        unknown.removeAll(matrixColumns);
        Set<String> missing = new Set<String>(matrixColumns);
        missing.removeAll(header);
        return new Map<String, Set<String>>{ 'unknown' => unknown, 'missing' => missing };
    }

    // ------------------------------------------------------------------ activation (record updates)

    /**
     * Switches a version on with Rank = highest active rank + 1. Returns the rank.
     * Active versions without a rank first get one below the ranked versions (lowest version first),
     * because an unranked active version would otherwise keep winning.
     */
    public static Integer activate(String matrix, String versionApiName) {
        MatrixVersion target;
        Integer maxRank = 0;
        Integer minRank;
        Set<Integer> taken = new Set<Integer>();
        List<MatrixVersion> unranked = new List<MatrixVersion>();
        for (MatrixVersion v : calcVersions(matrix)) {
            if (v.rank != null) {
                taken.add(v.rank);
            }
            if (v.apiName == versionApiName) {
                target = v;
            } else if (v.active && v.rank != null) {
                maxRank = Math.max(maxRank, v.rank);
                minRank = minRank == null ? v.rank : Math.min(minRank, v.rank);
            } else if (v.active) {
                unranked.add(v);
            }
        }
        if (target == null) {
            throw new MatrixException('Version not found: ' + versionApiName);
        }
        if (target.active) {
            return target.rank;
        }
        List<CalculationMatrixVersion> changes = new List<CalculationMatrixVersion>();

        // 1. Unranked active versions get free ranks below the ranked ones (or 1, 2, ... if none are ranked).
        if (!unranked.isEmpty()) {
            List<Integer> free = new List<Integer>();
            if (minRank == null) {
                Integer r = 1;
                while (free.size() < unranked.size()) {
                    if (!taken.contains(r)) {
                        free.add(r);
                    }
                    r++;
                }
            } else {
                List<Integer> below = new List<Integer>(); // highest first
                for (Integer r = minRank - 1; r >= 0 && below.size() < unranked.size(); r--) {
                    if (!taken.contains(r)) {
                        below.add(r);
                    }
                }
                for (Integer i = below.size() - 1; i >= 0; i--) {
                    free.add(below[i]); // lowest first, for the lowest version
                }
                if (free.size() < unranked.size()) {
                    List<String> names = new List<String>();
                    for (MatrixVersion v : unranked) {
                        names.add(v.apiName);
                    }
                    throw new MatrixException('These active versions of ' + matrix + ' have no rank: ' + String.join(names, ', ')
                        + '. Give each a rank below ' + minRank + ' (Setup > Decision Matrices), then run the step again.');
                }
            }
            for (Integer i = 0; i < unranked.size(); i++) {
                unranked[i].rank = free[i];
                taken.add(free[i]);
                maxRank = Math.max(maxRank, free[i]);
            }
        }

        // 2. The new version: highest active rank + 1 (skipping ranks an inactive version holds), then switch on.
        //    Done first, so the matrix keeps an active version while the old ones are switched off and on.
        Integer rank = maxRank + 1;
        while (taken.contains(rank)) {
            rank++;
        }
        changes.add(new CalculationMatrixVersion(Id = target.id, Rank = rank));
        changes.add(new CalculationMatrixVersion(Id = target.id, IsEnabled = true));

        // 3. Each unranked active version: off, rank, on (an enabled version can't be updated).
        for (MatrixVersion v : unranked) {
            changes.add(new CalculationMatrixVersion(Id = v.id, IsEnabled = false));
            changes.add(new CalculationMatrixVersion(Id = v.id, Rank = v.rank));
            changes.add(new CalculationMatrixVersion(Id = v.id, IsEnabled = true));
        }
        if (testUpdates != null) {
            testUpdates.addAll(changes);
        } else {
            // One at a time, in order: the same record appears several times, and ranks must be free when set.
            // The runner rolls the whole step back if any of these fails.
            for (CalculationMatrixVersion c : changes) {
                update c;
            }
        }
        return rank;
    }

    // ------------------------------------------------------------------ queries

    public static MatrixVersion findVersion(String matrix, String versionApiName) {
        for (MatrixVersion v : calcVersions(matrix)) {
            if (v.apiName == versionApiName) {
                return v;
            }
        }
        throw new MatrixException('Version not found: ' + versionApiName);
    }

    public static List<DefinitionVersion> definitionVersions(String matrix) {
        if (testDefinitionVersions != null) {
            List<DefinitionVersion> l = testDefinitionVersions.get(matrix);
            return l == null ? new List<DefinitionVersion>() : l;
        }
        List<DefinitionVersion> out = new List<DefinitionVersion>();
        for (DecisionMatrixDefinitionVersion v : [SELECT DeveloperName, VersionNumber, Status FROM DecisionMatrixDefinitionVersion
                                                  WHERE DecisionMatrixDefinition.DeveloperName = :matrix ORDER BY VersionNumber]) {
            out.add(new DefinitionVersion(v.DeveloperName, Integer.valueOf(v.VersionNumber), v.Status));
        }
        return out;
    }

    public static List<MatrixVersion> calcVersions(String matrix) {
        if (testCalcVersions != null) {
            List<MatrixVersion> l = testCalcVersions.get(matrix);
            return l == null ? new List<MatrixVersion>() : l;
        }
        List<MatrixVersion> out = new List<MatrixVersion>();
        List<DecisionMatrixDefinition> defs = [SELECT Id FROM DecisionMatrixDefinition WHERE DeveloperName = :matrix LIMIT 1];
        if (defs.isEmpty()) {
            return out;
        }
        for (CalculationMatrixVersion v : [SELECT Id, ApiName, CalculationMatrixId, Rank, IsEnabled, LoadProcessStatus
                                           FROM CalculationMatrixVersion
                                           WHERE CalculationMatrix.DecisionMatrixDefinitionId = :defs[0].Id
                                           ORDER BY VersionNumber]) {
            out.add(new MatrixVersion(v.Id, v.CalculationMatrixId, v.ApiName,
                v.Rank == null ? null : Integer.valueOf(v.Rank), v.IsEnabled, v.LoadProcessStatus));
        }
        return out;
    }
    /** True when a matrix with this API name exists. */
    public static Boolean exists(String matrix) {
        if (testDefinitionVersions != null) {
            return testDefinitionVersions.containsKey(matrix);
        }
        return ![SELECT Id FROM DecisionMatrixDefinition WHERE DeveloperName = :matrix LIMIT 1].isEmpty();
    }

    /** The matrix's column API names (CalculationMatrixColumn records). */
    public static Set<String> columnNames(String matrix) {
        if (testColumns != null) {
            Set<String> c = testColumns.get(matrix);
            return c == null ? new Set<String>() : c;
        }
        Set<String> out = new Set<String>();
        List<DecisionMatrixDefinition> defs = [SELECT Id FROM DecisionMatrixDefinition WHERE DeveloperName = :matrix LIMIT 1];
        if (defs.isEmpty()) {
            return out;
        }
        for (CalculationMatrixColumn c : [SELECT Name FROM CalculationMatrixColumn
                                          WHERE CalculationMatrix.DecisionMatrixDefinitionId = :defs[0].Id]) {
            out.add(c.Name);
        }
        return out;
    }

    /** Rows loaded into a version so far. */
    public static Integer rowCount(Id versionId) {
        if (testRowCounts != null) {
            Integer n = testRowCounts.get(String.valueOf(versionId));
            return n == null ? 0 : n;
        }
        return [SELECT COUNT() FROM CalculationMatrixRow WHERE CalculationMatrixVersionId = :versionId];
    }
}