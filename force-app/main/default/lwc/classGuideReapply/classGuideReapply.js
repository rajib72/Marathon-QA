import { LightningElement, api } from 'lwc';
import { CloseActionScreenEvent } from 'lightning/actions';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import reapplyGuide from '@salesforce/apex/ClassGuideActionsController.reapplyGuide';

function errorText(error) {
    if (!error) return 'Unknown error';
    if (error.body && error.body.message) return error.body.message;
    if (error.message) return error.message;
    return JSON.stringify(error);
}

// MIB-150 Re-apply Guide: re-checks every VIN against the guide's active rules in the background.
export default class ClassGuideReapply extends LightningElement {
    @api recordId;
    busy = false;
    error;

    handleCancel() {
        this.dispatchEvent(new CloseActionScreenEvent());
    }

    async handleConfirm() {
        this.busy = true;
        this.error = undefined;
        try {
            const message = await reapplyGuide({ guideId: this.recordId });
            this.dispatchEvent(new ShowToastEvent({ title: 'Re-apply Guide', message, variant: 'success' }));
            notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
            this.dispatchEvent(new CloseActionScreenEvent());
        } catch (e) {
            this.error = errorText(e);
        } finally {
            this.busy = false;
        }
    }
}