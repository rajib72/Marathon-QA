/**
 * MIB-100 Program Setup wizard, step "Matrices": the rate, option and surcharge matrices of each
 * coverage level.
 *
 * Phase 0 plans and checks everything before changing anything: finds the source program's matrix in
 * Rate_Sets / Options_Sets / Surcharge_Sets, works out the target matrix, and checks each uploaded CSV's
 * header against the matrix columns. Then, per matrix with a file: one job creates the version (a clone
 * for a new matrix, a new version for an existing one) and the next job loads the CSV. The last phase
 * waits for the loads to finish, switches the new versions on (rank = highest + 1) and saves the matrix
 * names on the coverages. Home contracts have no surcharge matrix.
 */
public with sharing class ProgramSetupMatricesStep extends ProgramSetupStep {
    public static final Integer MAX_POLLS = 30;

    /** Kind => expression set, coverage matrix field, coverage file field, setup set field, lookup column. */
    public static final Map<String, List<String>> KINDS = new Map<String, List<String>>{
        'Rate' => new List<String>{ 'Rate_Sets', 'Rate_Matrix__c', 'Rate_File__c', 'Rate_Set__c', 'RateSet' },
        'Option' => new List<String>{ 'Options_Sets', 'Option_Matrix__c', 'Option_File__c', 'Option_Set__c', 'OptionSets' },
        'Surcharge' => new List<String>{ 'Surcharge_Sets', 'Surcharge_Matrix__c', 'Surcharge_File__c', 'Surcharge_Set__c', 'SurchargeSets' }
    };

    /**
     * True when a New Matrix Versions (Partial) setup leaves this kind alone because it isn't in Matrix Types.
     * Setups saved before Matrix Types existed (field empty) skip nothing here.
     */
    public static Boolean kindNotChosen(Program_Setup__c setup, String kind) {
        if (setup.Setup_Type__c != 'Partial') {
            return false;
        }
        Map<String, Object> fields = setup.getPopulatedFieldsAsMap();
        String types;
        if (fields.containsKey('Matrix_Types__c') || setup.Id == null) {
            types = (String) fields.get('Matrix_Types__c');
        } else {
            if (!matrixTypesCache.containsKey(setup.Id)) {
                matrixTypesCache.put(setup.Id, [SELECT Matrix_Types__c FROM Program_Setup__c WHERE Id = :setup.Id WITH SYSTEM_MODE].Matrix_Types__c);
            }
            types = matrixTypesCache.get(setup.Id);
        }
        if (String.isBlank(types)) {
            return false;
        }
        return !new Set<String>(types.split(';')).contains(kind);
    }
    private static Map<Id, String> matrixTypesCache = new Map<Id, String>();

    public override ProgramSetupStep.Result run(ProgramSetupStep.Context c) {
        if (c.phase == null || c.phase == 0) {
            return plan(c);
        }
        List<Object> jobs = (List<Object>) c.state.get('jobs');
        Integer n = jobs.size();
        Integer phase = c.phase;
        // Skip jobs that have no file (nothing to load: the matrix stays as it is).
        while (phase <= 2 * n && job(jobs, phase).get('file') == null) {
            phase += 2;
        }
        if (phase > 2 * n) {
            return activateAll(c, jobs);
        }
        Map<String, Object> j = job(jobs, phase);
        String target = (String) j.get('target');
        if (Math.mod(phase, 2) == 1) {
            Datetime start = ProgramSetupStep.effectiveStart(c.setup);
            String version = (String) j.get('action') == 'clone'
                ? ProgramSetupMatrixService.cloneMatrix((String) j.get('source'), target, start)
                : ProgramSetupMatrixService.addVersion(target, start);
            j.put('version', version);
            return ProgramSetupStep.next(phase + 1, c.state, 'Created ' + version + '.');
        }
        ProgramSetupMatrixService.loadRowsFromFile(target, (String) j.get('version'), Id.valueOf((String) j.get('file')));
        return ProgramSetupStep.next(phase + 1, c.state, 'Loading rows into ' + j.get('version') + '.');
    }

    private static Map<String, Object> job(List<Object> jobs, Integer phase) {
        return (Map<String, Object>) jobs[(phase - 1) / 2];
    }

    // ------------------------------------------------------------------ phase 0: plan and check

    private ProgramSetupStep.Result plan(ProgramSetupStep.Context c) {
        List<Object> jobs = new List<Object>();
        List<String> problems = new List<String>();
        String product = String.isNotBlank(c.setup.Source_Product__c) ? c.setup.Source_Product__c : c.setup.Product__c;
        for (Program_Setup_Coverage__c cov : c.coverages) {
            String sourceCoverage = cov.Source_Coverage_Level__r?.Name;
            String newCoverage = coverageName(cov);
            Map<String, String> source;
            for (String kind : KINDS.keySet()) {
                if ((kind == 'Surcharge' && c.setup.Contract_Type__c == 'Home') || kindNotChosen(c.setup, kind)) {
                    continue;
                }
                List<String> k = KINDS.get(kind);
                try {
                    String target = (String) cov.get(k[1]);
                    if (String.isBlank(target) && String.isBlank((String) cov.get(k[2])) && c.setup.Setup_Type__c == 'Partial') {
                        continue; // Partial change: no matrix and no file for this kind = leave it alone
                    }
                    String sourceMatrix;
                    String sourceSet;
                    String newSet = (String) c.setup.get(k[3]);
                    if (String.isBlank(target)) {
                        if (sourceCoverage == null) {
                            throw new StepException('no Source Coverage Level and no ' + kind + ' Matrix');
                        }
                        if (source == null) {
                            source = ProgramSetupSourceService.sourceFor(product, sourceCoverage);
                        }
                        sourceSet = source.get(k[4]);
                        sourceMatrix = ProgramSetupExpressionSetService.matrixFor(k[0], sourceSet, sourceCoverage);
                        if (sourceMatrix == null) {
                            throw new StepException(sourceSet + ' / ' + sourceCoverage + ' is not routed in ' + k[0]);
                        }
                        if (String.isBlank(newSet)) {
                            newSet = sourceSet;
                        }
                        target = ProgramSetupExpressionSetService.matrixFor(k[0], newSet, newCoverage);
                        if (target == null) {
                            target = ProgramSetupStep.apiName(newSet + ' ' + newCoverage, 70);
                        }
                    }
                    Boolean targetExists = ProgramSetupMatrixService.exists(target);
                    String file = (String) cov.get(k[2]);
                    if (!targetExists && sourceMatrix == null) {
                        throw new StepException('matrix ' + target + ' does not exist');
                    }
                    if (!targetExists && String.isBlank(file)) {
                        throw new StepException('new matrix ' + target + ' needs a CSV file');
                    }
                    if (String.isNotBlank(file)) {
                        checkHeader(targetExists ? target : sourceMatrix, file);
                    }
                    jobs.add(new Map<String, Object>{
                        'coverageId' => cov.Id, 'kind' => kind, 'field' => k[1],
                        'source' => sourceMatrix, 'target' => target,
                        'action' => targetExists ? 'version' : 'clone',
                        'file' => String.isBlank(file) ? null : file,
                        'expressionSet' => k[0], 'sourceSet' => sourceSet, 'sourceCoverage' => sourceCoverage,
                        'newSet' => newSet, 'newCoverage' => newCoverage
                    });
                } catch (Exception e) {
                    problems.add(newCoverage + ' ' + kind + ': ' + e.getMessage());
                }
            }
        }
        if (!problems.isEmpty()) {
            return ProgramSetupStep.failed('Nothing was changed. Fix these and run the step again:\n- ' + String.join(problems, '\n- '));
        }
        if (jobs.isEmpty()) {
            return ProgramSetupStep.skipped('No coverage levels to set up.');
        }
        return ProgramSetupStep.next(1, new Map<String, Object>{ 'jobs' => jobs, 'polls' => 0 },
            'Planned ' + jobs.size() + ' matrices.');
    }

    private static void checkHeader(String matrix, String contentVersionId) {
        List<ContentVersion> files = [SELECT VersionData FROM ContentVersion WHERE Id = :contentVersionId LIMIT 1];
        if (files.isEmpty()) {
            throw new StepException('file ' + contentVersionId + ' not found');
        }
        String text = files[0].VersionData.toString();
        Integer eol = text.indexOf('\n');
        String header = (eol < 0 ? text : text.substring(0, eol)).remove('\r').removeStart('﻿');
        Map<String, Set<String>> diff = ProgramSetupMatrixService.compareHeader(ProgramSetupMatrixService.columnNames(matrix), header);
        List<String> bad = new List<String>();
        if (!diff.get('unknown').isEmpty()) {
            bad.add('columns not in ' + matrix + ': ' + String.join(new List<String>(diff.get('unknown')), ', '));
        }
        if (!diff.get('missing').isEmpty()) {
            bad.add('columns missing from the file: ' + String.join(new List<String>(diff.get('missing')), ', '));
        }
        if (!bad.isEmpty()) {
            throw new StepException('CSV header does not match (' + String.join(bad, '; ') + ')');
        }
    }

    public static String coverageName(Program_Setup_Coverage__c cov) {
        if (String.isNotBlank(cov.New_Coverage_Level_Name__c)) {
            return cov.New_Coverage_Level_Name__c;
        }
        if (cov.Coverage_Level__r != null) {
            return cov.Coverage_Level__r.Name;
        }
        return cov.Source_Coverage_Level__r?.Name;
    }

    // ------------------------------------------------------------------ last phase: wait for loads, switch on

    private ProgramSetupStep.Result activateAll(ProgramSetupStep.Context c, List<Object> jobs) {
        List<String> errors = new List<String>();
        Boolean pending = false;
        for (Object o : jobs) {
            Map<String, Object> j = (Map<String, Object>) o;
            if (j.get('version') == null) {
                continue;
            }
            ProgramSetupMatrixService.MatrixVersion v =
                ProgramSetupMatrixService.findVersion((String) j.get('target'), (String) j.get('version'));
            if (v.active) {
                continue;
            }
            if (v.loadStatus == 'Completed') {
                if (ProgramSetupMatrixService.rowCount(v.id) == 0) {
                    errors.add(v.apiName + ' has no rows after the load');
                }
            } else if (v.loadStatus != null && (v.loadStatus.contains('Error') || v.loadStatus.contains('Fail'))) {
                errors.add(v.apiName + ' load ' + v.loadStatus + ' (see the version\'s load errors in Setup)');
            } else {
                pending = true;
            }
        }
        if (!errors.isEmpty()) {
            return ProgramSetupStep.failed('Nothing was switched on. ' + String.join(errors, '; ') + '.');
        }
        Integer polls = Integer.valueOf(c.state.get('polls'));
        if (pending) {
            if (polls >= MAX_POLLS) {
                return ProgramSetupStep.failed('Row loads still not finished after ' + MAX_POLLS + ' checks. Nothing was switched on; run the step again later.');
            }
            c.state.put('polls', polls + 1);
            return ProgramSetupStep.retry(c.phase, c.state, 'Waiting for row loads to finish.');
        }

        ProgramSetupStep.Result r = ProgramSetupStep.done('');
        Map<Id, Program_Setup_Coverage__c> coverageUpdates = new Map<Id, Program_Setup_Coverage__c>();
        List<String> lines = new List<String>();
        for (Object o : jobs) {
            Map<String, Object> j = (Map<String, Object>) o;
            String target = (String) j.get('target');
            Id covId = Id.valueOf(String.valueOf(j.get('coverageId')));
            if (!coverageUpdates.containsKey(covId)) {
                coverageUpdates.put(covId, new Program_Setup_Coverage__c(Id = covId));
            }
            coverageUpdates.get(covId).put((String) j.get('field'), target);
            if (j.get('version') != null) {
                Integer rank = ProgramSetupMatrixService.activate(target, (String) j.get('version'));
                j.put('rank', rank);
                lines.add(String.valueOf(j.get('version')) + ((String) j.get('action') == 'clone' ? ' (new matrix)' : '') + ' on, rank ' + rank);
            } else {
                lines.add(target + ' unchanged (no file)');
            }
            r.createdItems.add(j);
        }
        r.recordUpdates.addAll(coverageUpdates.values());
        r.message = String.join(lines, '; ') + '.';
        return r;
    }

    public class StepException extends Exception {}
}