import { LightningElement, api, wire } from 'lwc';
import { getRecord, getFieldValue } from 'lightning/uiRecordApi';
import { NavigationMixin } from 'lightning/navigation';
import getVinDetailLink from '@salesforce/apex/ContractVinDetailController.getVinDetailLink';
import VIN_FIELD from '@salesforce/schema/InsurancePolicy.VIN__c';

// MIB-129: Squish VIN link to the matching VIN Detail record, for the Vehicle tab.
export default class ContractVinDetailLink extends NavigationMixin(LightningElement) {
    @api recordId;

    vin;
    link;
    url;
    loaded = false;
    error;

    @wire(getRecord, { recordId: '$recordId', fields: [VIN_FIELD] })
    wiredContract({ data, error }) {
        if (data) {
            const vin = getFieldValue(data, VIN_FIELD);
            this.vin = vin ? vin.trim() : null;
            if (!this.vin || this.vin.length !== 17) {
                // Nothing to look up; show "No VIN Detail found".
                this.link = null;
                this.loaded = true;
            }
        } else if (error) {
            this.error = error;
            this.loaded = true;
        }
    }

    // Only runs when the VIN is 17 characters (vinParam stays undefined otherwise).
    get vinParam() {
        return this.vin && this.vin.length === 17 ? this.vin : undefined;
    }

    @wire(getVinDetailLink, { vin: '$vinParam' })
    wiredLink({ data, error }) {
        if (data !== undefined) {
            this.link = data;
            this.loaded = true;
            if (data) {
                this[NavigationMixin.GenerateUrl]({
                    type: 'standard__recordPage',
                    attributes: { recordId: data.vinDetailId, objectApiName: 'VIN_Detail__c', actionName: 'view' }
                }).then((url) => {
                    this.url = url;
                });
            }
        } else if (error) {
            this.error = error;
            this.loaded = true;
        }
    }

    get hasLink() {
        return this.loaded && !this.error && this.link;
    }

    get noMatch() {
        return this.loaded && !this.error && !this.link;
    }

    handleClick(event) {
        event.preventDefault();
        this[NavigationMixin.Navigate]({
            type: 'standard__recordPage',
            attributes: { recordId: this.link.vinDetailId, objectApiName: 'VIN_Detail__c', actionName: 'view' }
        });
    }
}