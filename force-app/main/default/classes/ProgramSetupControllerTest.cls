@isTest
private class ProgramSetupControllerTest {
    /** A System Administrator with Admin_ProgramSetup, so user-mode field checks pass. */
    private static User wizardUser() {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'System Administrator' LIMIT 1];
        String unique = 'psw' + String.valueOf(Crypto.getRandomInteger()).remove('-') + '@example.invalid';
        User u = new User(ProfileId = p.Id, Username = unique, Email = 'wizard.test@example.invalid',
            LastName = 'WizardTest', Alias = 'pswiz', TimeZoneSidKey = 'America/Chicago',
            LocaleSidKey = 'en_US', EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US');
        insert u;
        insert new PermissionSetAssignment(AssigneeId = u.Id,
            PermissionSetId = [SELECT Id FROM PermissionSet WHERE Name = 'Admin_ProgramSetup'].Id);
        return u;
    }

    private static Program_Setup__c newSetup() {
        Program_Setup__c ps = new Program_Setup__c(Setup_Type__c = 'New_Program', Contract_Type__c = 'Auto',
            Effective_Date__c = Date.newInstance(2027, 1, 1));
        insert ps;
        return ps;
    }

    private static Id uploadCsv(Id linkedTo, String title, String ext) {
        ContentVersion cv = new ContentVersion(Title = title, PathOnClient = title + '.' + ext,
            VersionData = Blob.valueOf('A,B\n1,2\n'), FirstPublishLocationId = linkedTo);
        insert cv;
        return [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :cv.Id].ContentDocumentId;
    }

    @isTest
    static void savesCoveragesAndFilesAndLoadsThemBack() {
        System.runAs(wizardUser()) {
            Program_Setup__c ps = newSetup();
            ProgramSetupController.saveCoverages(ps.Id, new List<Program_Setup_Coverage__c>{
                new Program_Setup_Coverage__c(New_Coverage_Level_Name__c = 'Gold'),
                new Program_Setup_Coverage__c(New_Coverage_Level_Name__c = 'Silver')
            });
            ProgramSetupController.SetupData d = ProgramSetupController.load(ps.Id);
            Assert.areEqual(2, d.coverages.size());
            Assert.areEqual('Gold', d.coverages[0].New_Coverage_Level_Name__c);
            Assert.areEqual(2, d.coverages[1].Sequence__c);

            // Reorder, edit, drop Gold, add Bronze.
            Program_Setup_Coverage__c silver = d.coverages[1];
            silver.Dealer_Program_Id__c = '901';
            ProgramSetupController.saveCoverages(ps.Id, new List<Program_Setup_Coverage__c>{
                silver, new Program_Setup_Coverage__c(New_Coverage_Level_Name__c = 'Bronze')
            });
            d = ProgramSetupController.load(ps.Id);
            Assert.areEqual(2, d.coverages.size());
            Assert.areEqual('Silver', d.coverages[0].New_Coverage_Level_Name__c);
            Assert.areEqual('901', d.coverages[0].Dealer_Program_Id__c);
            Assert.areEqual('Bronze', d.coverages[1].New_Coverage_Level_Name__c);

            Id silverId = d.coverages[0].Id;
            Id doc = uploadCsv(silverId, 'silver rates', 'csv');
            ProgramSetupController.attachFile(silverId, 'Rate', doc);
            d = ProgramSetupController.load(ps.Id);
            Assert.isNotNull(d.coverages[0].Rate_File__c);
            Assert.areEqual('silver rates.csv', d.fileNames.get(d.coverages[0].Rate_File__c));

            try {
                ProgramSetupController.attachFile(silverId, 'Rate', uploadCsv(silverId, 'notes', 'txt'));
                Assert.fail('Only CSV files');
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().contains('.csv'), e.getMessage());
            }
            try {
                ProgramSetupController.attachFile(silverId, 'Bogus', doc);
                Assert.fail('Unknown kind');
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().contains('Unknown file kind'), e.getMessage());
            }

