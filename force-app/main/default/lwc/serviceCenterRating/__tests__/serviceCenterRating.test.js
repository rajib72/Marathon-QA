import { createElement } from '@lwc/engine-dom';
import ServiceCenterRating from 'c/serviceCenterRating';
import { getRecord } from 'lightning/uiRecordApi';
import getRatingOptions from '@salesforce/apex/GoogleMapsController.getRatingOptions';
import updateServiceCenterRating from '@salesforce/apex/GoogleMapsController.updateServiceCenterRating';

jest.mock(
    '@salesforce/apex/GoogleMapsController.getRatingOptions',
    () => ({ default: jest.fn() }),
    { virtual: true }
);
jest.mock(
    '@salesforce/apex/GoogleMapsController.updateServiceCenterRating',
    () => ({ default: jest.fn() }),
    { virtual: true }
);

async function flushPromises() {
    await Promise.resolve();
    await Promise.resolve();
}

describe('c-service-center-rating', () => {
    afterEach(() => {
        while (document.body.firstChild) {
            document.body.removeChild(document.body.firstChild);
        }
        jest.clearAllMocks();
    });

    it('renders and saves rating for Service_Center accounts', async () => {
        updateServiceCenterRating.mockResolvedValue('Rating updated successfully.');

        const element = createElement('c-service-center-rating', {
            is: ServiceCenterRating
        });
        element.recordId = '001000000000001AAA';
        document.body.appendChild(element);

        getRatingOptions.emit([
            { label: '4 Star', value: '4 Star' },
            { label: '5 Star', value: '5 Star' }
        ]);
        getRecord.emit({
            fields: {
                Rating: { value: '4 Star' },
                RecordType: {
                    value: {
                        fields: {
                            DeveloperName: { value: 'Service_Center' }
                        }
                    }
                }
            }
        });
        await flushPromises();

        const combobox = element.shadowRoot.querySelector('lightning-combobox');
        expect(combobox).not.toBeNull();
        combobox.dispatchEvent(new CustomEvent('change', { detail: { value: '5 Star' } }));

        const saveBtn = element.shadowRoot.querySelector('lightning-button');
        saveBtn.click();
        await flushPromises();

        expect(updateServiceCenterRating).toHaveBeenCalledWith({
            accountId: '001000000000001AAA',
            rating: '5 Star'
        });
    });

    it('hides rating card for non-Service_Center accounts', async () => {
        const element = createElement('c-service-center-rating', {
            is: ServiceCenterRating
        });
        element.recordId = '001000000000009AAA';
        document.body.appendChild(element);

        getRecord.emit({
            fields: {
                Rating: { value: null },
                RecordType: {
                    value: {
                        fields: {
                            DeveloperName: { value: 'Dealer' }
                        }
                    }
                }
            }
        });
        await flushPromises();

        const card = element.shadowRoot.querySelector('lightning-card');
        expect(card).toBeNull();
    });
});
