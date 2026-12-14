@isTest
private class ProgramSetupSourceServiceTest {

    @isTest
    static void mergesInputsAndOutputs() {
        List<CalculationMatrixRow> matrixRows = (List<CalculationMatrixRow>) JSON.deserialize(
            '[{"InputData":"{\\"DealerProgramId\\":\\"423\\"}","OutputData":"{\\"Product\\":\\"Prod A\\",\\"RateSet\\":\\"R1\\"}"},'
            + '{"OutputData":"{\\"Product\\":\\"Prod B\\"}"}]',
            List<CalculationMatrixRow>.class);
        List<Map<String, Object>> rows = ProgramSetupSourceService.mergeRows(matrixRows);
        Assert.areEqual(2, rows.size());
        Assert.areEqual('423', rows[0].get('DealerProgramId'));
        Assert.areEqual('R1', rows[0].get('RateSet'));
        Assert.areEqual('Prod B', rows[1].get('Product'));
        Assert.isFalse(rows[1].containsKey('DealerProgramId'));
    }

    @isTest
    static void readsTheMatrixOrSaysWhyItCant() {
        try {
            ProgramSetupSourceService.currentRows('No_Such_Matrix_MIB100');
            Assert.fail('Unknown matrix');
        } catch (ProgramSetupSourceService.SourceException e) {
            Assert.isTrue(e.getMessage().contains('No_Such_Matrix_MIB100'), e.getMessage());
        }
        try {
            ProgramSetupSourceService.currentRows(ProgramSetupSourceService.STATE_MATRIX);
        } catch (ProgramSetupSourceService.SourceException e) {
            // Test runs can't see the org's matrix rows: either message is fine here.
            Assert.isTrue(e.getMessage().contains(ProgramSetupSourceService.STATE_MATRIX), e.getMessage());
        }
    }

    @isTest
    static void testRowsPerMatrix() {
        ProgramSetupSourceService.testMatrixRows = new Map<String, List<Map<String, Object>>>{
            'State_Set_Guide' => new List<Map<String, Object>>{ new Map<String, Object>{ 'StateSet' => 'ST1' } }
        };
        Assert.areEqual(1, ProgramSetupSourceService.currentRows('State_Set_Guide').size());
        Assert.areEqual(0, ProgramSetupSourceService.currentRows('Other_Matrix').size());
    }

    @isTest
    static void sourceForPicksTheProgramsSets() {
        ProgramSetupSourceService.testRows = new List<Map<String, Object>>{
            new Map<String, Object>{ 'Product' => 'Prod A', 'CoverageLevel' => 'Gold', 'RateSet' => 'R1',
                'OptionSets' => 'O1', 'SurchargeSets' => 'S1', 'StateSet' => 'ST1', 'ClassGuide' => 'CG1' },
            new Map<String, Object>{ 'Product' => 'Prod A', 'CoverageLevel' => 'Gold', 'RateSet' => 'R1',
                'OptionSets' => 'O1', 'SurchargeSets' => 'S1', 'StateSet' => 'ST1', 'ClassGuide' => 'CG1' }
        };
        Map<String, String> s = ProgramSetupSourceService.sourceFor('Prod A', 'Gold');
        Assert.areEqual('R1', s.get('RateSet'));
        Assert.areEqual('CG1', s.get('ClassGuide'));
    }
}