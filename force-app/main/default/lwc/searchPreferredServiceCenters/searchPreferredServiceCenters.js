import { LightningElement, wire, track, api } from 'lwc';
import { getRecord, notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import { CloseActionScreenEvent } from 'lightning/actions';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getGeocodeData from '@salesforce/apex/GoogleMapsController.getGeocodeData';
import getNearbyServiceStations from '@salesforce/apex/GoogleMapsController.getNearbyServiceStations';
import searchServiceCenterByPhone from '@salesforce/apex/GoogleMapsController.searchServiceCenterByPhone';
import getServiceCentersByLocation from '@salesforce/apex/GoogleMapsController.getServiceCentersByLocation';
import findServiceCentersByPhone from '@salesforce/apex/GoogleMapsController.findServiceCentersByPhone';
import insertAccount from '@salesforce/apex/GoogleMapsController.insertAccount';
import getRatingOptions from '@salesforce/apex/GoogleMapsController.getRatingOptions';
import updateServiceCenterRating from '@salesforce/apex/GoogleMapsController.updateServiceCenterRating';
import Account_Success from '@salesforce/label/c.Google_Maps_Controller_Account_Success';
import Error_Message from '@salesforce/label/c.Error_Message';
import No_Location_Found_Error from '@salesforce/label/c.Google_Maps_API_No_Location_Found_Error';

const FIELDS = [
    'Claim.PolicyNumber.Address_1__c',
    'Claim.PolicyNumber.City__c',
    'Claim.PolicyNumber.Postal_Code__c',
    'Claim.PolicyNumber.State__c',
    'Claim.PolicyNumber.NameInsured.BillingStreet',
    'Claim.PolicyNumber.NameInsured.BillingCity',
    'Claim.PolicyNumber.NameInsured.BillingState',
    'Claim.PolicyNumber.NameInsured.BillingPostalCode',
    'Claim.PolicyNumber.RecordType.Name',
    'Claim.PolicyNumber.NameInsured.BillingCountry'
];

const SALESFORCE_PIN_ICON = {
    path:
        'M 0,0 C -2,-20 -10,-22 -10,-30 A 10,10 0 1,1 10,-30 C 10,-22 2,-20 0,0 Z ' +
        'M 0,-30 m -3,0 a 3,3 0 1,0 6,0 a 3,3 0 1,0 -6,0',
    fillColor: '#0176d3',
    fillOpacity: 1,
    strokeOpacity: 1,
    strokeColor: '#000000',
    strokeWeight: 1,
    scale: 1.15
};

const USER_PIN_ICON = {
    path:
        'M 0,0 C -2,-20 -10,-22 -10,-30 A 10,10 0 1,1 10,-30 C 10,-22 2,-20 0,0 Z ' +
        'M 0,-30 m -3,0 a 3,3 0 1,0 6,0 a 3,3 0 1,0 -6,0',
    fillColor: '#00cc00',
    fillOpacity: 1,
    strokeOpacity: 1,
    strokeColor: '#000000',
    strokeWeight: 1,
    scale: 1.2
};

export default class SearchPreferredServiceCenters extends LightningElement {
    @api recordId;

    serviceCenterAccounts = [];
    allServiceCenterAccounts = [];
    serviceCenterMapAccounts = [];

    selectedFacilityType = 'all';
    facilityTypeOptions = [
        { label: 'All', value: 'all' },
        { label: 'Preferred', value: 'preferred' },
        { label: 'Known', value: 'known' }
    ];
    googlePlaceCards = [];
    allMapMarkers = [];
    @track mapMarkers = [];

    ratingOptions = [{ label: '-- None --', value: '' }];
    draftRating = '';
    isSavingRating = false;

    serviceCompany;
    location;
    street;
    city;
    postalCode;
    state;
    country;
    phone;
    repairShopName;

    selectedAccountId;
    selectedEmail;
    selectedFax;
    selectedLaborRate;
    selectedRating;
    selectedDistanceMiles;
    selectedMarkerValue;

    billingStreet;
    billingCity;
    billingPostalCode;
    billingState;
    billingCountry;
    selectedServiceCenter = [];
    accountAddressFound = false;
    isMarkerSelected = false;
    center;
    keyword;
    modalWidthAdjusted = false;
    isError = false;
    placeholdererrorText = '';
    activeSearchSeq = 0;
    isSearching = false;
    isSavingSelection = false;
    isRecordLoaded = false;
    hasInitializedFromRecord = false;
    isClosing = false;
    isDisconnected = false;

    connectedCallback() {
        if (!this.recordId) {
            this.isRecordLoaded = true;
            this.loadInitialServiceCenters();
        }
    }

    disconnectedCallback() {
        this.isDisconnected = true;
    }

    @wire(getRatingOptions)
    wiredRatingOptions({ data }) {
        if (data) {
            this.ratingOptions = [
                { label: '-- None --', value: '' },
                ...data.map(option => ({
                    label: option.label,
                    value: option.value
                }))
            ];
        }
    }

    @wire(getRecord, { recordId: '$recordId', fields: FIELDS })
    wiredRecord({ error, data }) {
        if (this.hasInitializedFromRecord || this.isClosing || this.isDisconnected) {
            return;
        }
        if (data) {
            this.hasInitializedFromRecord = true;
            this.isRecordLoaded = true;
            const policy = data.fields?.PolicyNumber?.value?.fields;
            const recordTypeName = policy?.RecordType?.value?.fields?.Name?.value;
            const insured = policy?.NameInsured?.value?.fields;

            if (
                recordTypeName === 'Auto Warranty' &&
                (insured?.BillingStreet?.value ||
                    insured?.BillingCity?.value ||
                    insured?.BillingState?.value ||
                    insured?.BillingPostalCode?.value ||
                    insured?.BillingCountry?.value)
            ) {
                this.keyword = 'car_repair';
                this.accountAddressFound = true;
                this.billingStreet = insured?.BillingStreet?.value || '';
                this.billingCity = insured?.BillingCity?.value || '';
                this.billingPostalCode = insured?.BillingPostalCode?.value || '';
                this.billingState = insured?.BillingState?.value || '';
                this.billingCountry = insured?.BillingCountry?.value || '';
            } else if (
                recordTypeName === 'Home Warranty' &&
                (policy?.Address_1__c?.value ||
                    policy?.City__c?.value ||
                    policy?.Postal_Code__c?.value ||
                    policy?.State__c?.value)
            ) {
                this.keyword = 'plumber","electrician';
                this.accountAddressFound = true;
                this.billingStreet = policy?.Address_1__c?.value || '';
                this.billingCity = policy?.City__c?.value || '';
                this.billingPostalCode = policy?.Postal_Code__c?.value || '';
                this.billingState = policy?.State__c?.value || '';
            }

            if (this.accountAddressFound) {
                this.serviceCompany = [
                    this.billingStreet,
                    this.billingCity,
                    this.billingState,
                    this.billingPostalCode
                ]
                    .filter(Boolean)
                    .join(' ');
                this.handleSearch();
            } else if (this.activeSearchSeq === 0) {
                this.loadInitialServiceCenters();
            }
        } else if (error) {
            this.isRecordLoaded = true;
            this.isError = true;
            this.placeholdererrorText = Error_Message;
            // eslint-disable-next-line @lwc/lwc/no-async-operation
            setTimeout(() => {
                this.isError = false;
                this.placeholdererrorText = '';
            }, 10000);
        }
    }

    renderedCallback() {
        if (!this.modalWidthAdjusted) {
            const modal = document.querySelectorAll('.slds-modal__container');
            if (modal.length > 0) {
                modal[0].style.minWidth = '900px';
                this.modalWidthAdjusted = true;
            }
        }
        const awsmodal = document.querySelectorAll('.slds-modal__header');
        if (awsmodal.length > 0) {
            awsmodal[0].style.top = '0%';
        }
    }

    async loadInitialServiceCenters() {
        const requestSeq = ++this.activeSearchSeq;
        this.isSearching = true;
        try {
            const result = await getServiceCentersByLocation({
                lat: null,
                lng: null,
                city: null,
                state: null,
                postalCode: null
            });
            if (this.isStaleSearch(requestSeq)) {
                return;
            }
            this.setServiceCenterAccounts(result || []);
        } catch (error) {
            console.error('Error loading Service Center Accounts:', error);
        } finally {
            if (!this.isStaleSearch(requestSeq)) {
                this.isSearching = false;
            }
        }
    }

    setServiceCenterAccounts(wrappers) {
        this.serviceCenterMapAccounts = wrappers || [];
        this.allServiceCenterAccounts = this.sortAccountsByLaborRate(
            this.serviceCenterMapAccounts.map(account => this.formatAccountCard(account))
        );
        this.applyFacilityFilters();
    }

    formatAccountCard(account) {
        const hasLaborRate = account.laborRate !== null && account.laborRate !== undefined;
        const hasDistance = account.distanceMiles !== null && account.distanceMiles !== undefined;
        return {
            ...account,
            address: [
                account.BillingStreet,
                account.BillingCity,
                account.BillingState,
                account.BillingPostalCode,
                account.BillingCountry
            ]
                .filter(Boolean)
                .join(', '),
            hasLaborRate,
            hasDistance,
            distanceLabel: hasDistance ? `${account.distanceMiles} mi` : '',
            ratingLabel: account.rating || 'Not Rated',
            preferredLabel: account.preferred ? 'Yes' : 'No',
            selectButtonVariant:
                this.selectedAccountId === account.Id ? 'brand' : 'neutral'
        };
    }

    formatGooglePlaceCard(marker) {
        const address =
            marker.address ||
            [
                marker.location?.Street,
                marker.location?.City,
                marker.location?.State,
                marker.location?.PostalCode,
                marker.location?.Country
            ]
                .filter(Boolean)
                .join(', ');

        return {
            value: marker.value,
            title: marker.title,
            address,
            phone: marker.phone || 'N/A',
            selectButtonVariant:
                this.selectedMarkerValue === marker.value ? 'brand' : 'neutral'
        };
    }

    sortAccountsByLaborRate(accounts) {
        return [...accounts].sort((a, b) => {
            const aHasRate = a.laborRate !== null && a.laborRate !== undefined;
            const bHasRate = b.laborRate !== null && b.laborRate !== undefined;

            if (aHasRate && bHasRate && a.laborRate !== b.laborRate) {
                return Number(a.laborRate) - Number(b.laborRate);
            }
            if (aHasRate !== bHasRate) {
                return aHasRate ? -1 : 1;
            }

            const aHasDist = a.distanceMiles !== null && a.distanceMiles !== undefined;
            const bHasDist = b.distanceMiles !== null && b.distanceMiles !== undefined;
            if (aHasDist && bHasDist && a.distanceMiles !== b.distanceMiles) {
                return Number(a.distanceMiles) - Number(b.distanceMiles);
            }

            return (a.Name || '').localeCompare(b.Name || '');
        });
    }

    handleServiceCompanyChange(event) {
        this.serviceCompany = event.target.value;
    }

    handleFacilityTypeChange(event) {
        this.selectedFacilityType = event.detail.value || 'all';
        this.applyFacilityFilters();
    }

    applyFacilityFilters() {
        const onlyPreferred = this.selectedFacilityType === 'preferred';
        const onlyKnown = this.selectedFacilityType === 'known';
        const hideGoogle = onlyPreferred || onlyKnown;

        this.serviceCenterAccounts = (this.allServiceCenterAccounts || [])
            .filter(account => !onlyPreferred || account.preferred === true)
            .map(account => ({
                ...account,
                selectButtonVariant:
                    this.selectedAccountId === account.Id ? 'brand' : 'neutral'
            }));

        this.mapMarkers = (this.allMapMarkers || []).filter(marker => {
            if (!hideGoogle) {
                return true;
            }
            if (marker.value === 'USER_LOCATION') {
                return true;
            }
            if (onlyPreferred) {
                return Boolean(marker.accountId) && marker.preferred === true;
            }
            return Boolean(marker.accountId);
        });

        this.googlePlaceCards = hideGoogle
            ? []
            : (this.allMapMarkers || [])
                  .filter(marker => !marker.accountId && marker.value !== 'USER_LOCATION')
                  .map(marker => this.formatGooglePlaceCard(marker));
    }

    handleMarkerSelect(event) {
        const markerValue = event.detail.selectedMarkerValue;
        const selectedMarker = this.mapMarkers.find(
            element => element.value === markerValue
        );

        if (!selectedMarker) {
            return;
        }

        if (selectedMarker.title === 'Your Location') {
            this.clearSelection();
            return;
        }

        this.applyMarkerSelection(selectedMarker);
    }

    handleSelectAccountCard(event) {
        const accountId = event.currentTarget.dataset.id;
        const matchedMarker = this.mapMarkers.find(
            marker => marker.accountId === accountId || marker.value === accountId
        );

        if (matchedMarker) {
            this.selectMarkerAndCenter(matchedMarker);
            return;
        }

        const matchedAccount = this.allServiceCenterAccounts.find(
            acc => acc.Id === accountId
        );
        if (!matchedAccount) {
            return;
        }

        this.applyMarkerSelection(this.buildSalesforceMarker(matchedAccount));
    }

    handleSelectGoogleMarkerCard(event) {
        const markerValue = event.currentTarget.dataset.markerValue;
        const matchedMarker = this.mapMarkers.find(
            marker => marker.value === markerValue
        );
        if (matchedMarker) {
            this.selectMarkerAndCenter(matchedMarker);
        }
    }

    selectMarkerAndCenter(marker) {
        this.center = marker;
        this.applyMarkerSelection(marker);
    }

    applyMarkerSelection(selectedMarker) {
        this.selectedServiceCenter = [selectedMarker];
        this.selectedMarkerValue = selectedMarker.value;
        this.repairShopName = selectedMarker.title || '';
        this.street = selectedMarker.location?.Street || '';
        this.city = selectedMarker.location?.City || '';
        this.state = selectedMarker.location?.State || '';
        this.postalCode = selectedMarker.location?.PostalCode || '';
        this.country = selectedMarker.location?.Country || '';
        this.phone = selectedMarker.phone || '';

        this.selectedAccountId = selectedMarker.accountId || null;
        this.selectedEmail = selectedMarker.email || 'N/A';
        this.selectedFax = selectedMarker.repairFax || 'N/A';
        this.selectedLaborRate = selectedMarker.laborRate;
        this.selectedRating = selectedMarker.rating || '';
        this.draftRating = selectedMarker.rating || '';
        this.selectedDistanceMiles = selectedMarker.distanceMiles;
        this.isMarkerSelected = true;

        this.applyFacilityFilters();
    }

    clearSelection() {
        this.selectedServiceCenter = [];
        this.selectedMarkerValue = null;
        this.repairShopName = '';
        this.street = '';
        this.city = '';
        this.state = '';
        this.postalCode = '';
        this.country = '';
        this.phone = '';
        this.selectedAccountId = null;
        this.selectedEmail = '';
        this.selectedFax = '';
        this.selectedLaborRate = null;
        this.selectedRating = '';
        this.draftRating = '';
        this.selectedDistanceMiles = null;
        this.isMarkerSelected = false;
        this.applyFacilityFilters();
    }

    handleRatingChange(event) {
        this.draftRating = event.detail.value;
    }

    async handleSaveRating() {
        if (!this.selectedAccountId) {
            return;
        }

        this.isSavingRating = true;
        try {
            await updateServiceCenterRating({
                accountId: this.selectedAccountId,
                rating: this.draftRating
            });

            this.selectedRating = this.draftRating;
            this.updateLocalRatingState(this.selectedAccountId, this.draftRating);

            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Service Center rating updated.',
                    variant: 'success'
                })
            );
        } catch (error) {
            const message =
                error?.body?.message || error?.message || Error_Message;
            this.dispatchEvent(
                new ShowToastEvent({
                    title: message,
                    variant: 'error'
                })
            );
        } finally {
            this.isSavingRating = false;
        }
    }

    updateLocalRatingState(accountId, newRating) {
        this.serviceCenterMapAccounts = (this.serviceCenterMapAccounts || []).map(acc =>
            acc.Id === accountId ? { ...acc, rating: newRating } : acc
        );

        this.allServiceCenterAccounts = (this.allServiceCenterAccounts || []).map(acc =>
            acc.Id === accountId
                ? { ...acc, rating: newRating, ratingLabel: newRating || 'Not Rated' }
                : acc
        );

        this.allMapMarkers = (this.allMapMarkers || []).map(marker => {
            if (marker.accountId !== accountId) {
                return marker;
            }
            const updatedAcc = this.serviceCenterMapAccounts.find(acc => acc.Id === accountId);
            return {
                ...marker,
                rating: newRating,
                description: this.buildSalesforceMarkerDescription(updatedAcc || marker)
            };
        });

        this.applyFacilityFilters();
    }

    async handleSaveSelection() {
        if (this.isSavingSelection) {
            return;
        }
        if (!this.selectedServiceCenter || this.selectedServiceCenter.length === 0) {
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Please select a repair shop.',
                    variant: 'error'
                })
            );
            return;
        }

        this.isSavingSelection = true;
        try {
            const hasRatingUpdate =
                (this.draftRating || '') !== (this.selectedRating || '');
            const selectionPayload = this.selectedServiceCenter.map((marker, idx) =>
                idx === 0 && hasRatingUpdate
                    ? {
                          ...marker,
                          rating: this.draftRating || null,
                          hasRatingUpdate: true
                      }
                    : marker
            );

            const result = await insertAccount({
                selectedServiceCenter: JSON.stringify(selectionPayload),
                claimRecordId: this.recordId
            });

            if (result === Account_Success) {
                this.isClosing = true;
                this.dispatchEvent(
                    new ShowToastEvent({
                        title: Account_Success,
                        variant: 'success'
                    })
                );

                if (this.recordId) {
                    await notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
                }
                this.dispatchEvent(new CloseActionScreenEvent());
            } else {
                this.dispatchEvent(
                    new ShowToastEvent({
                        title: result || Error_Message,
                        variant: 'error'
                    })
                );
            }
        } catch (error) {
            const message =
                error?.body?.message || error?.message || Error_Message;
            let title = message;

            if (message.includes('FIELD_CUSTOM_VALIDATION_EXCEPTION')) {
                title = message.split('EXCEPTION,')[1]?.trim() || message;
                title = title.replace(/: \[\]$/, '');
            }

            this.dispatchEvent(
                new ShowToastEvent({
                    title,
                    variant: 'error',
                    mode: 'sticky'
                })
            );
        } finally {
            this.isSavingSelection = false;
        }
    }

    isStaleSearch(requestSeq) {
        return requestSeq !== this.activeSearchSeq || this.isClosing || this.isDisconnected;
    }

    isPhoneNumber(value) {
        const trimmed = (value || '').trim();
        if (!trimmed || /[a-zA-Z]/.test(trimmed) || !/^[+\d\s().-]+$/.test(trimmed)) {
            return false;
        }
        const phoneDigits = trimmed.replace(/\D/g, '');
        return (
            phoneDigits.length === 10 ||
            (phoneDigits.length === 11 && phoneDigits.startsWith('1')) ||
            (trimmed.startsWith('+') &&
                phoneDigits.length >= 10 &&
                phoneDigits.length <= 15)
        );
    }

    normalizePhoneNumber(value) {
        const digits = (value || '').replace(/\D/g, '');
        return digits.length >= 10 ? digits.slice(-10) : digits;
    }

    normalizeTextToken(value) {
        return (value || '').trim().toLowerCase().replace(/[^a-z0-9]/g, '');
    }

    normalizeZip5(value) {
        return (value || '').trim().slice(0, 5);
    }

    async handleSearch() {
        const requestSeq = ++this.activeSearchSeq;
        this.isRecordLoaded = true;
        this.isSearching = true;
        try {
            this.clearSelection();

            if (!this.serviceCompany) {
                return;
            }

            if (this.isPhoneNumber(this.serviceCompany)) {
                await this.handlePhoneSearch(requestSeq);
                return;
            }

            await this.handleAddressSearch(requestSeq);
        } catch (error) {
            if (!this.isStaleSearch(requestSeq)) {
                console.error('Search Error:', error);
                this.dispatchEvent(
                    new ShowToastEvent({
                        title: Error_Message,
                        variant: 'error'
                    })
                );
            }
        } finally {
            if (!this.isStaleSearch(requestSeq)) {
                this.isSearching = false;
            }
        }
    }

    async handlePhoneSearch(requestSeq) {
        const [phoneSearchResult, salesforcePhoneMatches] = await Promise.all([
            searchServiceCenterByPhone({ phoneNumber: this.serviceCompany }),
            findServiceCentersByPhone({ phoneNumber: this.serviceCompany })
        ]);
        if (this.isStaleSearch(requestSeq)) {
            return;
        }

        const phoneSearchData = JSON.parse(phoneSearchResult || '{}');
        const places = phoneSearchData.places || [];
        const searchedPhone = this.normalizePhoneNumber(this.serviceCompany);

        const matchingPlaces = places.filter(place => {
            const returnedPhone = this.normalizePhoneNumber(
                place?.nationalPhoneNumber
            );
            return (
                searchedPhone.length === 10 &&
                returnedPhone.length === 10 &&
                searchedPhone === returnedPhone
            );
        });

        this.serviceCenterMapAccounts = salesforcePhoneMatches || [];
        this.allServiceCenterAccounts = this.sortAccountsByLaborRate(
            this.serviceCenterMapAccounts.map(acc => this.formatAccountCard(acc))
        );

        const salesforceMarkers = this.serviceCenterMapAccounts
            .filter(
                account =>
                    account.BillingLatitude != null &&
                    account.BillingLongitude != null
            )
            .map(account => this.buildSalesforceMarker(account));

        const googleMarkers = [];
        matchingPlaces.forEach(place => {
            if (!place?.location || !place?.formattedAddress) {
                return;
            }

            const googleMarker = this.buildGooglePlaceMarker(place);
            const matchedAccount = this.findMatchingSalesforceAccount(
                googleMarker,
                this.serviceCenterMapAccounts
            );

            if (matchedAccount) {
                const sfMarker = salesforceMarkers.find(
                    m => m.accountId === matchedAccount.Id
                );
                if (sfMarker) {
                    sfMarker.id = sfMarker.id || googleMarker.id;
                    sfMarker.website = sfMarker.website || googleMarker.website;
                }
                return;
            }

            googleMarkers.push(googleMarker);
        });

        this.allMapMarkers = [...salesforceMarkers, ...googleMarkers];
        this.applyFacilityFilters();

        if (this.mapMarkers.length > 0) {
            const firstMarker = this.mapMarkers[0];
            this.center = firstMarker;
            this.accountAddressFound = true;
            this.applyMarkerSelection(firstMarker);
        } else if (this.allServiceCenterAccounts.length > 0) {
            this.accountAddressFound = true;
            const firstAccount = this.allServiceCenterAccounts[0];
            this.applyMarkerSelection(this.buildSalesforceMarker(firstAccount));
        } else {
            this.accountAddressFound = false;
            this.dispatchEvent(
                new ShowToastEvent({
                    title: No_Location_Found_Error,
                    variant: 'error'
                })
            );
        }
    }

    async handleAddressSearch(requestSeq) {
        const geocodeResult = await getGeocodeData({
            address: this.serviceCompany
        });
        if (this.isStaleSearch(requestSeq)) {
            return;
        }
        const geocodeData = JSON.parse(geocodeResult || '{}');

        if (!geocodeData.results || geocodeData.results.length === 0) {
            this.accountAddressFound = false;
            this.dispatchEvent(
                new ShowToastEvent({
                    title: No_Location_Found_Error,
                    variant: 'error'
                })
            );
            return;
        }

        const firstResult = geocodeData.results[0];
        const location = firstResult.geometry.location;
        const components = firstResult.address_components || [];

        const cityComp = components.find(c => c.types.includes('locality'));
        const stateComp = components.find(c =>
            c.types.includes('administrative_area_level_1')
        );
        const zipComp = components.find(c => c.types.includes('postal_code'));

        const searchCity = cityComp?.long_name || this.billingCity || '';
        const searchState =
            stateComp?.short_name || stateComp?.long_name || this.billingState || '';
        const searchZip =
            zipComp?.short_name || zipComp?.long_name || this.billingPostalCode || '';

        const [serviceStationsResult, salesforceAccounts] = await Promise.all([
            getNearbyServiceStations({
                lat: location.lat,
                lng: location.lng,
                keyword: this.keyword || 'car_repair'
            }),
            getServiceCentersByLocation({
                lat: location.lat,
                lng: location.lng,
                city: searchCity,
                state: searchState,
                postalCode: searchZip
            })
        ]);
        if (this.isStaleSearch(requestSeq)) {
            return;
        }

        const serviceStationsData = JSON.parse(serviceStationsResult || '{}');
        this.serviceCenterMapAccounts = salesforceAccounts || [];
        this.allServiceCenterAccounts = this.sortAccountsByLaborRate(
            this.serviceCenterMapAccounts.map(acc => this.formatAccountCard(acc))
        );

        const allMarkers = this.createMarkers(
            location.lat,
            location.lng,
            serviceStationsData.places || [],
            geocodeData
        );

        this.allMapMarkers = [...allMarkers];
        this.applyFacilityFilters();
        this.accountAddressFound = true;
    }

    createMarkers(userLat, userLng, serviceStations, geoCodedata) {
        const address = geoCodedata.results[0].formatted_address || '';
        const streetParts = address.split(',');
        const components = geoCodedata.results[0].address_components || [];
        const stateComp = components.find(x =>
            x.types.includes('administrative_area_level_1')
        );
        const zipComp = components.find(x => x.types.includes('postal_code'));

        this.billingStreet = (streetParts[0] || '').trim();
        this.billingCity = (streetParts[1] || '').trim();
        this.billingState = stateComp ? stateComp.long_name : '';
        this.billingCountry = (streetParts[3] || '').trim();
        this.billingPostalCode = zipComp ? zipComp.long_name : '';

        const userMarker = {
            location: {
                Street: this.billingStreet,
                City: this.billingCity,
                State: this.billingState,
                PostalCode: this.billingPostalCode,
                Country: this.billingCountry,
                Latitude: userLat,
                Longitude: userLng
            },
            value: 'USER_LOCATION',
            title: 'Your Location',
            description: this.serviceCompany,
            id: this.serviceCompany,
            icon: 'utility:pinned',
            mapIcon: USER_PIN_ICON
        };
        this.center = userMarker;

        const salesforceMarkers = (this.serviceCenterMapAccounts || [])
            .filter(
                account =>
                    account.BillingLatitude != null &&
                    account.BillingLongitude != null
            )
            .map(account => this.buildSalesforceMarker(account));

        const serviceStationMarkers = [];
        (serviceStations || []).forEach(element => {
            if (
                element?.postalAddress?.addressLines &&
                element?.postalAddress?.locality &&
                element?.postalAddress?.administrativeArea &&
                element?.postalAddress?.postalCode &&
                element?.formattedAddress &&
                element?.location?.latitude != null &&
                element?.location?.longitude != null
            ) {
                const googleMarker = this.buildGooglePlaceMarker(element);
                const matchedAccount = this.findMatchingSalesforceAccount(
                    googleMarker,
                    this.serviceCenterMapAccounts
                );

                if (matchedAccount) {
                    const sfMarker = salesforceMarkers.find(
                        m => m.accountId === matchedAccount.Id
                    );
                    if (sfMarker) {
                        sfMarker.website = sfMarker.website || googleMarker.website;
                    }
                    return;
                }

                serviceStationMarkers.push(googleMarker);
            }
        });

        return [userMarker, ...salesforceMarkers, ...serviceStationMarkers];
    }

    findMatchingSalesforceAccount(googleMarker, salesforceAccounts) {
        if (!googleMarker || !salesforceAccounts || salesforceAccounts.length === 0) {
            return null;
        }

        const googlePlaceId = googleMarker.id || googleMarker.value;
        const googlePhone = this.normalizePhoneNumber(googleMarker.phone);
        const googleName = this.normalizeTextToken(googleMarker.title);
        const googleStreet = this.normalizeTextToken(googleMarker.location?.Street);
        const googleZip5 = this.normalizeZip5(googleMarker.location?.PostalCode);

        return (
            salesforceAccounts.find(account => {
                if (
                    googlePlaceId &&
                    account.googlePlaceId &&
                    account.googlePlaceId === googlePlaceId
                ) {
                    return true;
                }

                const sfPhone = this.normalizePhoneNumber(account.Phone);
                if (
                    googlePhone.length === 10 &&
                    sfPhone.length === 10 &&
                    googlePhone === sfPhone
                ) {
                    return true;
                }

                const sfName = this.normalizeTextToken(account.Name);
                const sfStreet = this.normalizeTextToken(account.BillingStreet);
                const sfZip5 = this.normalizeZip5(account.BillingPostalCode);

                if (googleName && sfName && googleName === sfName) {
                    if (googleStreet && sfStreet && googleStreet === sfStreet) {
                        return true;
                    }
                    if (googleZip5 && sfZip5 && googleZip5 === sfZip5) {
                        return true;
                    }
                }

                return false;
            }) || null
        );
    }

    buildGooglePlaceMarker(place) {
        const country =
            place?.postalAddress?.regionCode ||
            (place?.formattedAddress
                ? place.formattedAddress
                      .substring(place.formattedAddress.lastIndexOf(',') + 1)
                      .trim()
                : 'US');

        return {
            location: {
                Street: place?.postalAddress?.addressLines
                    ? place.postalAddress.addressLines.join(', ')
                    : '',
                City: place?.postalAddress?.locality || '',
                State: place?.postalAddress?.administrativeArea || '',
                PostalCode: place?.postalAddress?.postalCode || '',
                Country: country,
                Latitude: place.location.latitude,
                Longitude: place.location.longitude
            },
            value: place.id,
            title: place?.displayName?.text || '',
            description: place?.shortFormattedAddress || '',
            id: place.id,
            address: place.formattedAddress,
            phone: place?.nationalPhoneNumber || '',
            website: place?.websiteUri || ''
        };
    }

    buildSalesforceMarker(account) {
        return {
            location: {
                Street: account.BillingStreet || '',
                City: account.BillingCity || '',
                State: account.BillingState || '',
                PostalCode: account.BillingPostalCode || '',
                Country: account.BillingCountry || '',
                Latitude:
                    account.BillingLatitude != null
                        ? Number(account.BillingLatitude)
                        : null,
                Longitude:
                    account.BillingLongitude != null
                        ? Number(account.BillingLongitude)
                        : null
            },
            title: account.Name,
            description: this.buildSalesforceMarkerDescription(account),
            value: account.Id,
            id: account.googlePlaceId || account.Id,
            accountId: account.Id,
            phone: account.Phone || '',
            website: account.Website || '',
            email: account.email || '',
            repairFax: account.repairFax || '',
            laborRate: account.laborRate,
            rating: account.rating || '',
            distanceMiles: account.distanceMiles,
            preferred: account.preferred,
            mapIcon: SALESFORCE_PIN_ICON
        };
    }

    buildSalesforceMarkerDescription(account) {
        const laborRateVal = account.laborRate;
        const phoneVal = account.Phone || account.phone;
        const faxVal = account.repairFax;
        const emailVal = account.email;
        const ratingVal = account.rating;

        return [
            phoneVal ? `Phone: ${phoneVal}` : '',
            faxVal ? `Fax: ${faxVal}` : '',
            emailVal ? `Email: ${emailVal}` : '',
            laborRateVal !== null && laborRateVal !== undefined
                ? `Labor Rate: $${laborRateVal}`
                : '',
            ratingVal ? `Rating: ${ratingVal}` : ''
        ]
            .filter(Boolean)
            .join(' | ');
    }

    get mapMarkersHasElements() {
        return this.mapMarkers.length > 0;
    }

    get hasSelectedLaborRate() {
        return (
            this.selectedLaborRate !== null &&
            this.selectedLaborRate !== undefined
        );
    }

    get hasSelectedDistance() {
        return (
            this.selectedDistanceMiles !== null &&
            this.selectedDistanceMiles !== undefined
        );
    }

    get selectedRatingDisplay() {
        return this.selectedRating || 'Not Rated';
    }

    get showNoAddressCard() {
        return this.isRecordLoaded && !this.isSearching && !this.accountAddressFound;
    }

    get showNoServiceCentersMessage() {
        return !this.isSearching && this.serviceCenterAccounts.length === 0;
    }

    get showGoogleServiceCentersCard() {
        return (
            this.selectedFacilityType === 'all' &&
            (this.accountAddressFound || this.googlePlaceCards.length > 0)
        );
    }

    get showNoGoogleServiceCentersMessage() {
        return !this.isSearching && this.googlePlaceCards.length === 0;
    }
}
