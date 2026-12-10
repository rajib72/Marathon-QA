/**
 * MIB-100 Program Setup wizard: server side of the programSetupWizard component.
 *
 * Reads and saves the setup and its coverage levels as the user (user mode: object and field access
 * from Admin_ProgramSetup), links uploaded CSV files to a coverage level, starts a run and re-runs a
 * step. The run itself is done in the background by ProgramSetupRunner.
 */
public with sharing class ProgramSetupController {

    /** Kind of matrix => coverage field holding the uploaded file's ContentVersion Id. */
    private static final Map<String, String> FILE_FIELDS = new Map<String, String>{
        'Rate' => 'Rate_File__c', 'Option' => 'Option_File__c', 'Surcharge' => 'Surcharge_File__c'
    };

    public class SetupData {
        @AuraEnabled public Program_Setup__c setup;
        @AuraEnabled public List<Program_Setup_Coverage__c> coverages;
        @AuraEnabled public List<Program_Setup_Step__c> steps;
        /** ContentVersion Id => file title, for the files on the coverages. */
        @AuraEnabled public Map<String, String> fileNames;
    }

    public class StepOption {
        @AuraEnabled public String label;
        @AuraEnabled public String value;

        StepOption(String label, String value) {
            this.label = label;
            this.value = value;
        }
    }

    /** The setup with its coverage levels, steps and file names. */
    @AuraEnabled
    public static SetupData load(Id setupId) {
        try {
            SetupData d = new SetupData();
            d.setup = [SELECT Id, Name, Setup_Type__c, Status__c, Contract_Type__c, Client__c, Client__r.Name,
                              New_Client_Name__c, New_Client_Account_Number__c, Source_Product__c, Product__c,
                              Rate_Set__c, Option_Set__c, Surcharge_Set__c, State_Set__c, Class_Guide__c,
                              Effective_Date__c, Steps_Selected__c, Program_Check_Status__c, Notes__c, Log__c
                       FROM Program_Setup__c WHERE Id = :setupId WITH USER_MODE];
            d.coverages = [SELECT Id, Name, Sequence__c, Source_Coverage_Level__c, Source_Coverage_Level__r.Name,
                                  New_Coverage_Level_Name__c, Coverage_Level__c, Coverage_Level__r.Name,
                                  Dealer_Program_Id__c, Rate_Matrix__c, Option_Matrix__c, Surcharge_Matrix__c,
                                  Rate_File__c, Option_File__c, Surcharge_File__c
                           FROM Program_Setup_Coverage__c WHERE Program_Setup__c = :setupId WITH USER_MODE
                           ORDER BY Sequence__c NULLS LAST, Name];
            d.steps = [SELECT Id, Name, Step__c, Sequence__c, Status__c, Message__c, Started__c, Finished__c
                       FROM Program_Setup_Step__c WHERE Program_Setup__c = :setupId WITH USER_MODE
                       ORDER BY Sequence__c];
            Set<Id> fileIds = new Set<Id>();
            for (Program_Setup_Coverage__c c : d.coverages) {
                for (String f : FILE_FIELDS.values()) {
                    if (c.get(f) != null) {
                        fileIds.add(Id.valueOf((String) c.get(f)));
                    }
                }
            }
            d.fileNames = new Map<String, String>();
            for (ContentVersion cv : [SELECT Id, Title, FileExtension FROM ContentVersion WHERE Id IN :fileIds WITH USER_MODE]) {
                d.fileNames.put(cv.Id, cv.Title + (String.isBlank(cv.FileExtension) ? '' : '.' + cv.FileExtension));
            }
            return d;
        } catch (Exception e) {
            throw error(e);
        }
    }

    /** The steps the user can pick, in run order. */
    @AuraEnabled(cacheable=true)
    public static List<StepOption> stepOptions() {
        Map<String, String> labels = new Map<String, String>();
        for (Schema.PicklistEntry p : Program_Setup_Step__c.Step__c.getDescribe().getPicklistValues()) {
            if (p.isActive()) {
                labels.put(p.getValue(), p.getLabel());
            }
        }
        List<StepOption> out = new List<StepOption>();
        for (String step : ProgramSetupRunner.ORDER) {
            if (labels.containsKey(step)) {
                String auto = ProgramSetupRunner.HANDLERS.containsKey(step) ? '' : ' (manual for now)';
                out.add(new StepOption(labels.get(step) + auto, step));
            }
        }
        return out;
    }

    /** Saves the selected steps. */
    @AuraEnabled
    public static void saveSteps(Id setupId, List<String> steps) {
        try {
            notRunning(setupId);
            Database.update(new Program_Setup__c(Id = setupId, Steps_Selected__c = String.join(steps, ';')),
                AccessLevel.USER_MODE);
        } catch (Exception e) {
            throw error(e);
        }
    }

    /**
     * Saves the coverage levels in the order given (Sequence 1, 2, ...) and deletes the setup's
     * coverage levels that are no longer in the list.
     */
    @AuraEnabled
    public static void saveCoverages(Id setupId, List<Program_Setup_Coverage__c> rows) {
        try {
            notRunning(setupId);
            Set<Id> keep = new Set<Id>();
            List<Program_Setup_Coverage__c> inserts = new List<Program_Setup_Coverage__c>();
            List<Program_Setup_Coverage__c> updates = new List<Program_Setup_Coverage__c>();
            for (Integer i = 0; i < rows.size(); i++) {
                Program_Setup_Coverage__c r = rows[i];
                r.Sequence__c = i + 1;
                if (r.Id == null) {
                    r.Program_Setup__c = setupId;
                    inserts.add(r);
                } else {
                    keep.add(r.Id);
                    updates.add(r);
                }
            }
            List<Program_Setup_Coverage__c> removed = [SELECT Id FROM Program_Setup_Coverage__c
                                                       WHERE Program_Setup__c = :setupId AND Id NOT IN :keep WITH USER_MODE];
            Database.delete(removed, AccessLevel.USER_MODE);
            Database.update(updates, AccessLevel.USER_MODE);
            Database.insert(inserts, AccessLevel.USER_MODE);
        } catch (Exception e) {
            throw error(e);
        }
    }

    /** Links an uploaded CSV (its latest version) to a coverage level as its Rate, Option or Surcharge file. */
    @AuraEnabled
    public static void attachFile(Id coverageId, String kind, Id contentDocumentId) {
        try {
            if (!FILE_FIELDS.containsKey(kind)) {
                throw new ControllerException('Unknown file kind: ' + kind);
            }
            ContentDocument doc = [SELECT LatestPublishedVersionId, FileExtension FROM ContentDocument
                                   WHERE Id = :contentDocumentId WITH USER_MODE];
            if (doc.FileExtension == null || doc.FileExtension.toLowerCase() != 'csv') {
                throw new ControllerException('Upload a .csv file (the first row must be the matrix column API names).');
            }
            Program_Setup_Coverage__c c = [SELECT Id, Program_Setup__c FROM Program_Setup_Coverage__c
                                           WHERE Id = :coverageId WITH USER_MODE];
            notRunning(c.Program_Setup__c);
            Program_Setup_Coverage__c upd = new Program_Setup_Coverage__c(Id = coverageId);
            upd.put(FILE_FIELDS.get(kind), doc.LatestPublishedVersionId);
            Database.update(upd, AccessLevel.USER_MODE);
        } catch (Exception e) {
            throw error(e);
        }
    }

    /** Clears a coverage level's Rate, Option or Surcharge file (the file itself is kept). */
    @AuraEnabled
    public static void clearFile(Id coverageId, String kind) {
        try {
            if (!FILE_FIELDS.containsKey(kind)) {
                throw new ControllerException('Unknown file kind: ' + kind);
            }
            Program_Setup_Coverage__c upd = new Program_Setup_Coverage__c(Id = coverageId);
            upd.put(FILE_FIELDS.get(kind), null);
            Database.update(upd, AccessLevel.USER_MODE);
        } catch (Exception e) {
            throw error(e);
        }
    }

    /** Starts the run in the background. */
    @AuraEnabled
    public static void start(Id setupId) {
        try {
            // Checks the user can edit the setup before the runner works in system mode.
            Database.update(new Program_Setup__c(Id = setupId), AccessLevel.USER_MODE);
            ProgramSetupRunner.start(setupId);
        } catch (Exception e) {
            throw error(e);
        }
    }

    /** Runs one step again (and the steps after it that aren't finished). */
    @AuraEnabled
    public static void rerun(Id stepId) {
        try {
            Program_Setup_Step__c s = [SELECT Id, Program_Setup__c FROM Program_Setup_Step__c WHERE Id = :stepId WITH USER_MODE];
            Database.update(new Program_Setup__c(Id = s.Program_Setup__c), AccessLevel.USER_MODE);
            ProgramSetupRunner.rerun(stepId);
        } catch (Exception e) {
            throw error(e);
        }
    }

    // ------------------------------------------------------------------ helpers

    private static void notRunning(Id setupId) {
        Program_Setup__c s = [SELECT Status__c FROM Program_Setup__c WHERE Id = :setupId WITH USER_MODE];
        if (s.Status__c == 'In_Progress') {
            throw new ControllerException('The setup is running. Wait until it finishes before changing it.');
        }
    }

    private static AuraHandledException error(Exception e) {
        String msg = e instanceof DmlException ? ((DmlException) e).getDmlMessage(0) : e.getMessage();
        AuraHandledException a = new AuraHandledException(msg);
        a.setMessage(msg);
        return a;
    }

    public class ControllerException extends Exception {}
}