import { createElement } from '@lwc/engine-dom';
import SearchPreferredServiceCenters from 'c/searchPreferredServiceCenters';
import getGeocodeData from '@salesforce/apex/GoogleMapsController.getGeocodeData';
import getNearbyServiceStations from '@salesforce/apex/GoogleMapsController.getNearbyServiceStations';
import searchServiceCenterByPhone from '@salesforce/apex/GoogleMapsController.searchServiceCenterByPhone';
import getServiceCentersByLocation from '@salesforce/apex/GoogleMapsController.getServiceCentersByLocation';
import findServiceCentersByPhone from '@salesforce/apex/GoogleMapsController.findServiceCentersByPhone';
import insertAccount from '@salesforce/apex/GoogleMapsController.insertAccount';
import updateServiceCenterRating from '@salesforce/apex/GoogleMapsController.updateServiceCenterRating';
import getRatingOptions from '@salesforce/apex/GoogleMapsController.getRatingOptions';
import { getRecord } from 'lightning/uiRecordApi';

jest.mock(
    '@salesforce/apex/GoogleMapsController.getGeocodeData',
    () => ({ default: jest.fn() }),
    { virtual: true }
);
jest.mock(
    '@salesforce/apex/GoogleMapsController.getNearbyServiceStations',
    () => ({ default: jest.fn() }),
    { virtual: true }
);
jest.mock(
    '@salesforce/apex/GoogleMapsController.searchServiceCenterByPhone',
    () => ({ default: jest.fn() }),
    { virtual: true }
);
jest.mock(
    '@salesforce/apex/GoogleMapsController.getServiceCentersByLocation',
    () => ({ default: jest.fn() }),
    { virtual: true }
);
jest.mock(
    '@salesforce/apex/GoogleMapsController.findServiceCentersByPhone',
    () => ({ default: jest.fn() }),
    { virtual: true }
);
jest.mock(
    '@salesforce/apex/GoogleMapsController.insertAccount',
    () => ({ default: jest.fn() }),
    { virtual: true }
);
jest.mock(
    '@salesforce/apex/GoogleMapsController.updateServiceCenterRating',
    () => ({ default: jest.fn() }),
    { virtual: true }
);
jest.mock(
    '@salesforce/apex/GoogleMapsController.getRatingOptions',
    () => ({ default: jest.fn() }),
    { virtual: true }
);

const MOCK_SERVICE_CENTERS = [
    {
        Id: '001000000000001AAA',
        Name: 'Expensive Preferred Shop',
        BillingStreet: '100 Main St',
        BillingCity: 'Austin',
        BillingState: 'TX',
        BillingPostalCode: '78701',
        BillingCountry: 'US',
        BillingLatitude: 30.2672,
        BillingLongitude: -97.7431,
        Phone: '5125551111',
        repairFax: '5125550001',
        email: 'preferred@example.com',
        rating: '4 Star',
        laborRate: 140,
        preferred: true,
        distanceMiles: 1.2
    },
    {
        Id: '001000000000002AAA',
        Name: 'Low Rate Known Shop',
        BillingStreet: '200 Oak St',
        BillingCity: 'Austin',
        BillingState: 'TX',
        BillingPostalCode: '78701',
        BillingCountry: 'US',
        BillingLatitude: 30.268,
        BillingLongitude: -97.742,
        Phone: '5125552222',
        repairFax: '5125550002',
        email: 'known@example.com',
        rating: '5 Star',
        laborRate: 85,
        preferred: false,
        distanceMiles: 2.4
    }
];

async function flushPromises() {
    await Promise.resolve();
    await Promise.resolve();
}

