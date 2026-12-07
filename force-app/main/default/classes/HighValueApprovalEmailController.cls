/**
 * @description Controller for Visualforce component providing direct link to the approval work item.
 */
public without sharing class HighValueApprovalEmailController {
    public Id claimId { get; set; }

    public String getWorkItemUrl() {
        if (claimId == null) {
            return URL.getOrgDomainUrl().toExternalForm();
        }

        List<ProcessInstanceWorkitem> workitems = [
            SELECT Id 
            FROM ProcessInstanceWorkitem 
            WHERE ProcessInstance.TargetObjectId = :claimId 
            ORDER BY CreatedDate DESC 
            LIMIT 1
        ];

        String baseUrl = URL.getOrgDomainUrl().toExternalForm();
        if (!workitems.isEmpty()) {
            return baseUrl + '/lightning/r/ProcessInstanceWorkitem/' + workitems[0].Id + '/view';
        }

        return baseUrl + '/lightning/r/Claim/' + claimId + '/view';
    }
}
