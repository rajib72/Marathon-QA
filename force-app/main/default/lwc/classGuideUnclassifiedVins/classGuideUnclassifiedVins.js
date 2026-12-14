import { LightningElement, api } from 'lwc';
import { CloseActionScreenEvent } from 'lightning/actions';
import { NavigationMixin } from 'lightning/navigation';
import getUnclassified from '@salesforce/apex/ClassGuideActionsController.getUnclassified';

function errorText(error) {
    if (!error) return 'Unknown error';
    if (error.body && error.body.message) return error.body.message;
    if (error.message) return error.message;
    return JSON.stringify(error);
}

const COLUMNS = [
    { label: 'VIN Detail', fieldName: 'link', type: 'url', typeAttributes: { label: { fieldName: 'Name' }, target: '_blank' } },
    { label: 'Squish VIN', fieldName: 'VIN_SIGNI_PATTRN_MASK__c' },
    { label: 'Ethnicity', fieldName: 'Ethnicity__c' },
    { label: 'Make', fieldName: 'MAK_NM__c' },
    { label: 'Model', fieldName: 'MDL_DESC__c' },
    { label: 'Year', fieldName: 'MDL_YR__c', initialWidth: 70 },
    { label: 'Trim', fieldName: 'TRIM_DESC__c' }
];

// MIB-150 Unclassified VINs: count and first 50 VINs that no active rule of the guide matches.
export default class ClassGuideUnclassifiedVins extends NavigationMixin(LightningElement) {
    _recordId;
    loaded = false;
    loading = true;
    error;
    data;
    columns = COLUMNS;

    @api
    get recordId() {
        return this._recordId;
    }
    set recordId(value) {
        this._recordId = value;
        if (value && !this.loaded) {
            this.loaded = true;
            this.load();
        }
    }

    async load() {
        try {
            this.data = await getUnclassified({ guideId: this._recordId });
        } catch (e) {
            this.error = errorText(e);
        } finally {
            this.loading = false;
        }
    }

    get rows() {
        return ((this.data && this.data.rows) || []).map((r) => ({ ...r, link: `/lightning/r/VIN_Detail__c/${r.Id}/view` }));
    }
    get hasRows() {
        return this.rows.length > 0;
    }
    get summary() {
        if (!this.data) return '';
        const n = this.data.count.toLocaleString();
        const shown = this.rows.length < this.data.count ? ` The first ${this.rows.length} are shown.` : '';
        const inactive = this.data.active ? '' : ' The guide is inactive, so this list is cleared when its clean-up runs.';
        return `${n} VINs match no active rule of ${this.data.guideName}.${shown}${inactive}`;
    }

    handleListView() {
        this[NavigationMixin.Navigate]({
            type: 'standard__objectPage',
            attributes: { objectApiName: 'VIN_Detail__c', actionName: 'list' },
            state: { filterName: 'Unclassified_VINs' }
        });
    }
    handleClose() {
        this.dispatchEvent(new CloseActionScreenEvent());
    }
}