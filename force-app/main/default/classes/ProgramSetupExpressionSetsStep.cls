/**
 * MIB-100 Program Setup wizard, step "Expression_Sets": routes the new program's coverage levels to
 * their matrices in Rate_Sets, Options_Sets and Surcharge_Sets.
 *
 * Phase 0 plans and checks: for each coverage level and matrix kind it compares where the program is
 * routed today with the matrix saved on the coverage (by the Matrices step or by hand). Already routed
 * to that matrix: nothing to do. Routed to a different matrix: the step stops and changes nothing.
 * Not routed: the source program's route is copied with the new set value, coverage level and matrix.
 * Phases 1..n save one new expression set version each (ProgramSetupExpressionSetService.addProgram).
 *
 * The old version stays active and keeps answering quotes (proven in the MAC QA spike, 2026-12-08), so
 * nothing changes for live quotes yet. The step ends as Manual with the versions to switch off once the
 * test quotes match; Program Check will do that switch when it's built.
 */
public with sharing class ProgramSetupExpressionSetsStep extends ProgramSetupStep {

    public override ProgramSetupStep.Result run(ProgramSetupStep.Context c) {
        if (c.phase == null || c.phase == 0) {
            return plan(c);
        }
        List<Object> sets = (List<Object>) c.state.get('sets');
        Map<String, Object> s = (Map<String, Object>) sets[c.phase - 1];
        String setName = (String) s.get('set');
        List<ProgramSetupExpressionSetService.StepCopy> copies = new List<ProgramSetupExpressionSetService.StepCopy>();
        for (Object o : (List<Object>) s.get('copies')) {
            Map<String, Object> cp = (Map<String, Object>) o;
            copies.add(new ProgramSetupExpressionSetService.StepCopy((String) cp.get('sourceSet'),
                (String) cp.get('sourceCoverage'), (String) cp.get('newSet'), (String) cp.get('newCoverage'),
                (String) cp.get('matrix')));
        }
        ProgramSetupExpressionSetService.Result r =
            ProgramSetupExpressionSetService.addProgram(setName, copies, tag(c.setup));
        if (r == null) {
            s.put('outcome', 'already there');
        } else {
            s.put('oldVersion', r.oldVersion);
            s.put('newVersion', r.newVersion);
            s.put('added', r.added);
            s.put('outcome', 'added');
        }
        if (c.phase < sets.size()) {
            return ProgramSetupStep.next(c.phase + 1, c.state,
                setName + ': ' + (r == null ? 'routes already there.' : 'saved ' + r.newVersion + '.'));
        }
        return summary(sets);
    }

    // ------------------------------------------------------------------ phase 0: plan and check

    private ProgramSetupStep.Result plan(ProgramSetupStep.Context c) {
        Map<String, List<Object>> bySet = new Map<String, List<Object>>();
        List<String> problems = new List<String>();
        List<String> alreadyRouted = new List<String>();
        String product = String.isNotBlank(c.setup.Source_Product__c) ? c.setup.Source_Product__c : c.setup.Product__c;
        for (Program_Setup_Coverage__c cov : c.coverages) {
            String sourceCoverage = cov.Source_Coverage_Level__r?.Name;
            String newCoverage = ProgramSetupMatricesStep.coverageName(cov);
            Map<String, String> source;
            for (String kind : ProgramSetupMatricesStep.KINDS.keySet()) {
                if ((kind == 'Surcharge' && c.setup.Contract_Type__c == 'Home')
                        || ProgramSetupMatricesStep.kindNotChosen(c.setup, kind)) {
                    continue;
                }
                List<String> k = ProgramSetupMatricesStep.KINDS.get(kind);
                String setName = k[0];
                try {
                    String matrix = (String) cov.get(k[1]);
                    if (String.isBlank(matrix) && c.setup.Setup_Type__c == 'Partial') {
                        continue; // Partial change: kinds without a matrix are left as they are
                    }
                    if (String.isBlank(matrix)) {
                        throw new StepException('no ' + kind + ' Matrix on the coverage (run the Matrices step first)');
                    }
                    String newSet = (String) c.setup.get(k[3]);
                    String sourceSet;
                    if (String.isBlank(newSet)) {
                        if (sourceCoverage == null) {
                            throw new StepException('no ' + kind + ' set on the setup and no Source Coverage Level');
                        }
                        if (source == null) {
                            source = ProgramSetupSourceService.sourceFor(product, sourceCoverage);
                        }
                        sourceSet = source.get(k[4]);
                        newSet = sourceSet;
                    }
                    String routed = ProgramSetupExpressionSetService.matrixFor(setName, newSet, newCoverage);
                    if (routed == matrix) {
                        alreadyRouted.add(setName + ' ' + newSet + ' / ' + newCoverage);
                        continue;
                    }
                    if (routed != null) {
                        throw new StepException(newSet + ' / ' + newCoverage + ' is already routed to ' + routed
                            + ' in ' + setName + ', not to ' + matrix);
                    }
                    if (sourceCoverage == null) {
                        throw new StepException('not routed in ' + setName + ' and no Source Coverage Level to copy the route from');
                    }
                    if (source == null) {
                        source = ProgramSetupSourceService.sourceFor(product, sourceCoverage);
                    }
                    sourceSet = source.get(k[4]);
                    if (ProgramSetupExpressionSetService.matrixFor(setName, sourceSet, sourceCoverage) == null) {
                        throw new StepException('the source program ' + sourceSet + ' / ' + sourceCoverage + ' is not routed in ' + setName);
                    }
                    if (!bySet.containsKey(setName)) {
                        bySet.put(setName, new List<Object>());
                    }
                    bySet.get(setName).add(new Map<String, Object>{
                        'sourceSet' => sourceSet, 'sourceCoverage' => sourceCoverage,
                        'newSet' => newSet, 'newCoverage' => newCoverage, 'matrix' => matrix
                    });
                } catch (Exception e) {
                    problems.add(newCoverage + ' ' + kind + ': ' + e.getMessage());
                }
            }
        }
        if (!problems.isEmpty()) {
            return ProgramSetupStep.failed('Nothing was changed. Fix these and run the step again:\n- ' + String.join(problems, '\n- '));
        }
        if (bySet.isEmpty()) {
            return ProgramSetupStep.done(alreadyRouted.isEmpty() ? 'No coverage levels to route.'
                : 'Already routed: ' + String.join(alreadyRouted, '; ') + '.');
        }
        List<Object> sets = new List<Object>();
        for (String setName : bySet.keySet()) {
            sets.add(new Map<String, Object>{ 'set' => setName, 'copies' => bySet.get(setName) });
        }
        return ProgramSetupStep.next(1, new Map<String, Object>{ 'sets' => sets },
            'Planned routes in ' + String.join(new List<String>(bySet.keySet()), ', ') + '.');
    }

    // ------------------------------------------------------------------ end

    private static ProgramSetupStep.Result summary(List<Object> sets) {
        List<String> added = new List<String>();
        List<String> switchOff = new List<String>();
        ProgramSetupStep.Result res = ProgramSetupStep.done('');
        for (Object o : sets) {
            Map<String, Object> s = (Map<String, Object>) o;
            res.createdItems.add(new Map<String, Object>{
                'type' => 'ExpressionSetVersion', 'set' => s.get('set'), 'newVersion' => s.get('newVersion'),
                'oldVersion' => s.get('oldVersion'), 'added' => s.get('added'), 'switchedOff' => false
            });
            if (String.valueOf(s.get('outcome')) == 'added') {
                added.add(String.valueOf(s.get('set')) + ' ' + s.get('newVersion') + ' (' + s.get('added') + ' routes)');
                switchOff.add(String.valueOf(s.get('set')) + ' ' + s.get('oldVersion'));
            }
        }
        if (switchOff.isEmpty()) {
            res.message = 'Routes were already in place.';
            return res;
        }
        res.status = ProgramSetupStep.MANUAL;
        res.message = 'Saved ' + String.join(added, '; ') + '. The old versions still answer quotes, so nothing has '
            + 'changed for live quotes yet. After the Program Check test quotes match, switch off: '
            + String.join(switchOff, '; ') + ' (Business Rules Engine app > Expression Sets > open the set > '
            + 'open the old version > Deactivate). Leave both on until then.';
        return res;
    }

    /** Short tag for new step names, from the setup's number (PS-0012 -> PS_0012). */
    @TestVisible
    private static String tag(Program_Setup__c setup) {
        return ProgramSetupStep.apiName(String.isBlank(setup.Name) ? 'PS' : setup.Name, 20);
    }

    public class StepException extends Exception {}
}