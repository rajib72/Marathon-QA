public without sharing class AccountGeocodeQueueable implements Queueable, Database.AllowsCallouts {

    @TestVisible
    private static final Integer MAX_ACCOUNTS_PER_RUN = 50;

    @TestVisible
    private static String testApiKeyOverride;

    private final List<Id> accountIds;

    public AccountGeocodeQueueable(List<Id> accountIds) {
        this.accountIds = new List<Id>();
        if (accountIds == null) {
            return;
        }
        Set<Id> seen = new Set<Id>();
        for (Id accId : accountIds) {
            if (accId != null && !seen.contains(accId)) {
                seen.add(accId);
                this.accountIds.add(accId);
            }
        }
    }

    public void execute(QueueableContext context) {
        if (accountIds.isEmpty()) {
            return;
        }

        List<Id> currentBatchIds = new List<Id>();
        List<Id> remainingIds = new List<Id>();

        for (Integer i = 0; i < accountIds.size(); i++) {
            if (i < MAX_ACCOUNTS_PER_RUN) {
                currentBatchIds.add(accountIds[i]);
            } else {
                remainingIds.add(accountIds[i]);
            }
        }

        processBatch(currentBatchIds);

        if (!remainingIds.isEmpty() && !Test.isRunningTest() &&
            Limits.getQueueableJobs() < Limits.getLimitQueueableJobs()) {
            System.enqueueJob(new AccountGeocodeQueueable(remainingIds));
        }
    }

    @TestVisible
    private static void processBatch(List<Id> batchIds) {
        if (batchIds == null || batchIds.isEmpty()) {
            return;
        }

        List<Account> accounts = [
            SELECT Id, Name,
                   BillingStreet, BillingCity, BillingState, BillingPostalCode, BillingCountry,
                   BillingLatitude, BillingLongitude
            FROM Account
            WHERE Id IN :batchIds
            AND (BillingLatitude = null OR BillingLongitude = null)
        ];

        if (accounts.isEmpty()) {
            return;
        }

        String apiKey = Test.isRunningTest() && testApiKeyOverride != null
            ? testApiKeyOverride
            : QDX_Property.propValueForLabel('Google Maps API Key');
        if (String.isBlank(apiKey)) {
            for (Account acc : accounts) {
                QDX_Log.error(
                    'Geocode skipped for Account ' + acc.Id + ': Google Maps API Key is missing.',
                    new List<Object>(),
                    String.valueOf(acc.Id)
                );
            }
            QDX_Log.publish();
            return;
        }

        List<Account> accountsToUpdate = new List<Account>();
        List<GeocodeFailure> failures = new List<GeocodeFailure>();

        for (Account acc : accounts) {
            if (!GoogleMapsController.hasCompleteBillingAddress(acc)) {
                continue;
            }

            String address = GoogleMapsController.buildBillingAddressString(acc);
            GoogleMapsController.GeocodeCoordinates coords =
                GoogleMapsController.geocodeAddress(address, apiKey);

            if (coords.latitude != null && coords.longitude != null) {
                accountsToUpdate.add(new Account(
                    Id = acc.Id,
                    BillingLatitude = coords.latitude,
                    BillingLongitude = coords.longitude
                ));
            } else {
                failures.add(new GeocodeFailure(acc.Id, coords.errorMessage));
            }
        }

        if (!accountsToUpdate.isEmpty()) {
            Database.SaveResult[] saveResults = Database.update(accountsToUpdate, false);
            for (Integer i = 0; i < saveResults.size(); i++) {
                if (!saveResults[i].isSuccess()) {
                    List<String> errs = new List<String>();
                    for (Database.Error err : saveResults[i].getErrors()) {
                        errs.add(err.getStatusCode() + ': ' + err.getMessage());
                    }
                    failures.add(new GeocodeFailure(
                        accountsToUpdate[i].Id,
                        'DML update failed: ' + String.join(errs, '; ')
                    ));
                }
            }
        }

        if (!failures.isEmpty()) {
            for (GeocodeFailure failure : failures) {
                QDX_Log.error(
                    'Account geocode failed for ' + failure.accountId + ': ' + failure.reason,
                    new List<Object>(),
                    String.valueOf(failure.accountId)
                );
            }
            QDX_Log.publish();
        }
    }

    private class GeocodeFailure {
        public Id accountId;
        public String reason;

        public GeocodeFailure(Id accountId, String reason) {
            this.accountId = accountId;
            this.reason = reason;
        }
    }
}
