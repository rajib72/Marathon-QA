/**
* Sends eligible Notification Outbox events to the
* Marathon Connect application webhook.
*
* Standard events are sent one request per outbox record.
*
* CONTRACT_EXPIRY_REMINDER_90 events are grouped into one request
* per Queueable execution while preserving duplicate customer IDs.
*
* Reservations and HTTP dispatch run in separate transactions.
* Retry and recovery dispatch are disabled for this release.
* Failures require reconciliation before an approved retry.
*/
public without sharing class NotificationWebhookDispatcher
implements Queueable, Database.AllowsCallouts {
    
    private static final String STATUS_PENDING =
        'Pending';
    
    private static final String STATUS_DELIVERED =
        'Delivered';
    
    private static final String STATUS_FAILED =
        'Failed';

    private static final String STATUS_PROCESSING = 'Processing';
    private static final String STATUS_RETRY_PENDING = 'Retry Pending';
    // Enable after confirming Marathon's HTTP 429 response means no acceptance.
    private static final Boolean AUTO_RETRY_RATE_LIMIT = false;
    // Recovery and retries are out of scope for this release, including
    // previously marked Retry Pending rows. Failure handling is unchanged.
    private static final Boolean ENABLE_SCHEDULED_RETRY_DISPATCH = false;
    private static final Integer MAX_AUTOMATIC_ATTEMPTS = 3;
    private static final Integer RETRY_DELAY_HOURS = 1;
    private static final Integer MAX_STANDARD_CALLOUTS = 10;
    private static final Integer PENDING_RECOVERY_HOURS = 24;

    // Enable only after reconciling historical Pending records in QA.
    private static final Boolean RECOVER_OLD_PENDING = false;
    
    /*
* Contract and Finance notifications are dispatched through
* the scheduled noon process rather than in real time.
*
* Initial Claim and Policy Reminder events use explicit-ID dispatch.
* Scheduled retry dispatch remains disabled for this release.
*/
    private static final Set<String> SCHEDULED_NOTIFICATION_CATEGORIES =
        new Set<String>{
            'Policy',
                'Finance'
                };
                    
                    private static final String REMINDER_EVENT_CODE =
                    'CONTRACT_EXPIRY_REMINDER_90';
    
    private static final Integer CALLOUT_TIMEOUT_MS =
        10000;
    
    private static final Integer MAX_LONG_TEXT_LENGTH =
        32768;
    
    private List<Id> outboxRecordIds;
    
    private Boolean scheduledPendingMode = false;
    private Datetime scheduledCutoff;
    private Datetime scheduledCursorCreatedDate;
    private Id scheduledCursorRecordId;

    // A reserved worker is the only phase allowed to make callouts.
    private List<Id> reservedRecordIds;
    private Datetime reservationTime;
    private Boolean hasContinuation = false;
    /**
* Creates a dispatcher for explicitly supplied outbox records.
*
* Explicit IDs reduce the possibility of two Queueable jobs
* selecting the same general Pending records.
*/
    public NotificationWebhookDispatcher(
        List<Id> outboxRecordIds
    ) {
        this.outboxRecordIds =
            normalizeRecordIds(outboxRecordIds);
        
        this.scheduledPendingMode = false;
    }
    
    /**
* Creates a scheduled dispatcher that processes eligible Pending
* Policy/Finance events and due retries up to one fixed cutoff.
*
* The same cutoff is carried through all chained Queueables so
* records created after the noon run begins are never picked up
* during that day's processing.
*/
    private NotificationWebhookDispatcher(
        Datetime scheduledCutoff,
        Datetime scheduledCursorCreatedDate,
        Id scheduledCursorRecordId
    ) {
        if (scheduledCutoff == null) {
            throw new IllegalArgumentException(
                'scheduledCutoff is required.'
            );
        }
        
        this.outboxRecordIds = new List<Id>();
        this.scheduledPendingMode = true;
        this.scheduledCutoff = scheduledCutoff;
        this.scheduledCursorCreatedDate =
            scheduledCursorCreatedDate;
        this.scheduledCursorRecordId =
            scheduledCursorRecordId;
    }
    
    /**
* Enqueues the dispatcher only when at least one record ID exists.
*/
    public static Id enqueue(
        List<Id> outboxRecordIds
    ) {
        List<Id> normalizedIds =
            normalizeRecordIds(outboxRecordIds);
        
        if (normalizedIds.isEmpty()) {
            return null;
        }
        
        return System.enqueueJob(
            new NotificationWebhookDispatcher(
                normalizedIds
            )
        );
    }
    
    /**
* Starts the scheduled noon dispatch for Pending Policy and
* Finance notifications and due standard retries.
*
* scheduledCutoff represents the fixed boundary for the entire
* Queueable chain.
*/
  public static Id enqueueScheduledPolicyFinanceEvents(
        Datetime scheduledCutoff
    ) {
        if (scheduledCutoff == null) {
            throw new IllegalArgumentException(
                'scheduledCutoff is required.'
            );
        }
        
        return System.enqueueJob(
            new NotificationWebhookDispatcher(
                scheduledCutoff,
                null,
                null
            )
        );
    }
    
    public void execute(QueueableContext context) {
        if (!NotificationIntegrationConfigService.isIntegrationEnabled()) {
            // A previously reserved worker stays Processing for review.
            return;
        }

        if (reservedRecordIds != null && !reservedRecordIds.isEmpty()) {
            executeReservedDispatch(context);
        } else if (scheduledPendingMode) {
            executeScheduledPolicyFinanceDispatch(context);
        } else if (outboxRecordIds != null && !outboxRecordIds.isEmpty()) {
            executeExplicitIdDispatch(context);
        }
    }

    /**
     * Selects explicit Pending events for real-time Claims and reminders.
     * Keeps the configured reminder group size and caps standard callouts.
     */
    private void executeExplicitIdDispatch(QueueableContext context) {
        Integer maximumEvents =
            NotificationIntegrationConfigService.getMaximumEventsPerDispatch();
        RecordIdPartition partition = partitionRecordIds(
            outboxRecordIds, maximumEvents
        );
        List<Id> candidates = new List<Id>();
        List<Id> remainingIds = new List<Id>();
        Integer standardCount = 0;

        for (Notification_Outbox__c row :
            queryPendingOutboxRecords(partition.currentRecordIds)) {
            if (equalsIgnoreCase(row.Event_Code__c, REMINDER_EVENT_CODE)) {
                candidates.add(row.Id);
            } else if (standardCount < MAX_STANDARD_CALLOUTS) {
                candidates.add(row.Id);
                standardCount++;
            } else {
                remainingIds.add(row.Id);
            }
        }
        remainingIds.addAll(partition.remainingRecordIds);

        NotificationWebhookDispatcher worker =
            new NotificationWebhookDispatcher(remainingIds);
        worker.hasContinuation = !remainingIds.isEmpty();
        reserveAndEnqueue(candidates, worker, false);
    }

    /**
     * Selects scheduled Pending Policy/Finance events and explicitly
     * approved, due standard retries. The original cutoff is retained.
     */
    private void executeScheduledPolicyFinanceDispatch(
        QueueableContext context
    ) {
        Integer maximumEvents = Math.min(
            NotificationIntegrationConfigService.getMaximumEventsPerDispatch(),
            MAX_STANDARD_CALLOUTS
        );
        List<Notification_Outbox__c> rows =
            queryScheduledPendingOutboxRecords(
                scheduledCutoff, scheduledCursorCreatedDate,
                scheduledCursorRecordId, maximumEvents
            );
        if (rows.isEmpty()) return;

        List<Id> candidates = new List<Id>();
        for (Notification_Outbox__c row : rows) candidates.add(row.Id);
        Notification_Outbox__c lastRow = rows[rows.size() - 1];
        NotificationWebhookDispatcher worker =
            new NotificationWebhookDispatcher(
                scheduledCutoff, lastRow.CreatedDate, lastRow.Id
            );
        worker.hasContinuation = rows.size() == maximumEvents;
        reserveAndEnqueue(candidates, worker, true);
    }

    /**
     * Reserve under row locks, rechecking eligibility after lock acquisition.
     * No HTTP callout is made in this transaction. If update/enqueue fails,
     * the reservation rolls back. Never automatically reclaim Processing.
     */
    private static void reserveAndEnqueue(
        List<Id> candidateIds,
        NotificationWebhookDispatcher worker,
        Boolean scheduled
    ) {
        List<Notification_Outbox__c> reservations =
            new List<Notification_Outbox__c>();
        Datetime nowValue = System.now();
        Datetime stamp = Datetime.newInstanceGmt(
            nowValue.yearGmt(), nowValue.monthGmt(), nowValue.dayGmt(),
            nowValue.hourGmt(), nowValue.minuteGmt(), nowValue.secondGmt()
        );

        if (!candidateIds.isEmpty()) {
            // Query by ID only so eligibility is evaluated after acquiring locks.
            for (Notification_Outbox__c row : [
                SELECT Id, Status__c, Event_Code__c, Notification_Category__c,
                       CreatedDate, Next_Retry_At__c, Attempt_Count__c,
                       Delivered_At__c
                FROM Notification_Outbox__c
                WHERE Id IN :candidateIds
                FOR UPDATE
            ]) {
                if (row.Delivered_At__c != null) continue;
                Boolean eligible = scheduled
                    ? isEligibleScheduled(row, worker.scheduledCutoff)
                    : isUnattemptedPending(row);
                if (!eligible) continue;

                reservations.add(new Notification_Outbox__c(
                    Id = row.Id,
                    Status__c = STATUS_PROCESSING,
                    Processing_Started_At__c = stamp
                ));
            }
        }

        if (reservations.isEmpty()) {
            worker.enqueueContinuation();
            return;
        }
        // All-or-none DML; the sending job is queued in the same transaction.
        update reservations;
        worker.reservationTime = stamp;
        worker.reservedRecordIds = new List<Id>();
        for (Notification_Outbox__c row : reservations) {
            worker.reservedRecordIds.add(row.Id);
        }
        System.enqueueJob(worker);
    }

    private static Boolean isUnattemptedPending(Notification_Outbox__c row) {
        return row.Status__c == STATUS_PENDING &&
            row.Delivered_At__c == null &&
            (row.Attempt_Count__c == null || row.Attempt_Count__c == 0);
    }

    private static Boolean isEligibleScheduled(
        Notification_Outbox__c row, Datetime cutoff
    ) {
        if (cutoff == null || row.CreatedDate > cutoff ||
            row.Delivered_At__c != null) return false;
        if (isUnattemptedPending(row)) {
            if (SCHEDULED_NOTIFICATION_CATEGORIES.contains(
                row.Notification_Category__c)) return true;
            return RECOVER_OLD_PENDING &&
                row.CreatedDate <= cutoff.addHours(-PENDING_RECOVERY_HOURS);
        }
        // A reminder is a group request, not an independently replayable row.
        return ENABLE_SCHEDULED_RETRY_DISPATCH &&
            row.Status__c == STATUS_RETRY_PENDING &&
            !equalsIgnoreCase(row.Event_Code__c, REMINDER_EVENT_CODE) &&
            row.Next_Retry_At__c != null && row.Next_Retry_At__c <= cutoff &&
            (row.Attempt_Count__c == null || row.Attempt_Count__c < 999);
    }

    /**
     * Separate callout transaction. No DML before the HTTP requests.
     * Status and reservation stamp must still match this worker.
     */
    private void executeReservedDispatch(QueueableContext context) {
        List<Notification_Outbox__c> rows = queryReservedOutboxRecords(
            reservedRecordIds, reservationTime
        );
        if (!rows.isEmpty()) {
            dispatchCurrentRecords(rows, context.getJobId());
        }
        enqueueContinuation();
    }

    private void enqueueContinuation() {
        if (!hasContinuation) return;
        if (scheduledPendingMode) {
            System.enqueueJob(new NotificationWebhookDispatcher(
                scheduledCutoff, scheduledCursorCreatedDate,
                scheduledCursorRecordId
            ));
        } else if (outboxRecordIds != null && !outboxRecordIds.isEmpty()) {
            System.enqueueJob(new NotificationWebhookDispatcher(outboxRecordIds));
        }
    }

    /**
* Sends all records selected for the current Queueable execution.
*/
    private static void dispatchCurrentRecords(
        List<Notification_Outbox__c>
        outboxRecords,
        Id queueableJobId
    ) {
        Datetime attemptTime = System.now();
        
        String endpoint;
        
        try {
            endpoint =
                NotificationIntegrationConfigService.getCalloutEndpoint();
        } catch (Exception ex) {
            markAllAsConfigurationFailure(
                outboxRecords,
                attemptTime,
                ex
            );
            
            saveOutboxUpdates(
                outboxRecords,
                queueableJobId
            );
            
            return;
        }
        
        List<Notification_Outbox__c>
            reminderRecords =
            new List<
            Notification_Outbox__c
            >();
        
        for (
            Notification_Outbox__c outboxRecord :
            outboxRecords
        ) {
            if (
                equalsIgnoreCase(
                    outboxRecord.Event_Code__c,
                    REMINDER_EVENT_CODE
                )
            ) {
                reminderRecords.add(outboxRecord);
                continue;
            }
            
            dispatchStandardEvent(
                outboxRecord,
                endpoint,
                attemptTime
            );
        }
        
        if (!reminderRecords.isEmpty()) {
            dispatchReminderEvents(
                reminderRecords,
                endpoint,
                attemptTime
            );
        }
        
        saveOutboxUpdates(
            outboxRecords,
            queueableJobId
        );
    }
    
    /**
* Sends one standard Claim, Contract, or Finance event.
*/
    private static void dispatchStandardEvent(
        Notification_Outbox__c outboxRecord,
        String endpoint,
        Datetime attemptTime
    ) {
        initializeAttempt(
            outboxRecord,
            attemptTime
        );
        
        if (
            String.isBlank(
                outboxRecord.Request_Payload__c
            )
        ) {
            applyFailure(
                outboxRecord,
                new DispatchResult(
                    false,
                    null,
                    null,
                    'Configuration',
                    'Request_Payload__c is blank for event ' +
                    outboxRecord.Event_Code__c +
                    '. Outbox record Id: ' +
                    outboxRecord.Id +
                    '.'
                ),
                attemptTime
            );
            
            return;
        }
        
        DispatchResult result =
            sendWebhookRequest(
                endpoint,
                outboxRecord.Request_Payload__c
            );
        
        applyDispatchResult(
            outboxRecord,
            result,
            attemptTime
        );
    }
    
    /**
* Sends one grouped reminder request for the current Queueable
* execution.
*
* One customer ID is added for every qualifying outbox record.
* Duplicate customer IDs are intentionally preserved.
*/
    private static void dispatchReminderEvents(
        List<Notification_Outbox__c>
        reminderRecords,
        String endpoint,
        Datetime attemptTime
    ) {
        List<Id> customerIds = new List<Id>();
        
        List<Notification_Outbox__c>
            validReminderRecords =
            new List<
            Notification_Outbox__c
            >();
        
        Datetime reminderEventTime;
        
        for (
            Notification_Outbox__c reminderRecord :
            reminderRecords
        ) {
            initializeAttempt(
                reminderRecord,
                attemptTime
            );
            
            if (reminderRecord.Customer__c == null) {
                applyFailure(
                    reminderRecord,
                    new DispatchResult(
                        false,
                        null,
                        null,
                        'Customer Mapping',
                        'Customer__c is blank for reminder ' +
                        'outbox record ' +
                        reminderRecord.Id +
                        '.'
                    ),
                    attemptTime
                );
                
                continue;
            }
            
            customerIds.add(
                reminderRecord.Customer__c
            );
            
            validReminderRecords.add(
                reminderRecord
            );
            
            if (
                reminderEventTime == null ||
                (
                    reminderRecord.Event_Time__c != null &&
                    reminderRecord.Event_Time__c <
                    reminderEventTime
                )
            ) {
                reminderEventTime =
                    reminderRecord.Event_Time__c;
            }
        }
        
        if (validReminderRecords.isEmpty()) {
            return;
        }
        
        if (reminderEventTime == null) {
            reminderEventTime = attemptTime;
        }
        
        String requestBody;
        
        try {
            NotificationWebhookPayload payload =
                NotificationWebhookPayload.forContractExpiryReminder(
                    customerIds,
                    reminderEventTime
                );
            
            requestBody = payload.toJson();
        } catch (Exception ex) {
            DispatchResult payloadFailure =
                new DispatchResult(
                    false,
                    null,
                    null,
                    'Validation',
                    'Unable to build the grouped contract ' +
                    'expiry reminder payload. Message: ' +
                    ex.getMessage()
                );
            
            for (
                Notification_Outbox__c
                reminderRecord :
                validReminderRecords
            ) {
                applyFailure(
                    reminderRecord,
                    payloadFailure,
                    attemptTime
                );
            }
            
            return;
        }
        
        DispatchResult result =
            sendWebhookRequest(
                endpoint,
                requestBody
            );
        
        /*
* All outbox records represented in the same reminder
* request receive the same delivery result.
*/
        for (
            Notification_Outbox__c reminderRecord :
            validReminderRecords
        ) {
            /*
* Store the actual grouped request snapshot against
* every participating reminder outbox record.
*/
            reminderRecord.Request_Payload__c =
                truncateValue(
                    requestBody,
                    MAX_LONG_TEXT_LENGTH
                );
            
            applyDispatchResult(
                reminderRecord,
                result,
                attemptTime
            );
        }
    }
    
    /**
* Executes the HTTP POST callout.
*
* X-Webhook-Key is injected through the External Credential.
*/
    private static DispatchResult sendWebhookRequest(
        String endpoint,
        String requestBody
    ) {
        try {
            HttpRequest request = new HttpRequest();
            
            request.setEndpoint(endpoint);
            request.setMethod('POST');
            
            request.setHeader(
                'Content-Type',
                'application/json'
            );
            
            request.setHeader(
                'Accept',
                'application/json, text/plain'
            );
            
            request.setTimeout(
                CALLOUT_TIMEOUT_MS
            );
            
            request.setBody(requestBody);
            
            HttpResponse response =
                new Http().send(request);
            
            Integer statusCode =
               response.getStatusCode();
            
            String responseBody =
               response.getBody();
            
            if (
                NotificationIntegrationConfigService.isSuccessfulStatusCode(
                    statusCode
                )
            ) {
                return new DispatchResult(
                    true,
                    statusCode,
                    responseBody,
                    null,
                    null
                );
            }
            
            return new DispatchResult(
                false,
                statusCode,
                responseBody,
                classifyHttpFailure(statusCode),
                buildHttpErrorMessage(
                    statusCode,
                    responseBody
                )
            );
        } catch (CalloutException ex) {
            return new DispatchResult(
                false,
                null,
                null,
                isTimeoutException(ex)
                ? 'Timeout'
                : 'Unexpected Error',
                'Webhook callout failed. Message: ' +
                ex.getMessage()
            );
        } catch (Exception ex) {
            return new DispatchResult(
                false,
                null,
                null,
                'Unexpected Error',
                'Unexpected webhook dispatch failure. ' +
                'Message: ' +
                ex.getMessage() +
                ', Line: ' +
                ex.getLineNumber()
            );
        }
    }
    
    private static void initializeAttempt(
        Notification_Outbox__c outboxRecord,
        Datetime attemptTime
    ) {
        Decimal previousAttemptCount =
            outboxRecord.Attempt_Count__c == null
            ? 0
            : outboxRecord.Attempt_Count__c;
        
        outboxRecord.Attempt_Count__c =
            previousAttemptCount + 1;
        
        outboxRecord.Processing_Started_At__c =
            attemptTime;
        
        outboxRecord.Last_Attempt_At__c =
            attemptTime;
    }
    
    private static void applyDispatchResult(
        Notification_Outbox__c outboxRecord,
        DispatchResult result,
        Datetime attemptTime
    ) {
        if (result.success) {
            applySuccess(
                outboxRecord,
                result,
                attemptTime
            );
        } else {
            applyFailure(
                outboxRecord,
                result,
                attemptTime
            );
        }
    }
    
    private static void applySuccess(
        Notification_Outbox__c outboxRecord,
        DispatchResult result,
        Datetime attemptTime
    ) {
        outboxRecord.Status__c =
            STATUS_DELIVERED;
        
        outboxRecord.Delivered_At__c =
            attemptTime;
        
        outboxRecord.HTTP_Status_Code__c =
            result.httpStatusCode;
        
        outboxRecord.Response_Body__c =
            truncateValue(
                result.responseBody,
                MAX_LONG_TEXT_LENGTH
            );
        
        outboxRecord.Failure_Type__c = null;
        outboxRecord.Error_Message__c = null;
        outboxRecord.Next_Retry_At__c = null;
    }
    
    private static void applyFailure(
        Notification_Outbox__c outboxRecord,
        DispatchResult result,
        Datetime attemptTime
    ) {
        outboxRecord.Status__c =
            STATUS_FAILED;
        
        outboxRecord.Delivered_At__c =
            null;
        
        outboxRecord.HTTP_Status_Code__c =
            result.httpStatusCode;
        
        outboxRecord.Response_Body__c =
            truncateValue(
                result.responseBody,
                MAX_LONG_TEXT_LENGTH
            );
        
        outboxRecord.Failure_Type__c =
            result.failureType;
        
        outboxRecord.Error_Message__c =
            truncateValue(
                result.errorMessage,
                MAX_LONG_TEXT_LENGTH
            );
        
        // Only a definite rate-limit rejection of a standard request
        // is automatically retried. Ambiguous failures and grouped reminders
        // require reconciliation with Marathon before another callout.
        if (AUTO_RETRY_RATE_LIMIT && result.httpStatusCode == 429 &&
            !equalsIgnoreCase(outboxRecord.Event_Code__c, REMINDER_EVENT_CODE) &&
            outboxRecord.Attempt_Count__c < MAX_AUTOMATIC_ATTEMPTS) {
            outboxRecord.Status__c = STATUS_RETRY_PENDING;
            outboxRecord.Next_Retry_At__c =
                attemptTime.addHours(RETRY_DELAY_HOURS);
        } else {
            outboxRecord.Next_Retry_At__c = null;
        }
    }
    
    private static void markAllAsConfigurationFailure(
        List<Notification_Outbox__c>
        outboxRecords,
        Datetime attemptTime,
        Exception ex
    ) {
        DispatchResult result =
            new DispatchResult(
                false,
                null,
                null,
                'Configuration',
                'Webhook configuration could not be resolved. ' +
                'Message: ' +
                ex.getMessage()
            );
        
        for (
            Notification_Outbox__c outboxRecord :
            outboxRecords
        ) {
            initializeAttempt(
                outboxRecord,
                attemptTime
            );
            
            applyFailure(
                outboxRecord,
                result,
                attemptTime
            );
        }
    }
    
    /**
* Uses partial-success DML so that one unexpected outbox validation
* problem does not prevent the other response results from saving.
*/
    private static void saveOutboxUpdates(
        List<Notification_Outbox__c>
        outboxRecords,
        Id queueableJobId
    ) {
        if (
            outboxRecords == null ||
            outboxRecords.isEmpty()
        ) {
            return;
        }
        
        Database.SaveResult[] saveResults =
            Database.update(
                outboxRecords,
                false
            );
        
        Boolean hasLoggingErrors = false;
        
        for (
            Integer index = 0;
            index < saveResults.size();
            index++
        ) {
            if (saveResults[index].isSuccess()) {
                continue;
            }
            
            for (
                Database.Error saveError :
                saveResults[index].getErrors()
            ) {
                hasLoggingErrors = true;
                
                QDX_Log.error(
                    'Unable to update notification outbox ' +
                    'after webhook dispatch. Queueable Job Id: ' +
                    queueableJobId +
                    ', Outbox Record Id: ' +
                    outboxRecords[index].Id +
                    ', Error: ' +
                    saveError.getMessage()
                );
            }
        }
        
        if (hasLoggingErrors) {
            QDX_Log.publish();
        }
    }
    
    private static List<Notification_Outbox__c> queryPendingOutboxRecords(
        List<Id> recordIds
    ) {
        if (recordIds == null || recordIds.isEmpty()) {
            return new List<Notification_Outbox__c>();
        }
        return [
            SELECT Id, Event_Code__c, CreatedDate
            FROM Notification_Outbox__c
            WHERE Id IN :recordIds AND Status__c = :STATUS_PENDING
            AND Delivered_At__c = NULL
            AND (Attempt_Count__c = NULL OR Attempt_Count__c = 0)
            ORDER BY CreatedDate ASC, Id ASC
        ];
    }

    private static List<Notification_Outbox__c> queryReservedOutboxRecords(
        List<Id> recordIds, Datetime stamp
    ) {
        return [
            SELECT Id, Event_Id__c, Event_Code__c, Event_Time__c,
                   Customer__c, Insurance_Policy__c, Claim__c,
                   Request_Payload__c, Status__c, Attempt_Count__c,
                   Processing_Started_At__c, Last_Attempt_At__c,
                   Next_Retry_At__c, Delivered_At__c, HTTP_Status_Code__c,
                   Response_Body__c, Error_Message__c, Failure_Type__c,
                   CreatedDate
            FROM Notification_Outbox__c
            WHERE Id IN :recordIds AND Status__c = :STATUS_PROCESSING
            AND Processing_Started_At__c = :stamp
            AND Delivered_At__c = NULL
            ORDER BY CreatedDate ASC, Id ASC
        ];
    }

    /**
     * Scheduled selection handles unattempted Pending Policy/Finance rows.
     * Retry and old-Pending recovery predicates are disabled in this release.
     * Failed, Delivered and actively reserved rows are not selected.
     */
    private static List<Notification_Outbox__c>
        queryScheduledPendingOutboxRecords(
            Datetime cutoff, Datetime cursorCreatedDate,
            Id cursorRecordId, Integer maximumEvents
        ) {
        if (cutoff == null) return new List<Notification_Outbox__c>();
        Integer safeMaximum = maximumEvents == null || maximumEvents <= 0
            ? MAX_STANDARD_CALLOUTS : Math.min(maximumEvents, MAX_STANDARD_CALLOUTS);
        Datetime recoveryCutoff = cutoff.addHours(-PENDING_RECOVERY_HOURS);
        // When recovery is disabled, the additional predicate is not included.
        String query = 'SELECT Id, CreatedDate FROM Notification_Outbox__c ' +
            'WHERE CreatedDate <= :cutoff AND Delivered_At__c = NULL AND (' +
            '(Status__c = :pendingStatus AND Notification_Category__c IN :categories ' +
            'AND (Attempt_Count__c = NULL OR Attempt_Count__c = 0))';
        if (ENABLE_SCHEDULED_RETRY_DISPATCH) {
            query += ' OR (Status__c = :retryStatus AND Event_Code__c != :reminderCode ' +
                'AND Next_Retry_At__c != NULL AND Next_Retry_At__c <= :cutoff ' +
                'AND (Attempt_Count__c = NULL OR Attempt_Count__c < 999))';
        }
        if (RECOVER_OLD_PENDING) {
            query += ' OR (Status__c = :pendingStatus AND CreatedDate <= :recoveryCutoff ' +
                'AND (Attempt_Count__c = NULL OR Attempt_Count__c = 0))';
        }
        query += ')';
        if (cursorCreatedDate != null && cursorRecordId != null) {
            query += ' AND (CreatedDate > :cursorCreatedDate OR ' +
                '(CreatedDate = :cursorCreatedDate AND Id > :cursorRecordId))';
        }
        query += ' ORDER BY CreatedDate ASC, Id ASC LIMIT :safeMaximum';
        String pendingStatus = STATUS_PENDING;
        String retryStatus = STATUS_RETRY_PENDING;
        String reminderCode = REMINDER_EVENT_CODE;
        Set<String> categories = SCHEDULED_NOTIFICATION_CATEGORIES;
        return Database.query(query);
    }

    private static RecordIdPartition partitionRecordIds(
        List<Id> allRecordIds,
        Integer maximumEvents
    ) {
        RecordIdPartition partition =
            new RecordIdPartition();
        
        Integer safeMaximum =
            maximumEvents == null ||
            maximumEvents <= 0
            ? 50
            : Math.min(maximumEvents, 100);
        
        for (
            Integer index = 0;
            index < allRecordIds.size();
            index++
        ) {
            if (index < safeMaximum) {
                partition.currentRecordIds.add(
                    allRecordIds[index]
                );
            } else {
                partition.remainingRecordIds.add(
                    allRecordIds[index]
                );
            }
        }
        
        return partition;
    }
    
    private static List<Id> normalizeRecordIds(
        List<Id> suppliedRecordIds
    ) {
        List<Id> result = new List<Id>();
        Set<Id> seenIds = new Set<Id>();
        
        if (suppliedRecordIds == null) {
            return result;
        }
        
        for (Id recordId : suppliedRecordIds) {
            if (
                recordId == null ||
                seenIds.contains(recordId)
            ) {
                continue;
            }
            
            seenIds.add(recordId);
            result.add(recordId);
        }
        
        return result;
    }
    
    private static String classifyHttpFailure(
        Integer statusCode
    ) {
        if (
            statusCode == 401 ||
            statusCode == 403
        ) {
            return 'Authentication';
        }
        
        if (statusCode == 429) {
            return 'Rate Limit';
        }
        
        if (
            statusCode != null &&
            statusCode >= 500
        ) {
            return 'Server Error';
        }
        
        if (
            statusCode == 404 ||
            statusCode == 405
        ) {
            return 'Configuration';
        }
        
        if (
            statusCode != null &&
            statusCode >= 400 &&
            statusCode < 500
        ) {
            return 'Validation';
        }
        
        return 'Unexpected Error';
    }
    
    private static String buildHttpErrorMessage(
        Integer statusCode,
        String responseBody
    ) {
        String message =
            'Webhook returned HTTP status ' +
            String.valueOf(statusCode) +
            '.';
        
        if (String.isNotBlank(responseBody)) {
            message +=
                ' Response: ' +
                responseBody;
        }
        
        return truncateValue(
            message,
            MAX_LONG_TEXT_LENGTH
        );
    }
    
    private static Boolean isTimeoutException(
        CalloutException ex
    ) {
        if (
            ex == null ||
            String.isBlank(ex.getMessage())
        ) {
            return false;
        }
        
        String normalizedMessage =
            ex.getMessage().toLowerCase();
        
        return normalizedMessage.contains(
            'timed out'
        ) ||
            normalizedMessage.contains(
                'timeout'
            );
    }
    
    private static String truncateValue(
        String value,
        Integer maximumLength
    ) {
        if (
            value == null ||
            maximumLength == null ||
            maximumLength <= 0 ||
            value.length() <= maximumLength
        ) {
            return value;
        }
        
        return value.substring(
            0,
            maximumLength
        );
    }
    
    private static Boolean equalsIgnoreCase(
        String firstValue,
        String secondValue
    ) {
        return normalizeValue(firstValue) ==
            normalizeValue(secondValue);
    }
    
    private static String normalizeValue(
        String value
    ) {
        return String.isBlank(value)
            ? ''
            : value.trim().toUpperCase();
    }
    
    private class RecordIdPartition {
        
        private List<Id> currentRecordIds =
            new List<Id>();
        
        private List<Id> remainingRecordIds =
            new List<Id>();
    }
    
    private class DispatchResult {
        
        private Boolean success;
        private Integer httpStatusCode;
        private String responseBody;
        private String failureType;
        private String errorMessage;
        
        private DispatchResult(
            Boolean success,
            Integer httpStatusCode,
            String responseBody,
            String failureType,
            String errorMessage
        ) {
            this.success = success;
            this.httpStatusCode = httpStatusCode;
            this.responseBody = responseBody;
            this.failureType = failureType;
            this.errorMessage = errorMessage;
        }
    }
}