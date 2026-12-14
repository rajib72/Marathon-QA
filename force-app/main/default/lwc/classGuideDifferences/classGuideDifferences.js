import { LightningElement, api } from 'lwc';
import { CloseActionScreenEvent } from 'lightning/actions';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getInfo from '@salesforce/apex/ClassGuideMigrationController.getInfo';
import runReport from '@salesforce/apex/ClassGuideMigrationController.runReport';

function errorText(error) {
    if (!error) return 'Unknown error';
    if (error.body && error.body.message) return error.body.message;
    if (error.message) return error.message;
    return JSON.stringify(error);
}

// MIB-150 Stage 3 Differences Report: dry run of the guide's rules against today's VIN Classes.
export default class ClassGuideDifferences extends LightningElement {
    _recordId;
    info;
    error;
    loading = false;
    busy = false;

    @api
    get recordId() {
        return this._recordId;
    }
    set recordId(value) {
        this._recordId = value;
        if (value) {
            this.load();
        }
    }

    get files() {
        return (this.info && this.info.files ? this.info.files : []).map((f) => ({
            ...f,
            url: `/lightning/r/ContentDocument/${f.documentId}/view`
        }));
    }

    get hasFiles() {
        return this.files.length > 0;
    }

    get runDisabled() {
        return this.busy || this.loading || !this.info || this.info.running || !this.info.activeRuleCount;
    }

    async load() {
        this.loading = true;
        this.error = undefined;
        try {
            this.info = await getInfo({ guideId: this._recordId });
        } catch (e) {
            this.error = errorText(e);
        } finally {
            this.loading = false;
        }
    }

    handleCancel() {
        this.dispatchEvent(new CloseActionScreenEvent());
    }

    async handleRun() {
        this.busy = true;
        this.error = undefined;
        try {
            const message = await runReport({ guideId: this._recordId });
            this.dispatchEvent(new ShowToastEvent({ title: 'Differences Report', message, variant: 'success' }));
            this.dispatchEvent(new CloseActionScreenEvent());
        } catch (e) {
            this.error = errorText(e);
        } finally {
            this.busy = false;
        }
    }
}