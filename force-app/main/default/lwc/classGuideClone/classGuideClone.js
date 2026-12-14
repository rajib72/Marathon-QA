import { LightningElement, api } from 'lwc';
import { CloseActionScreenEvent } from 'lightning/actions';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { NavigationMixin } from 'lightning/navigation';
import getGuide from '@salesforce/apex/ClassGuideActionsController.getGuide';
import cloneGuide from '@salesforce/apex/ClassGuideActionsController.cloneGuide';

function errorText(error) {
    if (!error) return 'Unknown error';
    if (error.body && error.body.message) return error.body.message;
    if (error.message) return error.message;
    return JSON.stringify(error);
}

// MIB-150 Clone Guide: new guide starts inactive, its rules Pending, so classes can be adjusted first.
export default class ClassGuideClone extends NavigationMixin(LightningElement) {
    _recordId;
    loaded = false;
    loading = true;
    busy = false;
    error;
    guide;
    name = '';
    partner;
    purchaseType = '';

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
            this.guide = await getGuide({ guideId: this._recordId });
            this.name = `${this.guide.name} (copy)`.substring(0, 50);
            this.partner = this.guide.partner;
            this.purchaseType = this.guide.purchaseType || '';
        } catch (e) {
            this.error = errorText(e);
        } finally {
            this.loading = false;
        }
    }

    get partnerOptions() {
        return ((this.guide && this.guide.partnerOptions) || []).map((v) => ({ label: v, value: v }));
    }
    get purchaseTypeOptions() {
        const opts = ((this.guide && this.guide.purchaseTypeOptions) || []).map((v) => ({ label: v, value: v }));
        return [{ label: 'New and Used (blank)', value: '' }, ...opts];
    }
    get ruleText() {
        if (!this.guide) return '';
        return `${this.guide.activeRuleCount} active rule(s) will be copied. The new guide starts inactive and its rules wait until you activate it, so you can adjust classes first.`;
    }
    get cantSave() {
        return this.busy || !this.name || !this.partner;
    }

    handleName(event) {
        this.name = event.detail.value;
    }
    handlePartner(event) {
        this.partner = event.detail.value;
    }
    handlePurchaseType(event) {
        this.purchaseType = event.detail.value;
    }
    handleCancel() {
        this.dispatchEvent(new CloseActionScreenEvent());
    }

    async handleSave() {
        this.busy = true;
        this.error = undefined;
        try {
            const newId = await cloneGuide({
                sourceId: this._recordId,
                name: this.name,
                partner: this.partner,
                purchaseType: this.purchaseType
            });
            this.dispatchEvent(new ShowToastEvent({ title: 'Guide cloned', message: `${this.name} was created (inactive).`, variant: 'success' }));
            this.dispatchEvent(new CloseActionScreenEvent());
            this[NavigationMixin.Navigate]({
                type: 'standard__recordPage',
                attributes: { recordId: newId, objectApiName: 'Class_Guide__c', actionName: 'view' }
            });
        } catch (e) {
            this.error = errorText(e);
        } finally {
            this.busy = false;
        }
    }
}