describe('c-search-preferred-service-centers', () => {
    afterEach(() => {
        while (document.body.firstChild) {
            document.body.removeChild(document.body.firstChild);
        }
        jest.clearAllMocks();
    });

    it('loads service centers sorted by lowest labor rate and applies facility filters', async () => {
        getServiceCentersByLocation.mockResolvedValue(MOCK_SERVICE_CENTERS);
        getGeocodeData.mockResolvedValue(
            JSON.stringify({
                results: [
                    {
                        formatted_address: '100 Main St, Austin, TX 78701, USA',
                        geometry: { location: { lat: 30.2672, lng: -97.7431 } },
                        address_components: [
                            { long_name: 'Austin', short_name: 'Austin', types: ['locality'] },
                            { long_name: 'Texas', short_name: 'TX', types: ['administrative_area_level_1'] },
                            { long_name: '78701', short_name: '78701', types: ['postal_code'] }
                        ]
                    }
                ]
            })
        );
        getNearbyServiceStations.mockResolvedValue(JSON.stringify({ places: [] }));

        const element = createElement('c-search-preferred-service-centers', {
            is: SearchPreferredServiceCenters
        });
        document.body.appendChild(element);

        getRatingOptions.emit([{ label: '5 Star', value: '5 Star' }]);
        await flushPromises();

        const facilityCombo = element.shadowRoot.querySelector('lightning-combobox[name="facilityType"]');
        expect(facilityCombo).not.toBeNull();
        expect(facilityCombo.value).toBe('all');

        const cardsBeforeFilter = element.shadowRoot.querySelectorAll('.slds-box strong');
        expect(cardsBeforeFilter[0].textContent).toBe('Low Rate Known Shop');
        expect(cardsBeforeFilter[1].textContent).toBe('Expensive Preferred Shop');

        facilityCombo.value = 'preferred';
        facilityCombo.dispatchEvent(new CustomEvent('change', { detail: { value: 'preferred' } }));
        await flushPromises();

        const cardsAfterFilter = element.shadowRoot.querySelectorAll('.slds-box strong');
        expect(cardsAfterFilter.length).toBe(1);
        expect(cardsAfterFilter[0].textContent).toBe('Expensive Preferred Shop');

        facilityCombo.value = 'known';
        facilityCombo.dispatchEvent(new CustomEvent('change', { detail: { value: 'known' } }));
        await flushPromises();

        expect(element.shadowRoot.querySelectorAll('.slds-box strong').length).toBe(2);

        facilityCombo.value = 'all';
        facilityCombo.dispatchEvent(new CustomEvent('change', { detail: { value: 'all' } }));
        await flushPromises();

        expect(element.shadowRoot.querySelectorAll('.slds-box strong').length).toBe(2);
    });

    it('deduplicates Google Places matching Salesforce phone and allows rating update', async () => {
        getServiceCentersByLocation.mockResolvedValue(MOCK_SERVICE_CENTERS);
        getGeocodeData.mockResolvedValue(
            JSON.stringify({
                results: [
                    {
                        formatted_address: '100 Main St, Austin, TX 78701, USA',
                        geometry: { location: { lat: 30.2672, lng: -97.7431 } },
                        address_components: [
                            { long_name: 'Austin', short_name: 'Austin', types: ['locality'] },
                            { long_name: 'Texas', short_name: 'TX', types: ['administrative_area_level_1'] },
                            { long_name: '78701', short_name: '78701', types: ['postal_code'] }
                        ]
                    }
                ]
            })
        );
        getNearbyServiceStations.mockResolvedValue(
            JSON.stringify({
                places: [
                    {
                        id: 'GOOGLE_DUP_1',
                        displayName: { text: 'Duplicate Google Name' },
                        formattedAddress: '100 Main St, Austin, TX 78701, US',
                        nationalPhoneNumber: '(512) 555-1111',
                        location: { latitude: 30.2672, longitude: -97.7431 },
                        postalAddress: {
                            addressLines: ['100 Main St'],
                            locality: 'Austin',
                            administrativeArea: 'TX',
                            postalCode: '78701'
                        }
                    }
                ]
            })
        );
        updateServiceCenterRating.mockResolvedValue('Rating updated successfully.');
        insertAccount.mockResolvedValue('Repair shop added successfully.');

        const element = createElement('c-search-preferred-service-centers', {
            is: SearchPreferredServiceCenters
        });
        element.recordId = '0Zk000000000001AAA';
        document.body.appendChild(element);

        getRecord.emit({
            fields: {
                PolicyNumber: {
                    value: {
                        fields: {
                            RecordType: { value: { fields: { Name: { value: 'Auto Warranty' } } } },
                            NameInsured: {
                                value: {
                                    fields: {
                                        BillingStreet: { value: '100 Main St' },
                                        BillingCity: { value: 'Austin' },
                                        BillingState: { value: 'TX' },
                                        BillingPostalCode: { value: '78701' },
                                        BillingCountry: { value: 'US' }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        });
        await flushPromises();
        await flushPromises();

        const mapEl = element.shadowRoot.querySelector('lightning-map');
        expect(mapEl).not.toBeNull();
        // 1 user location marker + 2 unique Salesforce markers (duplicate Google Place excluded)
        expect(mapEl.mapMarkers.length).toBe(3);

        const selectBtns = element.shadowRoot.querySelectorAll('lightning-button[data-id]');
        selectBtns[0].click();
        await flushPromises();

        const combobox = element.shadowRoot.querySelector('lightning-combobox[name="rating"]');
        expect(combobox).not.toBeNull();
        combobox.dispatchEvent(new CustomEvent('change', { detail: { value: '5 Star' } }));

        const saveRatingBtn = Array.from(
            element.shadowRoot.querySelectorAll('lightning-button')
        ).find(btn => btn.label === 'Save Rating');
        saveRatingBtn.click();
        await flushPromises();

        expect(updateServiceCenterRating).toHaveBeenCalledWith({
            accountId: '001000000000002AAA',
            rating: '5 Star'
        });
    });

    it('merges Salesforce phone results with Google phone search results', async () => {
        getServiceCentersByLocation.mockResolvedValue([]);
        searchServiceCenterByPhone.mockResolvedValue(JSON.stringify({ places: [] }));
        findServiceCentersByPhone.mockResolvedValue([MOCK_SERVICE_CENTERS[0]]);

        const element = createElement('c-search-preferred-service-centers', {
            is: SearchPreferredServiceCenters
        });
        document.body.appendChild(element);
        await flushPromises();

        const searchInput = element.shadowRoot.querySelector('lightning-input[type="text"]');
        searchInput.value = '512-555-1111';
        searchInput.dispatchEvent(new CustomEvent('change', { detail: { value: '512-555-1111' } }));

        const searchBtn = element.shadowRoot.querySelector('.search_nearBy_button');
        searchBtn.click();
        await flushPromises();
        await flushPromises();

        expect(findServiceCentersByPhone).toHaveBeenCalledWith({ phoneNumber: '512-555-1111' });
        expect(searchServiceCenterByPhone).toHaveBeenCalledWith({ phoneNumber: '512-555-1111' });
    });

    it('treats addresses containing 10 or more total digits as address searches rather than phone numbers', async () => {
        getGeocodeData.mockResolvedValue(
            JSON.stringify({
                results: [
                    {
                        formatted_address: '1241 Roger Ave Apt 119, Swansea, IL 62226, USA',
                        geometry: { location: { lat: 38.5323, lng: -89.9884 } },
                        address_components: [
                            { long_name: 'Swansea', short_name: 'Swansea', types: ['locality'] },
                            { long_name: 'Illinois', short_name: 'IL', types: ['administrative_area_level_1'] },
                            { long_name: '62226', short_name: '62226', types: ['postal_code'] }
                        ]
                    }
                ]
            })
        );
        getNearbyServiceStations.mockResolvedValue(JSON.stringify({ places: [] }));
        getServiceCentersByLocation.mockResolvedValue([]);

        const element = createElement('c-search-preferred-service-centers', {
            is: SearchPreferredServiceCenters
        });
        document.body.appendChild(element);
        await flushPromises();

        const searchInput = element.shadowRoot.querySelector('lightning-input[type="text"]');
        searchInput.value = '1241 ROGER AVE APT 119 SWANSEA IL 62226';
        searchInput.dispatchEvent(
            new CustomEvent('change', {
                detail: { value: '1241 ROGER AVE APT 119 SWANSEA IL 62226' }
            })
        );

        const searchBtn = element.shadowRoot.querySelector('.search_nearBy_button');
        searchBtn.click();
        await flushPromises();
        await flushPromises();

        expect(getGeocodeData).toHaveBeenCalledWith({
            address: '1241 ROGER AVE APT 119 SWANSEA IL 62226'
        });
        expect(findServiceCentersByPhone).not.toHaveBeenCalled();
        expect(searchServiceCenterByPhone).not.toHaveBeenCalled();
    });

    it('renders hidden map list-view and shows non-duplicate Google Maps cards below Salesforce cards', async () => {
        getServiceCentersByLocation.mockResolvedValue(MOCK_SERVICE_CENTERS);
        getGeocodeData.mockResolvedValue(
            JSON.stringify({
                results: [
                    {
                        formatted_address: '100 Main St, Austin, TX 78701, USA',
                        geometry: { location: { lat: 30.2672, lng: -97.7431 } },
                        address_components: [
                            { long_name: 'Austin', short_name: 'Austin', types: ['locality'] },
                            { long_name: 'Texas', short_name: 'TX', types: ['administrative_area_level_1'] },
                            { long_name: '78701', short_name: '78701', types: ['postal_code'] }
                        ]
                    }
                ]
            })
        );
        getNearbyServiceStations.mockResolvedValue(
            JSON.stringify({
                places: [
                    {
                        id: 'GOOGLE_UNIQUE_1',
                        displayName: { text: 'Fresh Google Body Shop' },
                        formattedAddress: '500 Congress Ave, Austin, TX 78701, US',
                        nationalPhoneNumber: '(512) 555-9999',
                        location: { latitude: 30.268, longitude: -97.744 },
                        postalAddress: {
                            addressLines: ['500 Congress Ave'],
                            locality: 'Austin',
                            administrativeArea: 'TX',
                            postalCode: '78701'
                        }
                    }
                ]
            })
        );

        const element = createElement('c-search-preferred-service-centers', {
            is: SearchPreferredServiceCenters
        });
        document.body.appendChild(element);
        await flushPromises();

        const searchInput = element.shadowRoot.querySelector('lightning-input[type="text"]');
        searchInput.value = 'Austin, TX';
        searchInput.dispatchEvent(new CustomEvent('change', { detail: { value: 'Austin, TX' } }));
        element.shadowRoot.querySelector('.search_nearBy_button').click();
        await flushPromises();
        await flushPromises();

        const mapEl = element.shadowRoot.querySelector('lightning-map');
        expect(mapEl).not.toBeNull();
        expect(mapEl.listView).toBe('hidden');

        const sfList = element.shadowRoot.querySelector('.salesforce-service-centers-list');
        const googleList = element.shadowRoot.querySelector('.google-service-centers-list');
        expect(sfList).not.toBeNull();
        expect(googleList).not.toBeNull();
        expect(sfList.compareDocumentPosition(googleList) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();

        const googleSelectBtn = googleList.querySelector('lightning-button[data-marker-value="GOOGLE_UNIQUE_1"]');
        expect(googleSelectBtn).not.toBeNull();
        googleSelectBtn.click();
        await flushPromises();

        expect(element.shadowRoot.textContent).toContain('Fresh Google Body Shop');
        expect(mapEl.mapMarkers.length).toBe(4);

        // Switching Facility Type to Preferred hides Google pins, Google cards, and non-Preferred SF accounts
        const facilityCombo = element.shadowRoot.querySelector('lightning-combobox[name="facilityType"]');
        facilityCombo.value = 'preferred';
        facilityCombo.dispatchEvent(new CustomEvent('change', { detail: { value: 'preferred' } }));
        await flushPromises();

        expect(mapEl.mapMarkers.length).toBe(2);
        expect(sfList.querySelectorAll('.slds-box').length).toBe(1);
        expect(element.shadowRoot.querySelector('.google-service-centers-list')).toBeNull();

        // Switching Facility Type to Known shows all SF accounts (no field filter) and hides Google results
        facilityCombo.value = 'known';
        facilityCombo.dispatchEvent(new CustomEvent('change', { detail: { value: 'known' } }));
        await flushPromises();

        expect(mapEl.mapMarkers.length).toBe(3);
        expect(sfList.querySelectorAll('.slds-box').length).toBe(2);
        expect(element.shadowRoot.querySelector('.google-service-centers-list')).toBeNull();

        facilityCombo.value = 'all';
        facilityCombo.dispatchEvent(new CustomEvent('change', { detail: { value: 'all' } }));
        await flushPromises();

        expect(mapEl.mapMarkers.length).toBe(4);
        expect(sfList.querySelectorAll('.slds-box').length).toBe(2);
        expect(element.shadowRoot.querySelector('.google-service-centers-list')).not.toBeNull();
    });

    it('includes changed rating in Save Selection and skips re-search on record refresh', async () => {
        getServiceCentersByLocation.mockResolvedValue(MOCK_SERVICE_CENTERS);
        getGeocodeData.mockResolvedValue(
            JSON.stringify({
                results: [
                    {
                        formatted_address: '100 Main St, Austin, TX 78701, USA',
                        geometry: { location: { lat: 30.2672, lng: -97.7431 } },
                        address_components: [
                            { long_name: 'Austin', short_name: 'Austin', types: ['locality'] },
                            { long_name: 'Texas', short_name: 'TX', types: ['administrative_area_level_1'] },
                            { long_name: '78701', short_name: '78701', types: ['postal_code'] }
                        ]
                    }
                ]
            })
        );
        getNearbyServiceStations.mockResolvedValue(JSON.stringify({ places: [] }));
        insertAccount.mockResolvedValue('Repair shop added successfully.');

        const element = createElement('c-search-preferred-service-centers', {
            is: SearchPreferredServiceCenters
        });
        element.recordId = '0Zk000000000001AAA';
        document.body.appendChild(element);

        const claimPayload = {
            fields: {
                PolicyNumber: {
                    value: {
                        fields: {
                            RecordType: { value: { fields: { Name: { value: 'Auto Warranty' } } } },
                            NameInsured: {
                                value: {
                                    fields: {
                                        BillingStreet: { value: '100 Main St' },
                                        BillingCity: { value: 'Austin' },
                                        BillingState: { value: 'TX' },
                                        BillingPostalCode: { value: '78701' },
                                        BillingCountry: { value: 'US' }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        };
        getRecord.emit(claimPayload);
        await flushPromises();
        await flushPromises();

        expect(getGeocodeData).toHaveBeenCalledTimes(1);

        const selectBtns = element.shadowRoot.querySelectorAll('lightning-button[data-id]');
        selectBtns[0].click();
        await flushPromises();

        const combobox = element.shadowRoot.querySelector('lightning-combobox[name="rating"]');
        combobox.dispatchEvent(new CustomEvent('change', { detail: { value: '3 Star' } }));

        const saveSelectionBtn = Array.from(
            element.shadowRoot.querySelectorAll('lightning-button')
        ).find(btn => btn.label === 'Save Selection');
        saveSelectionBtn.click();
        await flushPromises();

        expect(insertAccount).toHaveBeenCalledTimes(1);
        const sentPayload = JSON.parse(insertAccount.mock.calls[0][0].selectedServiceCenter);
        expect(sentPayload[0].hasRatingUpdate).toBe(true);
        expect(sentPayload[0].rating).toBe('3 Star');

        // Re-emitting record update after notifyRecordUpdateAvailable must not re-search
        getRecord.emit(claimPayload);
        await flushPromises();
        expect(getGeocodeData).toHaveBeenCalledTimes(1);
    });
});
