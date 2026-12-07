/*******************************************************************************************
* @File Name          : EstimateExtractionFinalizer.cls
* @Description        : Runs after each EstimateExtractionJob, even when the job was stopped
*                       by a limit Apex can't catch (for example running out of memory on a
*                       large file). Marks that estimate Failed with a plain message so it
*                       doesn't stay "Reading" forever, then queues the next file.
* Change History:
* DATE         AUTHOR                      Change Description
* ----------   --------------------        ---------------------------------------------
* 2026-11-23   (developer)                 MIB-93 Estimate line-item reading, initial version
******************************************************************************************/
public without sharing class EstimateExtractionFinalizer implements Finalizer {

    @TestVisible private static final String STOPPED_MESSAGE =
        'Reading stopped before it finished. The file is probably too large or complex to read in Salesforce;'
        + ' enter the lines by hand, or upload a smaller copy. Details: ';

    private final Id extractionId;
    private final List<Id> remaining;

    public EstimateExtractionFinalizer(Id extractionId, List<Id> remaining) {
        this.extractionId = extractionId;
        this.remaining = remaining == null ? new List<Id>() : remaining;
    }

    public void execute(FinalizerContext context) {
        if (context.getResult() == ParentJobResult.UNHANDLED_EXCEPTION) {
            markStopped(context.getException() == null ? 'unknown' : context.getException().getMessage());
        }
        if (!remaining.isEmpty() && !Test.isRunningTest()) {
            System.enqueueJob(new EstimateExtractionJob(remaining));
        }
    }

    @TestVisible
    private void markStopped(String detail) {
        List<Estimate_Extraction__c> found = [
            SELECT Id, Status__c FROM Estimate_Extraction__c WHERE Id = :extractionId LIMIT 1
        ];
        if (found.isEmpty() || found[0].Status__c != EstimateExtractionService.STATUS_QUEUED) {
            return;
        }
        found[0].Status__c = EstimateExtractionService.STATUS_FAILED;
        found[0].Error_Message__c = (STOPPED_MESSAGE + detail).abbreviate(5000);
        update found;
    }
}