            ProgramSetupController.clearFile(silverId, 'Rate');
            Assert.isNull(ProgramSetupController.load(ps.Id).coverages[0].Rate_File__c);
        }
    }

    @isTest
    static void stepsStartAndRerun() {
        System.runAs(wizardUser()) {
            Program_Setup__c ps = newSetup();
            List<ProgramSetupController.StepOption> options = ProgramSetupController.stepOptions();
            Assert.areEqual('Client', options[0].value);
            Assert.isTrue(options[0].label.contains('manual for now'));

            try {
                ProgramSetupController.start(ps.Id);
                Assert.fail('No steps selected');
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().contains('Select at least one step'), e.getMessage());
            }

            ProgramSetupController.saveSteps(ps.Id, new List<String>{ 'Client', 'Matrices' });
            ProgramSetupController.start(ps.Id);
            ProgramSetupController.SetupData d = ProgramSetupController.load(ps.Id);
            Assert.areEqual('In_Progress', d.setup.Status__c);
            Assert.areEqual(2, d.steps.size());

            try {
                ProgramSetupController.saveSteps(ps.Id, new List<String>{ 'Client' });
                Assert.fail('Running setups can\'t be changed');
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().contains('is running'), e.getMessage());
            }

            update new Program_Setup__c(Id = ps.Id, Status__c = 'Failed');
            ProgramSetupController.rerun(d.steps[1].Id);
            Assert.areEqual('In_Progress', ProgramSetupController.load(ps.Id).setup.Status__c);
        }
    }

    @isTest
    static void wizardDataBuildsTheDropdownSources() {
        System.runAs(wizardUser()) {
            ProgramSetupSourceService.testMatrixRows = new Map<String, List<Map<String, Object>>>{
                'Dealer_Code_Lookup' => new List<Map<String, Object>>{
                    new Map<String, Object>{ 'DealerProgramId' => '1', 'Client' => 'C1', 'Product' => 'Prod A',
                        'CoverageLevel' => 'Gold', 'RateSet' => 'R1', 'OptionSets' => 'O1', 'SurchargeSets' => 'S1',
                        'StateSet' => 'ST1', 'ClassGuide' => 'CG1' },
                    new Map<String, Object>{ 'DealerProgramId' => '2', 'Client' => 'C1', 'Product' => 'Prod A',
                        'CoverageLevel' => 'Gold', 'RateSet' => 'R1', 'OptionSets' => 'O1', 'SurchargeSets' => 'S1',
                        'StateSet' => 'ST1', 'ClassGuide' => 'CG1' }
                },
                'State_Set_Guide' => new List<Map<String, Object>>{
                    new Map<String, Object>{ 'Product' => 'Prod A', 'Client' => 'C1', 'CoverageLevel' => 'Gold', 'StateSet' => 'ST1' }
                }
            };
            ProgramSetupController.WizardData d = ProgramSetupController.wizardData();
            Assert.areEqual(1, d.programs.size(), 'Two dealer programs, same program: one row');
            Assert.areEqual('R1', d.programs[0].rateSet);
            Assert.areEqual(1, d.stateSets.size());
            Assert.areEqual('ST1', d.stateSets[0].stateSet);
            Assert.isTrue(d.warnings.isEmpty(), String.valueOf(d.warnings));
        }
    }

    @isTest
    static void routesComeFromTheExpressionSet() {
        System.runAs(wizardUser()) {
            ProgramSetupExpressionSetService.testRouting = new Map<String, Map<String, String>>{
                'Rate_Sets' => new Map<String, String>{ 'R1|Gold' => 'Mx_Gold' }
            };
            Assert.areEqual('Mx_Gold', ProgramSetupController.routes('Rate_Sets').get('R1|Gold'));
            try {
                ProgramSetupController.routes('Something_Else');
                Assert.fail('Only the three set expression sets');
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().contains('Unknown expression set'), e.getMessage());
            }
        }
    }

    @isTest
    static void saveSetupCreatesAndClearsHiddenFields() {
        System.runAs(wizardUser()) {
            Id id = ProgramSetupController.saveSetup(new Program_Setup__c(Setup_Type__c = 'New_Client',
                Contract_Type__c = 'Auto', Effective_Date__c = Date.newInstance(2027, 1, 1),
                New_Client_Name__c = 'Test Client', Rate_Set__c = 'R1'));
            Program_Setup__c saved = [SELECT Status__c, New_Client_Name__c, Rate_Set__c FROM Program_Setup__c WHERE Id = :id];
            Assert.areEqual('Draft', saved.Status__c);
            Assert.areEqual('Test Client', saved.New_Client_Name__c);

            // Switched to Partial: the screen no longer sends the new client name or sets.
            ProgramSetupController.saveSetup(new Program_Setup__c(Id = id, Setup_Type__c = 'Partial',
                Contract_Type__c = 'Auto', Effective_Date__c = Date.newInstance(2027, 1, 1), Source_Product__c = 'Prod A'));
            saved = [SELECT Setup_Type__c, New_Client_Name__c, Rate_Set__c, Source_Product__c FROM Program_Setup__c WHERE Id = :id];
            Assert.areEqual('Partial', saved.Setup_Type__c);
            Assert.isNull(saved.New_Client_Name__c);
            Assert.isNull(saved.Rate_Set__c);
            Assert.areEqual('Prod A', saved.Source_Product__c);
        }
    }
}