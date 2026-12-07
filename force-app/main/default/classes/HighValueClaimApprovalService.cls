/**
 * @description Service class handling High-Value Claim Approval logic.
 *              Enforces $15,000+ managerial approval threshold, blocks payments
 *              while approval is Pending/Rejected, and triggers re-approval if totals increase.
 */
public without sharing class HighValueClaimApprovalService {

    public static final String STATUS_REQUESTED = 'Requested';
    public static final String STATUS_AUTHORIZED = 'Authorized';
    public static final String STATUS_APPROVED_TO_PAY = 'Approved to Pay';
    public static final String STATUS_PAID = 'Paid';
    public static final String STATUS_DENIED = 'Denied';
    public static final String STATUS_CANCELLED = 'Cancelled';
    public static final String STATUS_CLOSED = 'Closed';

    public static final String APPROVAL_STATUS_NOT_REQUIRED = 'Not Required';
    public static final String APPROVAL_STATUS_PENDING = 'Pending';
    public static final String APPROVAL_STATUS_APPROVED = 'Approved';
    public static final String APPROVAL_STATUS_REJECTED = 'Rejected';

    public static final String QUEUE_DEVELOPER_NAME = 'Claims_Management';
    public static final String REQUIRED_PROFILE_NAME = 'Adjuster and CSR Management';

    public static final Set<String> QUALIFYING_ITEM_STATUSES = new Set<String>{
        STATUS_REQUESTED,
        STATUS_AUTHORIZED,
        STATUS_APPROVED_TO_PAY,
        STATUS_PAID
    };

    public static final Set<String> EXCLUDED_ITEM_STATUSES = new Set<String>{
        STATUS_DENIED,
        STATUS_CANCELLED,
        STATUS_CLOSED
    };

    // Test visible mocks to allow deterministic unit testing
    @TestVisible
    private static Decimal mockThreshold = null;
    @TestVisible
    private static Date mockGoLiveDate = null;
    @TestVisible
    private static Boolean bypassApprovalProcessSubmissionInTest = false;

    /**
     * @description Retrieves the threshold amount from Custom Metadata (or fallback $15,000.00).
     */
    public static Decimal getThreshold() {
        if (Test.isRunningTest() && mockThreshold != null) {
            return mockThreshold;
        }

        try {
            High_Value_Claim_Setting__mdt setting = High_Value_Claim_Setting__mdt.getInstance('Default');
            if (setting != null && setting.Threshold_Amount__c != null) {
                return setting.Threshold_Amount__c;
            }
        } catch (Exception ex) {
            System.debug(LoggingLevel.WARN, 'HighValueClaimApprovalService: Could not load metadata setting. Using default. Error: ' + ex.getMessage());
        }

        return 15000.00;
    }

    /**
     * @description Retrieves the Go-Live Date from Custom Metadata.
     */
    public static Date getGoLiveDate() {
        if (Test.isRunningTest() && mockGoLiveDate != null) {
            return mockGoLiveDate;
        }

        try {
            High_Value_Claim_Setting__mdt setting = High_Value_Claim_Setting__mdt.getInstance('Default');
            if (setting != null) {
                return setting.Go_Live_Date__c;
            }
        } catch (Exception ex) {
            System.debug(LoggingLevel.WARN, 'HighValueClaimApprovalService: Could not load go live date. Error: ' + ex.getMessage());
        }

        return null;
    }

    /**
     * @description BEFORE INSERT / BEFORE UPDATE validation.
     *              Blocks Claim Items from moving to 'Approved to Pay' or 'Paid'
     *              if the parent Claim High-Value Approval Status is 'Pending' or 'Rejected'.
     */
    public static void validatePaymentBlocked(
        List<ClaimItem> newItems,
        Map<Id, ClaimItem> oldMap
    ) {
        if (newItems == null || newItems.isEmpty()) {
            return;
        }

        Set<Id> claimIdsToCheck = new Set<Id>();
        List<ClaimItem> itemsAttemptingPayment = new List<ClaimItem>();

        for (ClaimItem ci : newItems) {
            if (ci.ClaimId == null) {
                continue;
            }

            Boolean isNew = (oldMap == null);
            ClaimItem oldItem = isNew ? null : oldMap.get(ci.Id);

            Boolean isTargetPaymentStatus = (ci.Status__c == STATUS_APPROVED_TO_PAY || ci.Status__c == STATUS_PAID);
            Boolean statusChanged = isNew || (oldItem != null && oldItem.Status__c != ci.Status__c);

            if (isTargetPaymentStatus && statusChanged) {
                claimIdsToCheck.add(ci.ClaimId);
                itemsAttemptingPayment.add(ci);
            }
        }

        if (claimIdsToCheck.isEmpty()) {
            return;
        }

        Date goLiveDate = getGoLiveDate();

        Map<Id, Claim> claimsMap = new Map<Id, Claim>([
            SELECT
                Id,
                High_Value_Approval_Status__c,
                CreatedDate
            FROM Claim
            WHERE Id IN :claimIdsToCheck
        ]);

        for (ClaimItem ci : itemsAttemptingPayment) {
            Claim parent = claimsMap.get(ci.ClaimId);
            if (parent == null) {
                continue;
            }

            // Exclude claims created prior to Go-Live
            if (goLiveDate != null && parent.CreatedDate != null && parent.CreatedDate.date() < goLiveDate) {
                continue;
            }

            String approvalStatus = parent.High_Value_Approval_Status__c;

            if (approvalStatus == APPROVAL_STATUS_PENDING) {
                ci.addError(
                    'Payment is blocked. This claim requires High-Value Approval ($15,000+) and is currently Pending manager review.'
                );
            } else if (approvalStatus == APPROVAL_STATUS_REJECTED) {
                ci.addError(
                    'Payment is blocked. High-Value Approval for this claim was Rejected. Please modify, deny, or cancel items to resubmit.'
                );
            }
        }
    }

    /**
     * @description AFTER INSERT / AFTER UPDATE evaluation.
     *              Recalculates qualifying Claim Item totals (Requested, Authorized, Approved to Pay, Paid)
     *              when an item moves into Authorized, moves between qualifying/excluded statuses
     *              (e.g., Denied/Cancelled/Closed), or changes NetClaim__c.
     */
    public static void evaluateHighValueApproval(
        List<ClaimItem> newItems,
        Map<Id, ClaimItem> oldMap
    ) {
        if (newItems == null || newItems.isEmpty()) {
            return;
        }

        Set<Id> claimIdsToEvaluate = new Set<Id>();
        Set<Id> claimsWithAuthorizationTrigger = new Set<Id>();

        for (ClaimItem ci : newItems) {
            if (ci.ClaimId == null) {
                continue;
            }

            Boolean isNew = (oldMap == null);
            ClaimItem oldItem = isNew ? null : oldMap.get(ci.Id);

            Boolean becameAuthorized = isNew
                ? (ci.Status__c == STATUS_AUTHORIZED)
                : (ci.Status__c == STATUS_AUTHORIZED && oldItem.Status__c != STATUS_AUTHORIZED);

            Boolean authorizedAmountChanged = !isNew
                && ci.Status__c == STATUS_AUTHORIZED
                && oldItem.Status__c == STATUS_AUTHORIZED
                && ci.NetClaim__c != oldItem.NetClaim__c;

            Boolean statusChangedInOrOut = !isNew
                && oldItem.Status__c != ci.Status__c
                && (
                    oldItem.Status__c == STATUS_AUTHORIZED ||
                    (QUALIFYING_ITEM_STATUSES.contains(oldItem.Status__c) && EXCLUDED_ITEM_STATUSES.contains(ci.Status__c))
                );

            Boolean qualifyingAmountChanged = !isNew
                && ci.NetClaim__c != oldItem.NetClaim__c
                && QUALIFYING_ITEM_STATUSES.contains(ci.Status__c);

            if (becameAuthorized || authorizedAmountChanged || statusChangedInOrOut || qualifyingAmountChanged) {
                claimIdsToEvaluate.add(ci.ClaimId);
                if (
                    becameAuthorized ||
                    (authorizedAmountChanged && ci.NetClaim__c != null && (oldItem.NetClaim__c == null || ci.NetClaim__c > oldItem.NetClaim__c))
                ) {
                    claimsWithAuthorizationTrigger.add(ci.ClaimId);
                }
            }
        }

        if (claimIdsToEvaluate.isEmpty()) {
            return;
        }

        processClaimApprovalEvaluation(claimIdsToEvaluate, claimsWithAuthorizationTrigger);
    }

    /**
     * @description AFTER DELETE evaluation.
     *              Recalculates qualifying totals when Claim Items are deleted so Claims
     *              that drop below the threshold reset cleanly to Not Required.
     */
    public static void evaluateHighValueApprovalOnDelete(List<ClaimItem> oldItems) {
        if (oldItems == null || oldItems.isEmpty()) {
            return;
        }

        Set<Id> claimIdsToEvaluate = new Set<Id>();
        for (ClaimItem ci : oldItems) {
            if (ci.ClaimId != null) {
                claimIdsToEvaluate.add(ci.ClaimId);
            }
        }

        if (!claimIdsToEvaluate.isEmpty()) {
            processClaimApprovalEvaluation(claimIdsToEvaluate, new Set<Id>());
        }
    }

    /**
     * @description Core evaluation logic given a set of Claim IDs.
     */
    public static void processClaimApprovalEvaluation(Set<Id> claimIdsToEvaluate) {
        processClaimApprovalEvaluation(claimIdsToEvaluate, claimIdsToEvaluate);
    }

    /**
     * @description Core evaluation logic distinguishing authorization-driven submissions
     *              from reductions/denials/deletions.
     */
    public static void processClaimApprovalEvaluation(
        Set<Id> claimIdsToEvaluate,
        Set<Id> claimsWithAuthorizationTrigger
    ) {
        if (claimIdsToEvaluate == null || claimIdsToEvaluate.isEmpty()) {
            return;
        }

        Date goLiveDate = getGoLiveDate();
        Decimal threshold = getThreshold();

        Map<Id, Claim> claimsMap = new Map<Id, Claim>([
            SELECT
                Id,
                Name,
                High_Value_Approval_Status__c,
                High_Value_Approved_Amount__c,
                High_Value_Approved_By__c,
                High_Value_Approved_Date__c,
                Approval_Total__c,
                CreatedDate
            FROM Claim
            WHERE Id IN :claimIdsToEvaluate
        ]);

        // Calculate Approval Total by aggregating qualifying items
        Map<Id, Decimal> qualifyingTotalByClaim = new Map<Id, Decimal>();

        for (AggregateResult ar : [
            SELECT
                ClaimId,
                SUM(NetClaim__c) totalNetClaim
            FROM ClaimItem
            WHERE ClaimId IN :claimIdsToEvaluate
            AND Status__c IN :QUALIFYING_ITEM_STATUSES
            GROUP BY ClaimId
        ]) {
            Id claimId = (Id) ar.get('ClaimId');
            Decimal total = (Decimal) ar.get('totalNetClaim');
            qualifyingTotalByClaim.put(claimId, total != null ? total : 0);
        }

        Set<Id> claimsWithAuthorizedItems = new Set<Id>();
        for (AggregateResult ar : [
            SELECT ClaimId
            FROM ClaimItem
            WHERE ClaimId IN :claimIdsToEvaluate
            AND Status__c = :STATUS_AUTHORIZED
            GROUP BY ClaimId
        ]) {
            claimsWithAuthorizedItems.add((Id) ar.get('ClaimId'));
        }

        List<Claim> claimsToUpdate = new List<Claim>();
        Map<Id, String> priorStatusBySubmittedClaim = new Map<Id, String>();

        for (Id claimId : claimIdsToEvaluate) {
            Claim claimRec = claimsMap.get(claimId);
            if (claimRec == null) {
                continue;
            }

            // Exclude historical claims created before go-live
            if (goLiveDate != null && claimRec.CreatedDate != null && claimRec.CreatedDate.date() < goLiveDate) {
                continue;
            }

            Decimal total = qualifyingTotalByClaim.containsKey(claimId)
                ? qualifyingTotalByClaim.get(claimId)
                : 0;

            Decimal approvedAmount = (claimRec.High_Value_Approved_Amount__c != null)
                ? claimRec.High_Value_Approved_Amount__c
                : 0;

            String currentStatus = claimRec.High_Value_Approval_Status__c;
            Boolean hasAuthTrigger = (claimsWithAuthorizationTrigger != null && claimsWithAuthorizationTrigger.contains(claimId));
            Boolean hasAuthorizedItems = claimsWithAuthorizedItems.contains(claimId);

            if (total >= threshold) {
                // Must be submitted if triggered by Authorization/increase when not already approved for this amount,
                // OR if a previously Rejected claim was modified while Authorized items >= threshold remain.
                Boolean shouldSubmitFromAuth = hasAuthTrigger && ((currentStatus != APPROVAL_STATUS_APPROVED) || (total > approvedAmount));
                Boolean shouldResubmitRejected = (currentStatus == APPROVAL_STATUS_REJECTED) && hasAuthorizedItems;

                if (shouldSubmitFromAuth || shouldResubmitRejected) {
                    if (currentStatus != APPROVAL_STATUS_PENDING) {
                        claimsToUpdate.add(new Claim(
                            Id = claimId,
                            Approval_Total__c = total,
                            High_Value_Approval_Status__c = APPROVAL_STATUS_PENDING
                        ));
                        priorStatusBySubmittedClaim.put(claimId, currentStatus);
                    } else if (claimRec.Approval_Total__c != total) {
                        claimsToUpdate.add(new Claim(
                            Id = claimId,
                            Approval_Total__c = total
                        ));
                    }
                } else {
                    if (claimRec.Approval_Total__c != total) {
                        claimsToUpdate.add(new Claim(
                            Id = claimId,
                            Approval_Total__c = total
                        ));
                    }
                }
            } else {
                // Total is below $15,000 threshold (e.g., item denied, cancelled, closed, deleted, or reduced).
                // Reset to Not Required and clear stale approval fields so remaining lines can be paid.
                if (
                    currentStatus != APPROVAL_STATUS_NOT_REQUIRED ||
                    claimRec.Approval_Total__c != total ||
                    claimRec.High_Value_Approved_Amount__c != null
                ) {
                    claimsToUpdate.add(new Claim(
                        Id = claimId,
                        Approval_Total__c = total,
                        High_Value_Approval_Status__c = APPROVAL_STATUS_NOT_REQUIRED,
                        High_Value_Approved_Amount__c = null,
                        High_Value_Approved_By__c = null,
                        High_Value_Approved_Date__c = null
                    ));
                }
            }
        }

        if (!claimsToUpdate.isEmpty()) {
            update claimsToUpdate;
        }

        if (!priorStatusBySubmittedClaim.isEmpty()) {
            List<Claim> revertClaims = new List<Claim>();
            for (Id claimId : priorStatusBySubmittedClaim.keySet()) {
                Boolean submitted = submitClaimForApproval(claimId, qualifyingTotalByClaim.get(claimId));
                if (!submitted && !(Test.isRunningTest() && bypassApprovalProcessSubmissionInTest)) {
                    revertClaims.add(new Claim(
                        Id = claimId,
                        High_Value_Approval_Status__c = priorStatusBySubmittedClaim.get(claimId)
                    ));
                }
            }
            if (!revertClaims.isEmpty()) {
                isProcessingClaimApprovalUpdates = true;
                try {
                    update revertClaims;
                } finally {
                    isProcessingClaimApprovalUpdates = false;
                }
            }
        }
    }

    /**
     * @description Submits the claim to the High-Value Approval Process.
     * @return true if submitted (or already locked in approval), false if submission failed.
     */
    public static Boolean submitClaimForApproval(Id claimId, Decimal totalAmount) {
        if (Test.isRunningTest() && bypassApprovalProcessSubmissionInTest) {
            return true;
        }

        Boolean isLocked = false;
        try {
            isLocked = Approval.isLocked(claimId);
        } catch (Exception ex) {
            // "Apex approval lock/unlock api preference not enabled" in org
            isLocked = false;
        }

        if (isLocked) {
            System.debug(LoggingLevel.INFO, 'Claim ' + claimId + ' is already locked in an approval process.');
            return true;
        }

        try {
            Approval.ProcessSubmitRequest req = new Approval.ProcessSubmitRequest();
            req.setComments(
                'Auto-submitted for High-Value Approval. Qualifying Claim Items total: $' +
                (totalAmount != null ? totalAmount.setScale(2).format() : '0.00')
            );
            req.setObjectId(claimId);
            Approval.ProcessResult result = Approval.process(req);

            if (!result.isSuccess()) {
                System.debug(LoggingLevel.ERROR, 'Approval submission failed for claim ' + claimId + ': ' + result.getErrors());
                return false;
            }
            return true;
        } catch (Exception ex) {
            System.debug(LoggingLevel.ERROR, 'Exception while submitting Claim for approval: ' + ex.getMessage());
            return false;
        }
    }

    /**
     * @description Helper to record an approval or rejection decision.
     */
    public static void recordApprovalDecision(
        Id claimId,
        String decisionStatus,
        Id approverUserId,
        Decimal approvedAmount
    ) {
        if (claimId == null) {
            return;
        }

        Claim claimRec = new Claim(
            Id = claimId,
            High_Value_Approval_Status__c = decisionStatus
        );

        if (decisionStatus == APPROVAL_STATUS_APPROVED) {
            claimRec.High_Value_Approved_Amount__c = approvedAmount;
            claimRec.High_Value_Approved_By__c = approverUserId;
            claimRec.High_Value_Approved_Date__c = System.now();
        }

        isProcessingClaimApprovalUpdates = true;
        try {
            update claimRec;
        } finally {
            isProcessingClaimApprovalUpdates = false;
        }
    }

    private static Boolean isProcessingClaimApprovalUpdates = false;

    /**
     * @description AFTER UPDATE trigger handler on Claim.
     *              Detects transitions to Approved or Rejected, stamps audit fields,
     *              and sends decision notification emails to the approval submitter.
     */
    public static void handleClaimAfterUpdate(
        List<Claim> newClaims,
        Map<Id, Claim> oldClaimMap
    ) {
        if (isProcessingClaimApprovalUpdates || newClaims == null || oldClaimMap == null) {
            return;
        }

        List<Claim> claimsToStamp = new List<Claim>();
        Set<Id> claimsNeedingEmail = new Set<Id>();

        for (Claim newClaim : newClaims) {
            Claim oldClaim = oldClaimMap.get(newClaim.Id);
            if (oldClaim == null) {
                continue;
            }

            if (oldClaim.High_Value_Approval_Status__c != newClaim.High_Value_Approval_Status__c) {
                if (newClaim.High_Value_Approval_Status__c == APPROVAL_STATUS_APPROVED) {
                    claimsNeedingEmail.add(newClaim.Id);
                    claimsToStamp.add(newClaim);
                } else if (newClaim.High_Value_Approval_Status__c == APPROVAL_STATUS_REJECTED) {
                    claimsNeedingEmail.add(newClaim.Id);
                }
            }
        }

        if (!claimsToStamp.isEmpty()) {
            stampApprovalFields(claimsToStamp);
        }

        if (!claimsNeedingEmail.isEmpty()) {
            sendDecisionEmails(claimsNeedingEmail);
        }
    }

    private static void stampApprovalFields(List<Claim> claimsToStamp) {
        if (claimsToStamp == null || claimsToStamp.isEmpty()) {
            return;
        }
        isProcessingClaimApprovalUpdates = true;
        try {
            List<Claim> updates = new List<Claim>();
            for (Claim c : claimsToStamp) {
                Decimal amount = 0;
                try {
                    if (c.Approval_Total__c != null) {
                        amount = c.Approval_Total__c;
                    } else if (c.High_Value_Approved_Amount__c != null && c.High_Value_Approved_Amount__c > 0) {
                        amount = c.High_Value_Approved_Amount__c;
                    }
                } catch (Exception ex) {
                    amount = 0;
                }
                Claim upd = new Claim(
                    Id = c.Id,
                    High_Value_Approved_Date__c = System.now(),
                    High_Value_Approved_By__c = UserInfo.getUserId(),
                    High_Value_Approved_Amount__c = amount
                );
                updates.add(upd);
            }
            update updates;
        } catch (Exception ex) {
            System.debug(LoggingLevel.ERROR, 'Failed to stamp approval fields on Claim: ' + ex.getMessage());
        } finally {
            isProcessingClaimApprovalUpdates = false;
        }
    }

    public static void sendDecisionEmails(Set<Id> claimIds) {
        if (claimIds == null || claimIds.isEmpty()) {
            return;
        }

        try {
            List<EmailTemplate> templates = [
                SELECT Id 
                FROM EmailTemplate 
                WHERE DeveloperName = 'High_Value_Claim_Decision_Submitter' 
                LIMIT 1
            ];

            if (templates.isEmpty()) {
                System.debug(LoggingLevel.WARN, 'High_Value_Claim_Decision_Submitter template not found.');
                return;
            }
            Id templateId = templates[0].Id;

            // Find latest submitter for each claim
            Map<Id, Id> claimToSubmitter = new Map<Id, Id>();
            for (ProcessInstance pi : [
                SELECT Id, TargetObjectId, SubmittedById 
                FROM ProcessInstance 
                WHERE TargetObjectId IN :claimIds 
                ORDER BY CreatedDate DESC
            ]) {
                if (!claimToSubmitter.containsKey(pi.TargetObjectId)) {
                    claimToSubmitter.put(pi.TargetObjectId, pi.SubmittedById);
                }
            }

            // Fallback to Claim Owner or Creator if ProcessInstance not found
            Map<Id, Claim> claimsMap = new Map<Id, Claim>([
                SELECT Id, OwnerId, CreatedById 
                FROM Claim 
                WHERE Id IN :claimIds
            ]);

            List<Messaging.SingleEmailMessage> emailsToSend = new List<Messaging.SingleEmailMessage>();

            for (Id claimId : claimIds) {
                Id recipientUserId = claimToSubmitter.get(claimId);
                if (recipientUserId == null && claimsMap.containsKey(claimId)) {
                    recipientUserId = claimsMap.get(claimId).CreatedById;
                }

                if (recipientUserId != null) {
                    Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
                    mail.setTemplateId(templateId);
                    mail.setTargetObjectId(recipientUserId);
                    mail.setWhatId(claimId);
                    mail.setSaveAsActivity(false);
                    emailsToSend.add(mail);
                }
            }

            if (!emailsToSend.isEmpty()) {
                Messaging.sendEmail(emailsToSend, false);
            }
        } catch (Exception ex) {
            System.debug(LoggingLevel.ERROR, 'Failed to send approval decision emails: ' + ex.getMessage());
        }
    }

    /**
     * @description Validates whether a user belongs to the Adjuster and CSR Management profile.
     */
    public static Boolean isAuthorizedManager(Id userId) {
        if (userId == null) {
            return false;
        }

        List<User> users = [
            SELECT Id, Profile.Name
            FROM User
            WHERE Id = :userId
            LIMIT 1
        ];

        if (users.isEmpty()) {
            return false;
        }

        String profileName = users[0].Profile.Name;
        return profileName == REQUIRED_PROFILE_NAME || profileName == 'System Administrator';
    }
}
