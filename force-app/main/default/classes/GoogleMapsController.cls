public with sharing class GoogleMapsController {

    private static final Double SEARCH_RADIUS_MILES = 30.0;
    private static final Integer MAX_GEOCODED_RESULTS = 100;
    private static final Integer MAX_FALLBACK_GEOCODE_CALLOUTS = 20;
    private static final Integer MAX_PHONE_GEOCODE_CALLOUTS = 10;
    private static final String DEFAULT_NEARBY_TYPE = 'car_repair';

    /**
     * @description Calls Google Geocoding API for a search address and returns the raw JSON payload.
     */
    @AuraEnabled(cacheable=true)
    public static String getGeocodeData(String address) {
        if (String.isBlank(address)) {
            throw new AuraHandledException('Address is required.');
        }

        String apiKey = QDX_Property.propValueForLabel('Google Maps API Key');
        HttpResponse response = sendGeocodeRequest(address, apiKey);

        if (response.getStatusCode() == 200) {
            return response.getBody();
        }

        QDX_Log.error('Exception Occurred: ' + response.getStatus());
        QDX_Log.publish();
        throw new AuraHandledException('Error: ' + response.getStatus());
    }

    /**
     * @description Calls Google Places Search Nearby API for repair stations within 30 miles.
     */
    @AuraEnabled(cacheable=true)
    public static String getNearbyServiceStations(Double lat, Double lng, String keyword) {
        String apiKey = QDX_Property.propValueForLabel('Google Maps API Key');
        String url = 'https://places.googleapis.com/v1/places:searchNearby';

        Http http = new Http();
        HttpRequest request = new HttpRequest();
        request.setEndpoint(url);
        request.setMethod('POST');
        request.setHeader('Content-Type', 'application/json');
        request.setHeader('X-Goog-Api-Key', apiKey);
        request.setHeader(
            'X-Goog-FieldMask',
            'places.location,places.id,places.displayName,' +
            'places.formattedAddress,places.websiteUri,' +
            'places.nationalPhoneNumber,places.shortFormattedAddress,' +
            'places.postalAddress'
        );

        Map<String, Object> center = new Map<String, Object>{
            'latitude' => lat,
            'longitude' => lng
        };
        Map<String, Object> circle = new Map<String, Object>{
            'center' => center,
            'radius' => 48280.3
        };
        Map<String, Object> locationRestriction = new Map<String, Object>{
            'circle' => circle
        };
        Map<String, Object> payload = new Map<String, Object>{
            'includedTypes' => parseIncludedTypes(keyword),
            'maxResultCount' => 20,
            'locationRestriction' => locationRestriction,
            'rankPreference' => 'DISTANCE'
        };

        request.setBody(JSON.serialize(payload));
        HttpResponse response = http.send(request);

        if (response.getStatusCode() == 200) {
            return response.getBody();
        }

        QDX_Log.error('Exception Occurred: ' + response.getStatus());
        QDX_Log.publish();
        throw new AuraHandledException('Error: ' + response.getStatus());
    }

    /**
     * @description Searches Google Places Text Search API by normalized US phone number.
     */
    @AuraEnabled(cacheable=true)
    public static String searchServiceCenterByPhone(String phoneNumber) {
        String apiKey = QDX_Property.propValueForLabel('Google Maps API Key');
        String url = 'https://places.googleapis.com/v1/places:searchText';

        Http http = new Http();
        HttpRequest request = new HttpRequest();
        request.setEndpoint(url);
        request.setMethod('POST');
        request.setHeader('Content-Type', 'application/json');
        request.setHeader('X-Goog-Api-Key', apiKey);
        request.setHeader(
            'X-Goog-FieldMask',
            'places.location,places.id,places.displayName,' +
            'places.formattedAddress,places.websiteUri,' +
            'places.nationalPhoneNumber,places.shortFormattedAddress,' +
            'places.postalAddress'
        );

        String digits = phoneNumber == null ? '' : phoneNumber.replaceAll('[^0-9]', '');
        String normalizedPhone = digits;
        if (digits.length() == 10) {
            normalizedPhone = '+1' + digits;
        } else if (digits.length() == 11 && digits.startsWith('1')) {
            normalizedPhone = '+' + digits;
        }

        Map<String, Object> requestBody = new Map<String, Object>{
            'textQuery' => normalizedPhone,
            'regionCode' => 'US'
        };
        request.setBody(JSON.serialize(requestBody));

        HttpResponse response = http.send(request);
        if (response.getStatusCode() == 200) {
            return response.getBody();
        }

        QDX_Log.error('Exception Occurred: ' + response.getStatus());
        QDX_Log.publish();
        throw new AuraHandledException('Error: ' + response.getStatus());
    }

    /**
     * @description Links an existing Service Center Account (matched directly or by Place ID / phone / address)
     *              or creates a new Service Center Account with coordinates, then updates the Claim.
     */
    @AuraEnabled
    public static String insertAccount(String selectedServiceCenter, String claimRecordId) {
        Savepoint sp;
        try {
            if (String.isBlank(selectedServiceCenter)) {
                throw new AuraHandledException('No service center was selected.');
            }

            List<LocationWrapper> data = (List<LocationWrapper>) JSON.deserialize(
                selectedServiceCenter,
                List<LocationWrapper>.class
            );

            if (data == null || data.isEmpty()) {
                throw new AuraHandledException('No service center was selected.');
            }

            sp = Database.setSavepoint();
            LocationWrapper selection = data[0];
            Account serviceCenter;

            if (String.isNotBlank(selection.accountId)) {
                List<Account> existingAccounts = [
                    SELECT Id, Phone, BillingLatitude, BillingLongitude, Google_Place_Id__c
                    FROM Account
                    WHERE Id = :selection.accountId
                    AND RecordType.DeveloperName = 'Service_Center'
                    LIMIT 1
                ];

                if (existingAccounts.isEmpty()) {
                    throw new AuraHandledException('The selected Service Center Account was not found.');
                }

                serviceCenter = existingAccounts[0];
                enrichExistingAccountMetadata(serviceCenter, selection);
                applySelectionRatingUpdate(serviceCenter, selection);
            } else {
                serviceCenter = findMatchingServiceCenterAccount(selection);

                if (serviceCenter != null) {
                    enrichExistingAccountMetadata(serviceCenter, selection);
                    applySelectionRatingUpdate(serviceCenter, selection);
                } else {
                    serviceCenter = createServiceCenterAccount(selection);
                }
            }

            Claim claimRecord = [
                SELECT Id, Repair_Shop_Account__c, Service_Phone_Number__c
                FROM Claim
                WHERE Id = :claimRecordId
                LIMIT 1
            ];

            claimRecord.Repair_Shop_Account__c = serviceCenter.Id;
            claimRecord.Service_Phone_Number__c = serviceCenter.Phone;

            new RepairShopBypassHelper().updateClaimRepairShop(claimRecord);

            return System.Label.Google_Maps_Controller_Account_Success;
        } catch (AuraHandledException e) {
            if (sp != null) {
                Database.rollback(sp);
            }
            throw e;
        } catch (Exception e) {
            if (sp != null) {
                Database.rollback(sp);
            }
            QDX_Log.error(
                'Exception Occurred: ' + e.getMessage() +
                ' Line Number: ' + e.getLineNumber()
            );
            QDX_Log.publish();
            throw new AuraHandledException(e.getMessage());
        }
    }

    /**
     * @description Retrieves Salesforce Service Center Accounts within 30 miles of the searched coordinates,
     *              sorted by lowest Labor Rate (nulls last), distance, and Name. Falls back to geocoding
     *              un-geocoded Accounts in the same ZIP or City/State up to a safe callout limit.
     */
    @AuraEnabled
    public static List<ServiceCenterMapWrapper> getServiceCentersByLocation(
        Decimal lat,
        Decimal lng,
        String city,
        String state,
        String postalCode
    ) {
        List<ServiceCenterMapWrapper> results = new List<ServiceCenterMapWrapper>();
        Set<Id> seenIds = new Set<Id>();

        Double searchLat = toDouble(lat);
        Double searchLng = toDouble(lng);

        if (searchLat == null || searchLng == null) {
            String fallbackQuery =
                'SELECT ' + getAccountSelectFields() +
                ' FROM Account' +
                ' WHERE RecordType.DeveloperName = \'Service_Center\'' +
                ' WITH USER_MODE' +
                ' ORDER BY Labor_Rate__c ASC NULLS LAST, Preferred__c DESC, Name ASC' +
                ' LIMIT 50';

            for (Account acc : (List<Account>) Database.query(fallbackQuery)) {
                results.add(
                    toWrapper(acc, toDouble(acc.BillingLatitude), toDouble(acc.BillingLongitude), null)
                );
            }
            results.sort();
            return results;
        }

        System.Location searchLocation = System.Location.newInstance(searchLat, searchLng);

        String geoQuery =
            'SELECT ' + getAccountSelectFields() +
            ' FROM Account' +
            ' WHERE RecordType.DeveloperName = \'Service_Center\'' +
            ' AND BillingLatitude != null' +
            ' AND BillingLongitude != null' +
            ' AND DISTANCE(BillingAddress, GEOLOCATION(:searchLat, :searchLng), \'mi\') < :SEARCH_RADIUS_MILES' +
            ' WITH USER_MODE' +
            ' ORDER BY Labor_Rate__c ASC NULLS LAST, Name ASC' +
            ' LIMIT :MAX_GEOCODED_RESULTS';

        for (Account acc : (List<Account>) Database.query(geoQuery)) {
            seenIds.add(acc.Id);
            Double accLat = toDouble(acc.BillingLatitude);
            Double accLng = toDouble(acc.BillingLongitude);
            Double distanceMiles = calculateDistanceMiles(
                searchLocation,
                accLat,
                accLng
            );
            results.add(toWrapper(acc, accLat, accLng, distanceMiles));
        }

        List<Account> candidateFallbackAccounts = queryUngeocodedAreaCandidates(
            seenIds,
            city,
            state,
            postalCode
        );

        if (!candidateFallbackAccounts.isEmpty()) {
            String apiKey = QDX_Property.propValueForLabel('Google Maps API Key');
            if (String.isNotBlank(apiKey)) {
                for (Account acc : candidateFallbackAccounts) {
                    String address = buildBillingAddressString(acc);
                    if (String.isBlank(address)) {
                        continue;
                    }

                    GeocodeCoordinates coords = geocodeAddress(address, apiKey);
                    if (coords.latitude == null || coords.longitude == null) {
                        continue;
                    }

                    Double distanceMiles = calculateDistanceMiles(
                        searchLocation,
                        coords.latitude,
                        coords.longitude
                    );

                    if (distanceMiles != null && distanceMiles <= SEARCH_RADIUS_MILES) {
                        results.add(toWrapper(acc, coords.latitude, coords.longitude, distanceMiles));
                    }
                }
            }
        }

        results.sort();
        return results;
    }

    /**
     * @description Finds Salesforce Service Center Accounts matching the searched phone number,
     *              sorted by lowest Labor Rate (nulls last).
     */
    @AuraEnabled
    public static List<ServiceCenterMapWrapper> findServiceCentersByPhone(String phoneNumber) {
        List<ServiceCenterMapWrapper> results = new List<ServiceCenterMapWrapper>();
        String targetDigits = normalizePhone(phoneNumber);

        if (String.isBlank(targetDigits) || targetDigits.length() < 4) {
            return results;
        }

        String last4 = targetDigits.substring(targetDigits.length() - 4);
        String likePattern = '%' + last4 + '%';

        String phoneQuery =
            'SELECT ' + getAccountSelectFields() +
            ' FROM Account' +
            ' WHERE RecordType.DeveloperName = \'Service_Center\'' +
            ' AND Phone LIKE :likePattern' +
            ' WITH USER_MODE' +
            ' ORDER BY Labor_Rate__c ASC NULLS LAST, Name ASC' +
            ' LIMIT 50';

        List<Account> matchingAccounts = new List<Account>();
        for (Account acc : (List<Account>) Database.query(phoneQuery)) {
            if (normalizePhone(acc.Phone) == targetDigits) {
                matchingAccounts.add(acc);
            }
        }

        if (matchingAccounts.isEmpty()) {
            return results;
        }

        String apiKey = null;
        Integer calloutsUsed = 0;

        for (Account acc : matchingAccounts) {
            Double lat = toDouble(acc.BillingLatitude);
            Double lng = toDouble(acc.BillingLongitude);

            if ((lat == null || lng == null) && calloutsUsed < MAX_PHONE_GEOCODE_CALLOUTS) {
                String address = buildBillingAddressString(acc);
                if (String.isNotBlank(address)) {
                    if (apiKey == null) {
                        apiKey = QDX_Property.propValueForLabel('Google Maps API Key');
                    }
                    if (String.isNotBlank(apiKey)) {
                        calloutsUsed++;
                        GeocodeCoordinates coords = geocodeAddress(address, apiKey);
                        lat = coords.latitude;
                        lng = coords.longitude;
                    }
                }
            }

            results.add(toWrapper(acc, lat, lng, null));
        }

        results.sort();
        return results;
    }

    /**
     * @description Returns active picklist options for Account.Rating so internal users can rate shops.
     */
    @AuraEnabled(cacheable=true)
    public static List<PicklistOption> getRatingOptions() {
        List<PicklistOption> options = new List<PicklistOption>();
        for (Schema.PicklistEntry entry : Account.Rating.getDescribe().getPicklistValues()) {
            if (entry.isActive()) {
                options.add(new PicklistOption(entry.getLabel(), entry.getValue()));
            }
        }
        return options;
    }

    /**
     * @description Updates Account.Rating for a Service Center Account.
     */
    @AuraEnabled
    public static String updateServiceCenterRating(Id accountId, String rating) {
        if (accountId == null) {
            throw new AuraHandledException('Account Id is required.');
        }
        validateRatingInput(rating, false);

        List<Account> accounts = [
            SELECT Id, Rating
            FROM Account
            WHERE Id = :accountId
            AND RecordType.DeveloperName = 'Service_Center'
            WITH USER_MODE
            LIMIT 1
        ];

        if (accounts.isEmpty()) {
            throw new AuraHandledException('Service Center Account was not found.');
        }

        Account acc = accounts[0];
        acc.Rating = String.isBlank(rating) ? null : rating;
        Database.update(acc, AccessLevel.USER_MODE);

        return 'Rating updated successfully.';
    }

    /**
     * @description Legacy wrapper preserved for callers without coordinates; sorted by lowest Labor Rate.
     */
    @AuraEnabled
    public static List<ServiceCenterMapWrapper> getServiceCenterMapAccounts() {
        return getServiceCentersByLocation(null, null, null, null, null);
    }

    /**
     * @description Returns Service Center Accounts ordered by lowest Labor Rate (nulls last).
     */
    @AuraEnabled(cacheable=true)
    public static List<Account> getServiceCenterAccounts() {
        return [
            SELECT Id,
                   Name,
                   BillingStreet,
                   BillingCity,
                   BillingState,
                   BillingPostalCode,
                   BillingCountry,
                   BillingLatitude,
                   BillingLongitude,
                   Phone,
                   Website,
                   Repair_Fax__c,
                   Email__c,
                   Rating,
                   Labor_Rate__c,
                   Preferred__c
            FROM Account
            WHERE RecordType.DeveloperName = 'Service_Center'
            WITH USER_MODE
            ORDER BY Labor_Rate__c ASC NULLS LAST, Name ASC
            LIMIT 50
        ];
    }

    /**
     * @description Shared helper to geocode a single address string using Google Geocoding API.
     *              Returns coordinates or errorMessage without performing DML so callers can bulkify updates.
     */
    public static GeocodeCoordinates geocodeAddress(String address, String apiKey) {
        GeocodeCoordinates coords = new GeocodeCoordinates();

        if (String.isBlank(address)) {
            coords.errorMessage = 'Address is blank.';
            return coords;
        }
        if (String.isBlank(apiKey)) {
            coords.errorMessage = 'Google Maps API Key is not configured.';
            return coords;
        }

        try {
            HttpResponse response = sendGeocodeRequest(address, apiKey);
            if (response.getStatusCode() != 200) {
                coords.errorMessage = 'HTTP ' + response.getStatusCode() + ' ' + response.getStatus();
                return coords;
            }

            Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(response.getBody());
            String status = String.valueOf(body.get('status'));
            if (status != 'OK') {
                coords.errorMessage = 'Google Geocode status: ' + status;
                return coords;
            }

            List<Object> geocodeResults = (List<Object>) body.get('results');
            if (geocodeResults == null || geocodeResults.isEmpty()) {
                coords.errorMessage = 'No geocoding results returned.';
                return coords;
            }

            Map<String, Object> firstResult = (Map<String, Object>) geocodeResults[0];
            Map<String, Object> geometry = (Map<String, Object>) firstResult.get('geometry');
            Map<String, Object> location = geometry == null
                ? null
                : (Map<String, Object>) geometry.get('location');

            if (location == null || location.get('lat') == null || location.get('lng') == null) {
                coords.errorMessage = 'Geocoding response missing lat/lng.';
                return coords;
            }

            coords.latitude = Decimal.valueOf(String.valueOf(location.get('lat'))).doubleValue();
            coords.longitude = Decimal.valueOf(String.valueOf(location.get('lng'))).doubleValue();
            return coords;
        } catch (Exception e) {
            coords.errorMessage = e.getMessage();
            return coords;
        }
    }

    /**
     * @description Formats non-blank Account billing address fields into a single geocodable string.
     */
    public static String buildBillingAddressString(Account acc) {
        if (acc == null) {
            return '';
        }

        List<String> addressParts = new List<String>();
        if (String.isNotBlank(acc.BillingStreet)) {
            addressParts.add(acc.BillingStreet);
        }
        if (String.isNotBlank(acc.BillingCity)) {
            addressParts.add(acc.BillingCity);
        }
        if (String.isNotBlank(acc.BillingState)) {
            addressParts.add(acc.BillingState);
        }
        if (String.isNotBlank(acc.BillingPostalCode)) {
            addressParts.add(acc.BillingPostalCode);
        }
        if (String.isNotBlank(acc.BillingCountry)) {
            addressParts.add(acc.BillingCountry);
        }

        return String.join(addressParts, ', ');
    }

    /**
     * @description Returns true when Street, City, State, and Postal Code are all populated.
     */
    public static Boolean hasCompleteBillingAddress(Account acc) {
        return acc != null &&
            String.isNotBlank(acc.BillingStreet) &&
            String.isNotBlank(acc.BillingCity) &&
            String.isNotBlank(acc.BillingState) &&
            String.isNotBlank(acc.BillingPostalCode);
    }

    public static String normalizePhone(String phoneValue) {
        if (String.isBlank(phoneValue)) {
            return '';
        }
        String digits = phoneValue.replaceAll('[^0-9]', '');
        return digits.length() >= 10
            ? digits.substring(digits.length() - 10)
            : digits;
    }

    private static HttpResponse sendGeocodeRequest(String address, String apiKey) {
        String safeKey = apiKey == null ? '' : apiKey;
        String url =
            'https://maps.googleapis.com/maps/api/geocode/json?address=' +
            EncodingUtil.urlEncode(address, 'UTF-8') +
            '&key=' +
            EncodingUtil.urlEncode(safeKey, 'UTF-8');

        Http http = new Http();
        HttpRequest request = new HttpRequest();
        request.setEndpoint(url);
        request.setMethod('GET');
        return http.send(request);
    }

    private static List<String> parseIncludedTypes(String keyword) {
        if (String.isBlank(keyword)) {
            return new List<String>{ DEFAULT_NEARBY_TYPE };
        }

        String cleaned = keyword.replace('"', '');
        List<String> parsed = new List<String>();
        for (String token : cleaned.split(',')) {
            String trimmed = token.trim();
            if (String.isNotBlank(trimmed)) {
                parsed.add(trimmed);
            }
        }

        return parsed.isEmpty() ? new List<String>{ DEFAULT_NEARBY_TYPE } : parsed;
    }

    private static List<Account> queryUngeocodedAreaCandidates(
        Set<Id> excludeIds,
        String city,
        String state,
        String postalCode
    ) {
        String zip5 = normalizeZip5(postalCode);
        Boolean hasZip = String.isNotBlank(zip5);
        Boolean hasState = String.isNotBlank(state);
        Boolean hasCityState = String.isNotBlank(city) && hasState;

        if (!hasZip && !hasCityState) {
            return new List<Account>();
        }

        List<Account> collected = new List<Account>();
        Set<Id> seen = new Set<Id>(excludeIds);

        // Tier 1: Exact 5-digit ZIP (padded + leading-zero-stripped) or exact City + State
        List<String> tier1Clauses = new List<String>();
        String zip5Pattern;
        String zipUnpaddedPattern;
        if (hasZip) {
            zip5Pattern = zip5 + '%';
            tier1Clauses.add('BillingPostalCode LIKE :zip5Pattern');

            String zipUnpadded = stripLeadingZeros(zip5);
            if (String.isNotBlank(zipUnpadded) && zipUnpadded != zip5) {
                zipUnpaddedPattern = zipUnpadded + '%';
                tier1Clauses.add('BillingPostalCode LIKE :zipUnpaddedPattern');
            }
        }
        if (hasCityState) {
            tier1Clauses.add('(BillingCity = :city AND BillingState = :state)');
        }

        String tier1Soql =
            'SELECT ' + getAccountSelectFields() +
            ' FROM Account' +
            ' WHERE RecordType.DeveloperName = \'Service_Center\'' +
            ' AND BillingLatitude = null' +
            ' AND Id NOT IN :seen' +
            ' AND (' + String.join(tier1Clauses, ' OR ') + ')' +
            ' WITH USER_MODE' +
            ' ORDER BY Labor_Rate__c ASC NULLS LAST, Preferred__c DESC, Name ASC' +
            ' LIMIT :MAX_FALLBACK_GEOCODE_CALLOUTS';

        for (Account acc : (List<Account>) Database.query(tier1Soql)) {
            collected.add(acc);
            seen.add(acc.Id);
        }

        // Tier 2: Immediate 3-digit ZIP sectional center within the same State
        if (collected.size() < MAX_FALLBACK_GEOCODE_CALLOUTS && hasZip && hasState && zip5.length() >= 3) {
            Integer remaining = MAX_FALLBACK_GEOCODE_CALLOUTS - collected.size();
            String zip3 = zip5.substring(0, 3);
            String zip3Pattern = zip3 + '%';
            String zip3Unpadded = stripLeadingZeros(zip3);
            String zip3UnpaddedPattern = (String.isNotBlank(zip3Unpadded) && zip3Unpadded != zip3)
                ? zip3Unpadded + '%'
                : null;

            String tier2Filter = zip3UnpaddedPattern != null
                ? '(BillingPostalCode LIKE :zip3Pattern OR BillingPostalCode LIKE :zip3UnpaddedPattern)'
                : 'BillingPostalCode LIKE :zip3Pattern';

            String tier2Soql =
                'SELECT ' + getAccountSelectFields() +
                ' FROM Account' +
                ' WHERE RecordType.DeveloperName = \'Service_Center\'' +
                ' AND BillingLatitude = null' +
                ' AND BillingState = :state' +
                ' AND Id NOT IN :seen' +
                ' AND ' + tier2Filter +
                ' WITH USER_MODE' +
                ' ORDER BY Preferred__c DESC, Labor_Rate__c ASC NULLS LAST, Name ASC' +
                ' LIMIT :remaining';

            for (Account acc : (List<Account>) Database.query(tier2Soql)) {
                collected.add(acc);
                seen.add(acc.Id);
            }
        }

        // Tier 3: Broader 2-digit ZIP region in the same State when leading zero exists (e.g. CT 06xxx -> 06%/6%)
        if (collected.size() < MAX_FALLBACK_GEOCODE_CALLOUTS && hasZip && hasState && zip5.startsWith('0') && zip5.length() >= 2) {
            Integer remaining = MAX_FALLBACK_GEOCODE_CALLOUTS - collected.size();
            String zip2 = zip5.substring(0, 2);
            String zip2Pattern = zip2 + '%';
            String zip2UnpaddedPattern = zip2.substring(1, 2) + '%';

            String tier3Soql =
                'SELECT ' + getAccountSelectFields() +
                ' FROM Account' +
                ' WHERE RecordType.DeveloperName = \'Service_Center\'' +
                ' AND BillingLatitude = null' +
                ' AND BillingState = :state' +
                ' AND Id NOT IN :seen' +
                ' AND (BillingPostalCode LIKE :zip2Pattern OR BillingPostalCode LIKE :zip2UnpaddedPattern)' +
                ' WITH USER_MODE' +
                ' ORDER BY Preferred__c DESC, Labor_Rate__c ASC NULLS LAST, Name ASC' +
                ' LIMIT :remaining';

            for (Account acc : (List<Account>) Database.query(tier3Soql)) {
                collected.add(acc);
                seen.add(acc.Id);
            }
        }

        return collected;
    }

    private static String stripLeadingZeros(String value) {
        if (String.isBlank(value)) {
            return '';
        }
        return value.replaceFirst('^0+', '');
    }

    private static Account findMatchingServiceCenterAccount(LocationWrapper selection) {
        String placeId = resolvePlaceId(selection);

        // 1. Exact match by Google Place Id
        if (String.isNotBlank(placeId)) {
            List<Account> byPlaceId = [
                SELECT Id, Phone, BillingLatitude, BillingLongitude, Google_Place_Id__c
                FROM Account
                WHERE RecordType.DeveloperName = 'Service_Center'
                AND Google_Place_Id__c = :placeId
                LIMIT 1
            ];
            if (!byPlaceId.isEmpty()) {
                return byPlaceId[0];
            }
        }

        // 2. Match by normalized 10-digit phone
        String normalizedTargetPhone = normalizePhone(selection.phone);
        if (normalizedTargetPhone.length() == 10) {
            String last4Pattern = '%' + normalizedTargetPhone.substring(6) + '%';
            List<Account> phoneCandidates = [
                SELECT Id, Phone, BillingLatitude, BillingLongitude, Google_Place_Id__c
                FROM Account
                WHERE RecordType.DeveloperName = 'Service_Center'
                AND Phone LIKE :last4Pattern
                LIMIT 50
            ];

            for (Account candidate : phoneCandidates) {
                if (normalizePhone(candidate.Phone) == normalizedTargetPhone) {
                    return candidate;
                }
            }
        }

        // 3. Match by Name + (Street or 5-digit Postal Code)
        if (String.isNotBlank(selection.title) && selection.location != null) {
            String targetName = selection.title.trim();
            String targetStreet = normalizeAddressToken(selection.location.Street);
            String targetZip5 = normalizeZip5(selection.location.PostalCode);

            if (String.isNotBlank(targetStreet) || String.isNotBlank(targetZip5)) {
                List<Account> nameCandidates = [
                    SELECT Id, Name, Phone, BillingStreet, BillingPostalCode,
                           BillingLatitude, BillingLongitude, Google_Place_Id__c
                    FROM Account
                    WHERE RecordType.DeveloperName = 'Service_Center'
                    AND Name = :targetName
                    LIMIT 25
                ];

                for (Account candidate : nameCandidates) {
                    String candStreet = normalizeAddressToken(candidate.BillingStreet);
                    String candZip5 = normalizeZip5(candidate.BillingPostalCode);
                    Boolean streetMatches = String.isNotBlank(targetStreet) && targetStreet == candStreet;
                    Boolean zipMatches = String.isNotBlank(targetZip5) && targetZip5 == candZip5;

                    if (streetMatches && (String.isBlank(targetZip5) || String.isBlank(candZip5) || zipMatches)) {
                        return candidate;
                    }
                    if (zipMatches && String.isBlank(targetStreet)) {
                        return candidate;
                    }
                }
            }
        }

        return null;
    }

    private static Account createServiceCenterAccount(LocationWrapper selection) {
        Id recordTypeId = Schema.SObjectType.Account
            .getRecordTypeInfosByDeveloperName()
            .get('Service_Center')
            .getRecordTypeId();

        Account serviceCenter = new Account();
        serviceCenter.RecordTypeId = recordTypeId;
        serviceCenter.Name = selection.title;
        if (selection.location != null) {
            serviceCenter.BillingStreet = selection.location.Street;
            serviceCenter.BillingCity = selection.location.City;
            serviceCenter.BillingState = selection.location.State;
            serviceCenter.BillingPostalCode = selection.location.PostalCode;
            serviceCenter.BillingCountry = selection.location.Country;
            if (selection.location.Latitude != null && selection.location.Longitude != null) {
                serviceCenter.BillingLatitude = selection.location.Latitude;
                serviceCenter.BillingLongitude = selection.location.Longitude;
            }
        }
        serviceCenter.Phone = selection.phone;
        serviceCenter.Website = selection.website;

        String placeId = resolvePlaceId(selection);
        if (String.isNotBlank(placeId)) {
            serviceCenter.Google_Place_Id__c = placeId;
        }
        if (selection.hasRatingUpdate == true) {
            validateRatingInput(selection.rating, true);
            serviceCenter.Rating = String.isBlank(selection.rating) ? null : selection.rating;
        }

        insert serviceCenter;
        return serviceCenter;
    }

    private static void applySelectionRatingUpdate(Account serviceCenter, LocationWrapper selection) {
        if (serviceCenter == null || selection == null || selection.hasRatingUpdate != true) {
            return;
        }
        validateRatingInput(selection.rating, false);
        Account ratingUpdate = new Account(
            Id = serviceCenter.Id,
            Rating = String.isBlank(selection.rating) ? null : selection.rating
        );
        Database.update(ratingUpdate, AccessLevel.USER_MODE);
    }

    private static void enrichExistingAccountMetadata(Account serviceCenter, LocationWrapper selection) {
        if (serviceCenter == null || selection == null || !Schema.sObjectType.Account.isUpdateable()) {
            return;
        }

        Account updateRec = new Account(Id = serviceCenter.Id);
        Boolean needsUpdate = false;

        String placeId = resolvePlaceId(selection);
        if (String.isNotBlank(placeId) && String.isBlank(serviceCenter.Google_Place_Id__c)) {
            updateRec.Google_Place_Id__c = placeId;
            needsUpdate = true;
        }

        if ((serviceCenter.BillingLatitude == null || serviceCenter.BillingLongitude == null) &&
            selection.location != null &&
            selection.location.Latitude != null &&
            selection.location.Longitude != null) {
            updateRec.BillingLatitude = selection.location.Latitude;
            updateRec.BillingLongitude = selection.location.Longitude;
            needsUpdate = true;
        }

        if (needsUpdate) {
            try {
                update updateRec;
            } catch (DmlException ex) {
                QDX_Log.error('Could not enrich Service Center metadata for ' + serviceCenter.Id + ': ' + ex.getMessage());
                QDX_Log.publish();
            }
        }
    }

    private static String resolvePlaceId(LocationWrapper selection) {
        if (selection == null) {
            return null;
        }
        return String.isNotBlank(selection.id) ? selection.id : selection.value;
    }

    private static Boolean isGooglePlaceIdAccessible() {
        return Schema.sObjectType.Account.fields.Google_Place_Id__c.isAccessible();
    }

    private static String getAccountSelectFields() {
        String fields =
            'Id, Name, BillingStreet, BillingCity, BillingState, ' +
            'BillingPostalCode, BillingCountry, BillingLatitude, BillingLongitude, ' +
            'Phone, Website, Repair_Fax__c, Email__c, Rating, Labor_Rate__c, ' +
            'Preferred__c';

        if (isGooglePlaceIdAccessible()) {
            fields += ', Google_Place_Id__c';
        }
        return fields;
    }

    private static ServiceCenterMapWrapper toWrapper(
        Account acc,
        Double lat,
        Double lng,
        Double distanceMiles
    ) {
        ServiceCenterMapWrapper item = new ServiceCenterMapWrapper();
        item.Id = acc.Id;
        item.Name = acc.Name;
        item.BillingStreet = acc.BillingStreet;
        item.BillingCity = acc.BillingCity;
        item.BillingState = acc.BillingState;
        item.BillingPostalCode = acc.BillingPostalCode;
        item.BillingCountry = acc.BillingCountry;
        item.BillingLatitude = lat;
        item.BillingLongitude = lng;
        item.Phone = acc.Phone;
        item.Website = acc.Website;
        item.repairFax = acc.Repair_Fax__c;
        item.email = acc.Email__c;
        item.rating = acc.Rating;
        item.laborRate = acc.Labor_Rate__c;
        item.preferred = acc.Preferred__c;
        item.distanceMiles = distanceMiles;
        if (isGooglePlaceIdAccessible() && acc.getPopulatedFieldsAsMap().containsKey('Google_Place_Id__c')) {
            item.googlePlaceId = (String) acc.get('Google_Place_Id__c');
        }
        return item;
    }

    private static Double toDouble(Decimal val) {
        return val == null ? null : val.doubleValue();
    }

    private static Double calculateDistanceMiles(
        System.Location origin,
        Double targetLat,
        Double targetLng
    ) {
        if (origin == null || targetLat == null || targetLng == null) {
            return null;
        }
        System.Location target = System.Location.newInstance(targetLat, targetLng);
        Double rawMiles = System.Location.getDistance(origin, target, 'mi');
        if (rawMiles == null) {
            return null;
        }
        return Decimal.valueOf(rawMiles).setScale(1, System.RoundingMode.HALF_UP).doubleValue();
    }

    private static void validateRatingInput(String rating, Boolean isCreate) {
        Schema.DescribeFieldResult fieldDescribe = Account.Rating.getDescribe();
        Boolean allowed = isCreate ? fieldDescribe.isCreateable() : fieldDescribe.isUpdateable();
        if (!allowed) {
            throw new AuraHandledException('You do not have permission to update the shop rating.');
        }
        if (String.isNotBlank(rating) && !isValidRatingValue(rating)) {
            throw new AuraHandledException('Invalid rating value: ' + rating);
        }
    }

    private static Boolean isValidRatingValue(String rating) {
        for (Schema.PicklistEntry entry : Account.Rating.getDescribe().getPicklistValues()) {
            if (entry.isActive() && entry.getValue() == rating) {
                return true;
            }
        }
        return false;
    }

    private static String normalizeZip5(String postalCode) {
        if (String.isBlank(postalCode)) {
            return '';
        }
        String trimmed = postalCode.trim();
        return trimmed.length() >= 5 ? trimmed.substring(0, 5) : trimmed;
    }

    private static String normalizeAddressToken(String value) {
        if (String.isBlank(value)) {
            return '';
        }
        return value.trim().toLowerCase().replaceAll('[^a-z0-9]', '');
    }

    public class GeocodeCoordinates {
        public Double latitude;
        public Double longitude;
        public String errorMessage;
    }

    public class PicklistOption {
        @AuraEnabled public String label { get; set; }
        @AuraEnabled public String value { get; set; }

        public PicklistOption(String label, String value) {
            this.label = label;
            this.value = value;
        }
    }

    public class LocationWrapper {
        public Location location;
        public String value;
        public String title;
        public String description;
        public String id;
        public String address;
        public String phone;
        public String website;
        public String accountId;
        public String rating;
        public Boolean hasRatingUpdate;
    }

    public class Location {
        public String Street;
        public String City;
        public String State;
        public String PostalCode;
        public String Country;
        public Double Latitude;
        public Double Longitude;
    }

    public class ServiceCenterMapWrapper implements Comparable {
        @AuraEnabled public Id Id { get; set; }
        @AuraEnabled public String Name { get; set; }
        @AuraEnabled public String BillingStreet { get; set; }
        @AuraEnabled public String BillingCity { get; set; }
        @AuraEnabled public String BillingState { get; set; }
        @AuraEnabled public String BillingPostalCode { get; set; }
        @AuraEnabled public String BillingCountry { get; set; }
        @AuraEnabled public Double BillingLatitude { get; set; }
        @AuraEnabled public Double BillingLongitude { get; set; }
        @AuraEnabled public String Phone { get; set; }
        @AuraEnabled public String Website { get; set; }
        @AuraEnabled public String repairFax { get; set; }
        @AuraEnabled public String email { get; set; }
        @AuraEnabled public String rating { get; set; }
        @AuraEnabled public Decimal laborRate { get; set; }
        @AuraEnabled public Boolean preferred { get; set; }
        @AuraEnabled public String googlePlaceId { get; set; }
        @AuraEnabled public Double distanceMiles { get; set; }

        /**
         * @description Sorts by lowest Labor Rate first (nulls last), then closest distance, then Name.
         */
        public Integer compareTo(Object otherObj) {
            ServiceCenterMapWrapper other = (ServiceCenterMapWrapper) otherObj;

            if (this.laborRate != null && other.laborRate != null) {
                if (this.laborRate < other.laborRate) {
                    return -1;
                }
                if (this.laborRate > other.laborRate) {
                    return 1;
                }
            } else if (this.laborRate != null) {
                return -1;
            } else if (other.laborRate != null) {
                return 1;
            }

            if (this.distanceMiles != null && other.distanceMiles != null) {
                if (this.distanceMiles < other.distanceMiles) {
                    return -1;
                }
                if (this.distanceMiles > other.distanceMiles) {
                    return 1;
                }
            } else if (this.distanceMiles != null) {
                return -1;
            } else if (other.distanceMiles != null) {
                return 1;
            }

            String thisName = this.Name == null ? '' : this.Name.toLowerCase();
            String otherName = other.Name == null ? '' : other.Name.toLowerCase();
            if (thisName < otherName) {
                return -1;
            }
            if (thisName > otherName) {
                return 1;
            }
            return 0;
        }
    }

    private without sharing class RepairShopBypassHelper {
        public void updateClaimRepairShop(Claim claimRecord) {
            Id currentUserId = UserInfo.getUserId();
            List<ValidationBypass__c> existing = [
                SELECT Id, SetupOwnerId, Bypass_Repair_Shop_Validation__c
                FROM ValidationBypass__c
                WHERE SetupOwnerId = :currentUserId
                LIMIT 1
            ];

            Boolean hadRecord = !existing.isEmpty();
            Boolean previousValue = hadRecord
                ? existing[0].Bypass_Repair_Shop_Validation__c
                : false;

            ValidationBypass__c userBypass = hadRecord
                ? existing[0]
                : new ValidationBypass__c(SetupOwnerId = currentUserId);

            userBypass.Bypass_Repair_Shop_Validation__c = true;
            upsert userBypass;

            try {
                update claimRecord;
            } finally {
                if (hadRecord) {
                    userBypass.Bypass_Repair_Shop_Validation__c = previousValue;
                    update userBypass;
                } else if (userBypass.Id != null) {
                    delete userBypass;
                }
            }
        }
    }
}
