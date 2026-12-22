import { LightningElement, api, wire } from 'lwc';
import { getRecord, notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getRatingOptions from '@salesforce/apex/GoogleMapsController.getRatingOptions';
import updateServiceCenterRating from '@salesforce/apex/GoogleMapsController.updateServiceCenterRating';

const FIELDS = ['Account.Rating', 'Account.RecordType.DeveloperName'];

export default class ServiceCenterRating extends LightningElement {
    @api recordId;

    ratingOptions = [{ label: '-- None --', value: '' }];
    draftRating = '';
    recordTypeDevName = '';
    isSaving = false;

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
    wiredAccount({ data }) {
        if (data) {
            this.draftRating = data.fields?.Rating?.value || '';
            this.recordTypeDevName =
                data.fields?.RecordType?.value?.fields?.DeveloperName?.value || '';
        }
    }

    get isServiceCenter() {
        return this.recordTypeDevName === 'Service_Center';
    }

    handleRatingChange(event) {
        this.draftRating = event.detail.value;
    }

    async handleSave() {
        this.isSaving = true;
        try {
            await updateServiceCenterRating({
                accountId: this.recordId,
                rating: this.draftRating
            });
            await notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Service Center rating updated.',
                    variant: 'success'
                })
            );
        } catch (error) {
            this.dispatchEvent(
                new ShowToastEvent({
                    title: error?.body?.message || error?.message || 'Error updating rating.',
                    variant: 'error'
                })
            );
        } finally {
            this.isSaving = false;
        }
    }
}
