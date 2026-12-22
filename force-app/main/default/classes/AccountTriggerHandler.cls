public without sharing class AccountTriggerHandler {

    private static final Set<String> GEOCODE_RECORD_TYPE_DEV_NAMES = new Set<String>{
        'Service_Center',
        'Dealer'
    };

    private AccountTriggerHandler() {
    }

    /**
     * @description Enqueues asynchronous geocoding for newly created Service Center and Dealer Accounts
     *              that have a complete Billing Address (Street, City, State, PostalCode) and missing coordinates.
     */
    public static void handleAfterInsert(List<Account> newAccounts) {
        if (newAccounts == null || newAccounts.isEmpty()) {
            return;
        }

        Set<Id> targetRecordTypeIds = getGeocodeTargetRecordTypeIds();
        if (targetRecordTypeIds.isEmpty()) {
            return;
        }

        List<Id> accountIdsToGeocode = new List<Id>();
        for (Account acc : newAccounts) {
            if (targetRecordTypeIds.contains(acc.RecordTypeId) &&
                (acc.BillingLatitude == null || acc.BillingLongitude == null) &&
                GoogleMapsController.hasCompleteBillingAddress(acc)) {
                accountIdsToGeocode.add(acc.Id);
            }
        }

        if (accountIdsToGeocode.isEmpty()) {
            return;
        }

        try {
            if (Limits.getQueueableJobs() < Limits.getLimitQueueableJobs()) {
                System.enqueueJob(new AccountGeocodeQueueable(accountIdsToGeocode));
            } else {
                QDX_Log.error(
                    'Skipped async geocode enqueue due to queueable job limit for Accounts: ' +
                    String.join(accountIdsToGeocode, ',')
                );
                QDX_Log.publish();
            }
        } catch (Exception ex) {
            QDX_Log.error('Failed to enqueue AccountGeocodeQueueable: ' + ex.getMessage());
            QDX_Log.publish();
        }
    }

    private static Set<Id> getGeocodeTargetRecordTypeIds() {
        Set<Id> rtIds = new Set<Id>();
        Map<String, Schema.RecordTypeInfo> rtInfos =
            Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName();

        for (String devName : GEOCODE_RECORD_TYPE_DEV_NAMES) {
            if (rtInfos.containsKey(devName)) {
                rtIds.add(rtInfos.get(devName).getRecordTypeId());
            }
        }
        return rtIds;
    }
}
