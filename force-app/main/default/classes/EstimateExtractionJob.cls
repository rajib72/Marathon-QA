/*******************************************************************************************
* @File Name          : EstimateExtractionJob.cls
* @Description        : Background job that reads uploaded estimates, one file per run
*                       (each file gets its own callout limits, 120-second timeout and 12 MB
*                       of memory). EstimateExtractionFinalizer then queues the next file, and
*                       marks this one Failed if the run was stopped by a limit Apex can't
*                       catch. Runs as the user who uploaded, so that user needs the Claims
*                       Estimate Extraction permission set (access to the Anthropic API
*                       credential).
* Change History:
* DATE         AUTHOR                      Change Description
* ----------   --------------------        ---------------------------------------------
* 2026-11-23   (developer)                 MIB-93 Estimate line-item reading, initial version
******************************************************************************************/
public with sharing class EstimateExtractionJob implements Queueable, Database.AllowsCallouts {

    private final List<Id> extractionIds;

    public EstimateExtractionJob(List<Id> extractionIds) {
        this.extractionIds = extractionIds == null ? new List<Id>() : extractionIds;
    }

    public void execute(QueueableContext context) {
        if (extractionIds.isEmpty()) {
            return;
        }
        List<Id> remaining = extractionIds.clone();
        Id current = remaining.remove(0);

        System.attachFinalizer(new EstimateExtractionFinalizer(current, remaining));
        EstimateExtractionService.run(current);
    }
}