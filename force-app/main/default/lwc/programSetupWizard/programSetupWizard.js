import { LightningElement, api, track, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { NavigationMixin } from 'lightning/navigation';
import LightningConfirm from 'lightning/confirm';
import load from '@salesforce/apex/ProgramSetupController.load';
import stepOptions from '@salesforce/apex/ProgramSetupController.stepOptions';
import saveSteps from '@salesforce/apex/ProgramSetupController.saveSteps';
import saveCoverages from '@salesforce/apex/ProgramSetupController.saveCoverages';
import attachFile from '@salesforce/apex/ProgramSetupController.attachFile';
import clearFile from '@salesforce/apex/ProgramSetupController.clearFile';
import start from '@salesforce/apex/ProgramSetupController.start';
import rerun from '@salesforce/apex/ProgramSetupController.rerun';

// MIB-100 Program Setup wizard: setup details, coverage levels (with CSV files), steps, run and progress.

const SCREENS = [
    { value: 'details', label: 'Setup' },
    { value: 'coverages', label: 'Coverage levels' },
    { value: 'steps', label: 'Steps' },
    { value: 'run', label: 'Run' }
];
const KINDS = ['Rate', 'Option', 'Surcharge'];
const POLL_MS = 5000;
const STATUS_LABELS = {
    Draft: 'Draft', Ready: 'Ready', In_Progress: 'Running', Completed: 'Completed',
    Completed_Manual_Steps: 'Completed (manual steps left)', Failed: 'Failed'
};
const STEP_STATUS_LABELS = {
    Not_Started: 'Not started', Running: 'Running', Done: 'Done', Failed: 'Failed',
    Skipped: 'Skipped', Manual: 'Manual'
};

export default class ProgramSetupWizard extends NavigationMixin(LightningElement) {
    @api recordId;

    setupId;
    data;
    screen = 'details';
    @track rows = [];
    options = [];
    selectedSteps = [];
    busy = false;
    errorText;
    firstLoad = true;
    timer;
    nextKey = 0;

    screens = SCREENS;
    csvFormats = ['.csv'];
    setupFields = [
        'Setup_Type__c', 'Contract_Type__c', 'Effective_Date__c', 'Client__c', 'New_Client_Name__c',
        'New_Client_Account_Number__c', 'Source_Product__c', 'Product__c', 'Rate_Set__c', 'Option_Set__c',
        'Surcharge_Set__c', 'State_Set__c', 'Class_Guide__c', 'Notes__c'
    ];
    stepColumns = [
        { label: 'Step', fieldName: 'stepLabel', initialWidth: 190 },
        { label: 'Status', fieldName: 'statusLabel', initialWidth: 110 },
        { label: 'Message', fieldName: 'Message__c', wrapText: true },
        { label: 'Finished', fieldName: 'Finished__c', type: 'date', initialWidth: 160,
            typeAttributes: { month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit' } },
        { type: 'button', initialWidth: 120,
            typeAttributes: { label: 'Run again', name: 'rerun', variant: 'base', disabled: { fieldName: 'cannotRerun' } } }
    ];

    connectedCallback() {
        if (this.recordId) {
            this.setupId = this.recordId;
            this.refresh();
        }
    }

    disconnectedCallback() {
        this.stopPolling();
    }

    @wire(stepOptions)
    wiredOptions({ data }) {
        if (data) {
            this.options = data;
        }
    }

    // ------------------------------------------------------------------ getters

    get hasSetup() { return !!this.setupId; }
    get showPicker() { return !this.recordId; }
    get isDetails() { return this.screen === 'details'; }
    get isCoverages() { return this.screen === 'coverages'; }
    get isSteps() { return this.screen === 'steps'; }
    get isRun() { return this.screen === 'run'; }
    get setup() { return this.data ? this.data.setup : null; }
    get title() { return this.setup ? 'Program Setup ' + this.setup.Name : 'New Program Setup'; }
    get running() { return !!this.setup && this.setup.Status__c === 'In_Progress'; }
    get locked() { return this.running || this.busy; }
    get statusLabel() { return this.setup ? STATUS_LABELS[this.setup.Status__c] || this.setup.Status__c : ''; }
    get isHome() { return !!this.setup && this.setup.Contract_Type__c === 'Home'; }
    get noRows() { return this.rows.length === 0; }
    get rowsView() {
        return this.rows.map((r, i) => ({
            ...r,
            index: i,
            heading: 'Coverage level ' + (i + 1),
            saved: !!r.Id,
            showSurcharge: !this.isHome
        }));
    }
    get noSteps() { return !this.data || this.data.steps.length === 0; }
    get log() { return this.setup && this.setup.Log__c ? this.setup.Log__c : 'Nothing yet.'; }
    get startDisabled() { return this.locked || this.selectedSteps.length === 0; }
    get startLabel() { return this.noSteps ? 'Start run' : 'Run remaining steps'; }

    get stepRows() {
        if (!this.data) {
            return [];
        }
        const labels = {};
        this.options.forEach(o => { labels[o.value] = o.label.replace(' (manual for now)', ''); });
        return this.data.steps.map(s => ({
            ...s,
            stepLabel: labels[s.Step__c] || s.Step__c,
            statusLabel: STEP_STATUS_LABELS[s.Status__c] || s.Status__c,
            cannotRerun: this.running || s.Status__c === 'Not_Started'
        }));
    }

    // ------------------------------------------------------------------ loading

    async refresh() {
        if (!this.setupId) {
            return;
        }
        try {
            const d = await load({ setupId: this.setupId });
            this.data = d;
            this.selectedSteps = d.setup.Steps_Selected__c ? d.setup.Steps_Selected__c.split(';') : [];
            if (!this.busy) {
                this.rows = d.coverages.map(c => this.toRow(c, d.fileNames));
            }
            if (this.firstLoad) {
                this.firstLoad = false;
                if (d.steps.length > 0) {
                    this.screen = 'run';
                }
            }
            if (this.running) {
                this.startPolling();
            } else {
                this.stopPolling();
            }
            this.errorText = null;
        } catch (e) {
            this.errorText = this.message(e);
        }
    }

    toRow(c, fileNames) {
        const row = {
            key: c.Id,
            Id: c.Id,
            Source_Coverage_Level__c: c.Source_Coverage_Level__c,
            New_Coverage_Level_Name__c: c.New_Coverage_Level_Name__c,
            Coverage_Level__c: c.Coverage_Level__c,
            Dealer_Program_Id__c: c.Dealer_Program_Id__c,
            Rate_Matrix__c: c.Rate_Matrix__c,
            Option_Matrix__c: c.Option_Matrix__c,
            Surcharge_Matrix__c: c.Surcharge_Matrix__c
        };
        row.files = KINDS.filter(k => k !== 'Surcharge' || !this.isHome).map(k => {
            const fileId = c[k + '_File__c'];
            return {
                key: c.Id + k,
                kind: k,
                uploadLabel: 'Upload ' + k.toLowerCase() + ' CSV',
                fileId,
                fileName: fileId ? (fileNames[fileId] || fileId) : null
            };
        });
        return row;
    }

    startPolling() {
        if (!this.timer) {
            // eslint-disable-next-line @lwc/lwc/no-async-operation
            this.timer = setInterval(() => this.refresh(), POLL_MS);
        }
    }

    stopPolling() {
        if (this.timer) {
            clearInterval(this.timer);
            this.timer = null;
        }
    }

    // ------------------------------------------------------------------ navigation

    goTo(event) {
        const target = event.currentTarget.dataset.value;
        if (target === 'details' || this.setupId) {
            this.screen = target;
        }
    }

    next() {
        const i = SCREENS.findIndex(s => s.value === this.screen);
        this.screen = SCREENS[Math.min(i + 1, SCREENS.length - 1)].value;
    }

    back() {
        const i = SCREENS.findIndex(s => s.value === this.screen);
        this.screen = SCREENS[Math.max(i - 1, 0)].value;
    }

    handlePick(event) {
        this.setupId = event.detail.recordId;
        this.data = null;
        this.rows = [];
        this.firstLoad = true;
        this.screen = 'details';
        this.stopPolling();
        if (this.setupId) {
            this.refresh();
        }
    }

    newSetup() {
        this.setupId = null;
        this.data = null;
        this.rows = [];
        this.screen = 'details';
        this.stopPolling();
    }

    openRecord() {
        this[NavigationMixin.Navigate]({
            type: 'standard__recordPage',
            attributes: { recordId: this.setupId, objectApiName: 'Program_Setup__c', actionName: 'view' }
        });
    }

    // ------------------------------------------------------------------ screen 1: details

    handleDetailsSaved(event) {
        this.setupId = event.detail.id;
        this.toast('Saved', 'Setup details saved.', 'success');
        this.refresh().then(() => { this.screen = 'coverages'; });
    }

    handleFormError(event) {
        this.errorText = event.detail && event.detail.detail ? event.detail.detail : 'The setup could not be saved.';
    }

    // ------------------------------------------------------------------ screen 2: coverage levels

    addRow() {
        this.nextKey += 1;
        this.rows = [...this.rows, {
            key: 'new' + this.nextKey, Id: null, Source_Coverage_Level__c: null, New_Coverage_Level_Name__c: null,
            Coverage_Level__c: null, Dealer_Program_Id__c: null, Rate_Matrix__c: null, Option_Matrix__c: null,
            Surcharge_Matrix__c: null, files: []
        }];
    }

    removeRow(event) {
        const i = Number(event.currentTarget.dataset.index);
        this.rows = this.rows.filter((r, idx) => idx !== i);
    }

    handleRowInput(event) {
        const i = Number(event.target.dataset.index);
        const field = event.target.dataset.field;
        const value = event.detail && event.detail.recordId !== undefined ? event.detail.recordId : event.target.value;
        this.rows = this.rows.map((r, idx) => (idx === i ? { ...r, [field]: value || null } : r));
    }

    async saveRows() {
        const missing = this.rows.findIndex(r => !r.Source_Coverage_Level__c && !r.Coverage_Level__c && !r.New_Coverage_Level_Name__c);
        if (missing >= 0) {
            this.errorText = 'Coverage level ' + (missing + 1) + ': pick a source coverage level, an existing coverage level or type a new name.';
            return;
        }
        const records = this.rows.map(r => {
            const rec = { sobjectType: 'Program_Setup_Coverage__c' };
            ['Source_Coverage_Level__c', 'New_Coverage_Level_Name__c', 'Coverage_Level__c', 'Dealer_Program_Id__c',
                'Rate_Matrix__c', 'Option_Matrix__c', 'Surcharge_Matrix__c'].forEach(f => { rec[f] = r[f] || null; });
            if (r.Id) {
                rec.Id = r.Id;
            }
            return rec;
        });
        await this.call(() => saveCoverages({ setupId: this.setupId, rows: records }), 'Coverage levels saved.');
    }

    async handleUpload(event) {
        const files = event.detail.files;
        if (!files || files.length === 0) {
            return;
        }
        const { id, kind } = event.target.dataset;
        await this.call(() => attachFile({ coverageId: id, kind, contentDocumentId: files[0].documentId }),
            kind + ' file added.');
    }

    async handleClearFile(event) {
        const { id, kind } = event.currentTarget.dataset;
        await this.call(() => clearFile({ coverageId: id, kind }), kind + ' file removed from this coverage level.');
    }

    // ------------------------------------------------------------------ screen 3: steps

    handleStepsChange(event) {
        this.selectedSteps = event.detail.value;
    }

    async saveStepSelection() {
        await this.call(() => saveSteps({ setupId: this.setupId, steps: this.orderedSteps() }), 'Steps saved.');
    }

    orderedSteps() {
        return this.options.map(o => o.value).filter(v => this.selectedSteps.includes(v));
    }

    async startRun() {
        const ok = await LightningConfirm.open({
            label: 'Start the run?',
            message: 'The wizard will now create matrices, matrix versions and expression set versions in this org '
                + 'for the selected steps. Steps marked "manual for now" only get instructions.',
            theme: 'warning'
        });
        if (!ok) {
            return;
        }
        const saved = await this.call(() => saveSteps({ setupId: this.setupId, steps: this.orderedSteps() }), null);
        if (!saved) {
            return;
        }
        const started = await this.call(() => start({ setupId: this.setupId }), 'Run started. Progress updates every few seconds.');
        if (started) {
            this.screen = 'run';
        }
    }

    // ------------------------------------------------------------------ screen 4: run

    async handleStepAction(event) {
        if (event.detail.action.name !== 'rerun') {
            return;
        }
        const step = event.detail.row;
        const ok = await LightningConfirm.open({
            label: 'Run this step again?',
            message: 'The step starts from the beginning, then the run carries on with the steps after it that are not finished.',
            theme: 'warning'
        });
        if (ok) {
            await this.call(() => rerun({ stepId: step.Id }), 'Step queued again.');
        }
    }

    // ------------------------------------------------------------------ helpers

    async call(fn, successMessage) {
        this.busy = true;
        this.errorText = null;
        let ok = false;
        let err = null;
        try {
            await fn();
            ok = true;
            if (successMessage) {
                this.toast('Done', successMessage, 'success');
            }
        } catch (e) {
            err = this.message(e);
        }
        this.busy = false;
        await this.refresh();
        if (err) {
            this.errorText = err;
        }
        return ok;
    }

    message(e) {
        if (e && e.body) {
            if (e.body.message) {
                return e.body.message;
            }
            if (e.body.pageErrors && e.body.pageErrors.length) {
                return e.body.pageErrors[0].message;
            }
        }
        return e && e.message ? e.message : 'Something went wrong.';
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}