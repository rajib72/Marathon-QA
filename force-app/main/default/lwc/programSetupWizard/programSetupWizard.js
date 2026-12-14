import { LightningElement, api, track, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { NavigationMixin } from 'lightning/navigation';
import LightningConfirm from 'lightning/confirm';
import load from '@salesforce/apex/ProgramSetupController.load';
import wizardData from '@salesforce/apex/ProgramSetupController.wizardData';
import routesFor from '@salesforce/apex/ProgramSetupController.routes';
import saveSetup from '@salesforce/apex/ProgramSetupController.saveSetup';
import stepOptions from '@salesforce/apex/ProgramSetupController.stepOptions';
import saveSteps from '@salesforce/apex/ProgramSetupController.saveSteps';
import saveCoverages from '@salesforce/apex/ProgramSetupController.saveCoverages';
import attachFile from '@salesforce/apex/ProgramSetupController.attachFile';
import clearFile from '@salesforce/apex/ProgramSetupController.clearFile';
import start from '@salesforce/apex/ProgramSetupController.start';
import rerun from '@salesforce/apex/ProgramSetupController.rerun';

// MIB-100 Program Setup wizard. Fields appear as they're needed; sets, coverage levels and matrices are
// picked from what Dealer_Code_Lookup, State_Set_Guide and the expression sets hold today.

const SCREENS = [
    { value: 'details', label: 'Setup' },
    { value: 'coverages', label: 'Coverage levels' },
    { value: 'steps', label: 'Steps' },
    { value: 'run', label: 'Run' }
];
const POLL_MS = 5000;
const NEW_VALUE = '__new__';
const OTHER = '__other__';
const SETUP_TYPES = [
    { label: 'New client', value: 'New_Client' },
    { label: 'New program for an existing client', value: 'New_Program' },
    { label: 'New matrix versions for an existing program (e.g. new rates)', value: 'Partial' }
];
// What a New Matrix Versions (Partial) setup changes. Surcharge only for Auto.
const MATRIX_TYPES = [
    { label: 'Rate matrices', value: 'Rate' },
    { label: 'Option matrices', value: 'Option' },
    { label: 'Surcharge matrices', value: 'Surcharge', autoOnly: true }
];
const CONTRACT_TYPES = [
    { label: 'Auto', value: 'Auto' },
    { label: 'Home', value: 'Home' }
];
// Setup field => where its options come from.
const SET_FIELDS = [
    { field: 'Rate_Set__c', label: 'Rate set', key: 'rateSet' },
    { field: 'Option_Set__c', label: 'Option set', key: 'optionSets' },
    { field: 'Surcharge_Set__c', label: 'Surcharge set', key: 'surchargeSets', autoOnly: true },
    { field: 'State_Set__c', label: 'State set', key: 'stateSet' },
    { field: 'Class_Guide__c', label: 'Class guide', key: 'classGuide' }
];
// Matrix kind => coverage fields, setup set field, lookup key, expression set.
const KINDS = [
    { kind: 'Rate', matrixField: 'Rate_Matrix__c', fileField: 'Rate_File__c', setField: 'Rate_Set__c', key: 'rateSet', set: 'Rate_Sets' },
    { kind: 'Option', matrixField: 'Option_Matrix__c', fileField: 'Option_File__c', setField: 'Option_Set__c', key: 'optionSets', set: 'Options_Sets' },
    { kind: 'Surcharge', matrixField: 'Surcharge_Matrix__c', fileField: 'Surcharge_File__c', setField: 'Surcharge_Set__c', key: 'surchargeSets', set: 'Surcharge_Sets', autoOnly: true }
];
const STATUS_LABELS = {
    Draft: 'Draft', Ready: 'Ready', In_Progress: 'Running', Completed: 'Completed',
    Completed_Manual_Steps: 'Completed (manual steps left)', Failed: 'Failed'
};
const STEP_STATUS_LABELS = {
    Not_Started: 'Not started', Running: 'Running', Done: 'Done', Failed: 'Failed',
    Skipped: 'Skipped', Manual: 'Manual'
};

function distinct(values) {
    return [...new Set(values.filter(v => v))].sort((a, b) => a.localeCompare(b));
}

export default class ProgramSetupWizard extends NavigationMixin(LightningElement) {
    @api recordId;

    setupId;
    data;
    screen = 'details';
    @track form = {};
    @track newValues = {};
    @track rows = [];
    lookups;
    routes = {};
    routesLoading = false;
    routeErrors = [];
    options = [];
    selectedSteps = [];
    busy = false;
    errorText;
    firstLoad = true;
    timer;
    nextKey = 0;

    screens = SCREENS;
    setupTypes = SETUP_TYPES;
    contractTypes = CONTRACT_TYPES;
    csvFormats = ['.csv'];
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
        this.loadLookups();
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

    async loadLookups() {
        try {
            this.lookups = await wizardData();
        } catch (e) {
            this.lookups = { programs: [], stateSets: [], coverageLevelIds: {}, warnings: [this.message(e)] };
        }
    }

    // ------------------------------------------------------------------ general getters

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
    get lookupWarnings() { return this.lookups && this.lookups.warnings && this.lookups.warnings.length ? this.lookups.warnings.join(' ') : null; }
    get noSteps() { return !this.data || this.data.steps.length === 0; }
    get log() { return this.setup && this.setup.Log__c ? this.setup.Log__c : 'Nothing yet.'; }
    get startDisabled() { return this.locked || this.selectedSteps.length === 0; }
    get startLabel() { return this.noSteps ? 'Start run' : 'Run remaining steps'; }

    // ------------------------------------------------------------------ screen 1 getters (what shows when)

    get setupType() { return this.form.Setup_Type__c; }
    get isNewClient() { return this.setupType === 'New_Client'; }
    get isPartial() { return this.setupType === 'Partial'; }
    get isNewSetup() { return this.setupType === 'New_Client' || this.setupType === 'New_Program'; }
    get isAuto() { return this.form.Contract_Type__c !== 'Home'; }
    get showClient() { return this.setupType === 'New_Program'; }
    get clientLabel() { return 'Client'; }
    get showMatrixTypes() { return this.isPartial && !!this.form.Contract_Type__c; }
    get matrixTypeOptions() { return MATRIX_TYPES.filter(t => !t.autoOnly || this.isAuto).map(t => ({ label: t.label, value: t.value })); }
    /** The matrix types chosen for a New Matrix Versions setup (only ones valid for the contract type). */
    get matrixTypes() {
        const valid = this.matrixTypeOptions.map(o => o.value);
        return (this.form.Matrix_Types__c || '').split(';').filter(v => v && valid.includes(v));
    }
    get showSourceProduct() { return !!this.setupType && !!this.form.Contract_Type__c; }
    get sourceProductLabel() { return this.isPartial ? 'Program (product) to change' : 'Copy from product'; }
    get sourceProductHelp() {
        return this.isPartial
            ? 'The product whose matrices you are changing.'
            : 'The existing product the new program starts from. Its sets, coverage levels and matrices are the starting point.';
    }
    get showNewProduct() { return this.isNewSetup && !!this.form.Source_Product__c; }
    get showSets() { return this.isNewSetup && !!this.form.Source_Product__c; }
    get showPartialSummary() { return this.isPartial && !!this.form.Source_Product__c; }

    get programs() { return this.lookups ? this.lookups.programs : []; }

    get productOptions() {
        return distinct(this.programs.map(p => p.product)).map(v => ({ label: v, value: v }));
    }

    /** The source product's rows from Dealer_Code_Lookup. */
    get sourceRows() {
        const product = this.form.Source_Product__c;
        return product ? this.programs.filter(p => p.product === product) : [];
    }

    get setFieldsView() {
        return SET_FIELDS.filter(s => !s.autoOnly || this.isAuto).map(s => {
            const sourceValues = distinct(this.sourceRows.map(r => r[s.key]));
            let all = this.programs.map(p => p[s.key]);
            if (s.key === 'stateSet' && this.lookups) {
                all = all.concat(this.lookups.stateSets.map(r => r.stateSet));
            }
            const others = distinct(all).filter(v => !sourceValues.includes(v));
            const options = [
                ...sourceValues.map(v => ({ label: v + '  (used by ' + this.form.Source_Product__c + ')', value: v })),
                ...others.map(v => ({ label: v, value: v })),
                { label: 'New value...', value: NEW_VALUE }
            ];
            const value = this.newValues[s.field] !== undefined ? NEW_VALUE : this.form[s.field];
            return {
                ...s,
                options,
                value,
                isNew: value === NEW_VALUE,
                newValue: this.newValues[s.field] || '',
                newLabel: 'New ' + s.label.toLowerCase(),
                help: sourceValues.length > 1
                    ? 'The source product uses more than one ' + s.label.toLowerCase() + '. Pick the one to copy.'
                    : null
            };
        });
    }

    get partialSummary() {
        const lines = [];
        SET_FIELDS.filter(s => !s.autoOnly || this.isAuto).forEach(s => {
            const v = distinct(this.sourceRows.map(r => r[s.key]));
            lines.push({ labelKey: s.field + '-l', valueKey: s.field + '-v', label: s.label, value: v.length ? v.join(', ') : '(none)' });
        });
        return lines;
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
                this.form = this.toForm(d.setup);
                this.newValues = {};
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

    toForm(s) {
        const f = { Id: s.Id };
        ['Setup_Type__c', 'Contract_Type__c', 'Effective_Date__c', 'Client__c', 'New_Client_Name__c',
            'New_Client_Account_Number__c', 'Source_Product__c', 'Product__c', 'Rate_Set__c', 'Option_Set__c',
            'Surcharge_Set__c', 'State_Set__c', 'Class_Guide__c', 'Notes__c', 'Matrix_Types__c'].forEach(k => { f[k] = s[k] || null; });
        return f;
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
            Surcharge_Matrix__c: c.Surcharge_Matrix__c,
            files: {},
            other: {}
        };
        KINDS.forEach(k => {
            const fileId = c[k.fileField];
            row.files[k.kind] = fileId ? { id: fileId, name: fileNames[fileId] || fileId } : null;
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
            this.show(target);
        }
    }

    next() {
        const i = SCREENS.findIndex(s => s.value === this.screen);
        this.show(SCREENS[Math.min(i + 1, SCREENS.length - 1)].value);
    }

    back() {
        const i = SCREENS.findIndex(s => s.value === this.screen);
        this.show(SCREENS[Math.max(i - 1, 0)].value);
    }

    show(screen) {
        this.screen = screen;
        if (screen === 'coverages') {
            this.loadRoutes();
        }
    }

    handlePick(event) {
        this.setupId = event.detail.recordId;
        this.data = null;
        this.rows = [];
        this.form = {};
        this.newValues = {};
        this.firstLoad = true;
        this.screen = 'details';
        this.stopPolling();
        if (this.setupId) {
            this.refresh();
        }
    }

    newSetup() {
        this.firstLoad = true;
        this.setupId = null;
        this.data = null;
        this.rows = [];
        this.form = {};
        this.newValues = {};
        this.screen = 'details';
        this.stopPolling();
    }

    openRecord() {
        this[NavigationMixin.Navigate]({
            type: 'standard__recordPage',
            attributes: { recordId: this.setupId, objectApiName: 'Program_Setup__c', actionName: 'view' }
        });
    }

    // ------------------------------------------------------------------ screen 1: setup details

    handleField(event) {
        const field = event.target.dataset.field;
        const value = event.detail && event.detail.recordId !== undefined
            ? event.detail.recordId
            : (event.detail && event.detail.value !== undefined ? event.detail.value : event.target.value);
        this.form = { ...this.form, [field]: value || null };
        if (field === 'Source_Product__c') {
            this.prefillSets();
        }
    }

    /** When the source product changes, preselect the sets it uses (if it uses only one of each). */
    prefillSets() {
        const f = { ...this.form };
        this.newValues = {};
        SET_FIELDS.forEach(s => {
            const values = distinct(this.sourceRows.map(r => r[s.key]));
            f[s.field] = values.length === 1 ? values[0] : null;
        });
        this.form = f;
    }

    handleMatrixTypes(event) {
        this.form = { ...this.form, Matrix_Types__c: event.detail.value.length ? event.detail.value.join(';') : null };
    }

    handleSetChoice(event) {
        const field = event.target.dataset.field;
        const value = event.detail.value;
        if (value === NEW_VALUE) {
            this.newValues = { ...this.newValues, [field]: '' };
            this.form = { ...this.form, [field]: null };
        } else {
            const nv = { ...this.newValues };
            delete nv[field];
            this.newValues = nv;
            this.form = { ...this.form, [field]: value };
        }
    }

    handleNewValue(event) {
        const field = event.target.dataset.field;
        this.newValues = { ...this.newValues, [field]: event.target.value };
        this.form = { ...this.form, [field]: event.target.value || null };
    }

    /** The record to save: only the fields this setup type shows. */
    setupRecord() {
        const f = this.form;
        const rec = { sobjectType: 'Program_Setup__c', Setup_Type__c: f.Setup_Type__c, Contract_Type__c: f.Contract_Type__c,
            Effective_Date__c: f.Effective_Date__c, Source_Product__c: f.Source_Product__c, Notes__c: f.Notes__c };
        if (f.Id) {
            rec.Id = f.Id;
        }
        if (this.isNewClient) {
            rec.New_Client_Name__c = f.New_Client_Name__c;
            rec.New_Client_Account_Number__c = f.New_Client_Account_Number__c;
        } else if (this.setupType === 'New_Program') {
            rec.Client__c = f.Client__c;
        }
        if (this.isPartial) {
            rec.Matrix_Types__c = this.matrixTypes.join(';') || null;
        }
        if (this.isNewSetup) {
            rec.Product__c = f.Product__c;
            SET_FIELDS.filter(s => !s.autoOnly || this.isAuto).forEach(s => { rec[s.field] = f[s.field]; });
        }
        return rec;
    }

    checkSetup() {
        const f = this.form;
        const missing = [];
        if (!f.Setup_Type__c) missing.push('Setup type');
        if (!f.Contract_Type__c) missing.push('Contract type');
        if (!f.Effective_Date__c) missing.push('Start/Effective date');
        if (this.isNewClient && !f.New_Client_Name__c) missing.push('New client name');
        if (this.setupType === 'New_Program' && !f.Client__c) missing.push('Client');
        if (!f.Source_Product__c) missing.push(this.sourceProductLabel);
        if (this.isPartial && this.matrixTypes.length === 0) missing.push('What to update');
        if (this.isNewSetup) {
            SET_FIELDS.filter(s => !s.autoOnly || this.isAuto).forEach(s => {
                if (!f[s.field]) missing.push(s.label);
            });
        }
        return missing;
    }

    async saveDetails() {
        const missing = this.checkSetup();
        if (missing.length) {
            this.errorText = 'Fill in: ' + missing.join(', ') + '.';
            return;
        }
        this.busy = true;
        this.errorText = null;
        try {
            this.setupId = await saveSetup({ setup: this.setupRecord() });
            this.toast('Saved', 'Setup details saved.', 'success');
            this.busy = false;
            await this.refresh();
            this.show('coverages');
        } catch (e) {
            this.busy = false;
            this.errorText = this.message(e);
        }
    }

    // ------------------------------------------------------------------ screen 2: coverage levels

    async loadRoutes() {
        const wanted = KINDS.filter(k => !k.autoOnly || this.isAuto).map(k => k.set).filter(s => !this.routes[s]);
        if (!wanted.length) {
            return;
        }
        this.routesLoading = true;
        this.routeErrors = [];
        const loaded = { ...this.routes };
        await Promise.all(wanted.map(async set => {
            try {
                loaded[set] = await routesFor({ setName: set });
            } catch (e) {
                this.routeErrors = [...this.routeErrors, set + ': ' + this.message(e)];
            }
        }));
        this.routes = loaded;
        this.routesLoading = false;
    }

    get routeErrorText() { return this.routeErrors.length ? 'Matrix lists not loaded (' + this.routeErrors.join('; ') + '). You can still type matrix names.' : null; }
    get noRows() { return this.rows.length === 0; }

    get coverageLevelIds() { return this.lookups ? this.lookups.coverageLevelIds : {}; }

    get coverageNameById() {
        const m = {};
        Object.keys(this.coverageLevelIds).forEach(n => { m[this.coverageLevelIds[n]] = n; });
        return m;
    }

    /** Coverage levels the source product uses, as record options. */
    get sourceCoverageOptions() {
        const ids = this.coverageLevelIds;
        return distinct(this.sourceRows.map(r => r.coverageLevel)).map(n => ({
            label: ids[n] ? n : n + ' (no Coverage Level record)',
            value: ids[n] || 'missing:' + n
        }));
    }

    get allCoverageOptions() {
        return Object.keys(this.coverageLevelIds).sort().map(n => ({ label: n, value: this.coverageLevelIds[n] }));
    }

    get rowsView() {
        const byId = this.coverageNameById;
        return this.rows.map((r, i) => {
            const sourceName = byId[r.Source_Coverage_Level__c] || null;
            const newName = r.New_Coverage_Level_Name__c || byId[r.Coverage_Level__c] || sourceName;
            const sourceRow = this.sourceRows.find(p => p.coverageLevel === sourceName);
            const kinds = this.shownKinds.map(k => {
                const routes = this.routes[k.set] || {};
                const sourceSet = sourceRow ? sourceRow[k.key] : null;
                const newSet = this.isNewSetup ? (this.form[k.setField] || sourceSet) : sourceSet;
                const current = newSet && newName ? routes[newSet + '|' + newName] : null;
                const sourceMatrix = sourceSet && sourceName ? routes[sourceSet + '|' + sourceName] : null;
                const sameSet = distinct(Object.keys(routes)
                    .filter(key => newSet && key.startsWith(newSet + '|'))
                    .map(key => routes[key]));
                const opts = [{ label: this.isPartial ? 'Leave as it is' : 'Let the wizard decide (new matrix from the source)', value: '' }];
                const seen = new Set();
                const add = (value, label) => {
                    if (value && !seen.has(value)) {
                        seen.add(value);
                        opts.push({ label, value });
                    }
                };
                add(current, current + '  (routed today for ' + newSet + ' / ' + newName + ')');
                add(sourceMatrix, sourceMatrix + '  (source program\'s matrix)');
                sameSet.forEach(m => add(m, m));
                const value = r[k.matrixField] || '';
                const typed = r.other[k.kind] || (value && !seen.has(value));
                if (typed) {
                    seen.add(value);
                }
                opts.push({ label: 'Other (type a name)...', value: OTHER });
                const file = r.files ? r.files[k.kind] : null;
                return {
                    key: (r.key || i) + k.kind,
                    kind: k.kind,
                    field: k.matrixField,
                    label: k.kind + ' matrix',
                    options: opts,
                    choice: typed ? OTHER : value,
                    showOther: typed,
                    value,
                    fileName: file ? file.name : null,
                    uploadLabel: 'Upload ' + k.kind.toLowerCase() + ' CSV',
                    hint: this.isPartial && !value ? 'No change unless you pick a matrix and upload its file.' : null
                };
            });
            return {
                ...r,
                index: i,
                heading: newName ? 'Coverage level ' + (i + 1) + ': ' + newName : 'Coverage level ' + (i + 1),
                saved: !!r.Id,
                notSaved: !r.Id,
                sourceValue: r.Source_Coverage_Level__c || '',
                existingValue: r.Coverage_Level__c || '',
                kinds
            };
        });
    }

    /** Matrix kinds on the coverage screen: all of them, or only the chosen ones for New Matrix Versions. */
    get shownKinds() {
        return KINDS.filter(k => (!k.autoOnly || this.isAuto) && (!this.isPartial || this.matrixTypes.includes(k.kind)));
    }

    get coverageIntro() {
        if (this.isPartial) {
            return 'One row per coverage level that gets new ' + this.matrixTypes.map(t => t.toLowerCase()).join(', ')
                + ' matrix versions. The lists show the matrices the expression sets route to today.';
        }
        return 'One row per coverage level. The matrix lists come from Rate_Sets, Options_Sets and Surcharge_Sets as they are today.';
    }

    get coverageSourceLabel() { return this.isPartial ? 'Coverage level' : 'Copy from coverage level'; }

    addRow() {
        this.nextKey += 1;
        this.rows = [...this.rows, {
            key: 'new' + this.nextKey, Id: null, Source_Coverage_Level__c: null, New_Coverage_Level_Name__c: null,
            Coverage_Level__c: null, Dealer_Program_Id__c: null, Rate_Matrix__c: null, Option_Matrix__c: null,
            Surcharge_Matrix__c: null, files: {}, other: {}
        }];
    }

    /** One row per coverage level the source product uses (rows already there are kept). */
    addAllSourceLevels() {
        const have = new Set(this.rows.map(r => r.Source_Coverage_Level__c));
        const add = this.sourceCoverageOptions.filter(o => !o.value.startsWith('missing:') && !have.has(o.value));
        add.forEach(o => {
            this.nextKey += 1;
            this.rows = [...this.rows, {
                key: 'new' + this.nextKey, Id: null, Source_Coverage_Level__c: o.value, New_Coverage_Level_Name__c: null,
                Coverage_Level__c: null, Dealer_Program_Id__c: null, Rate_Matrix__c: null, Option_Matrix__c: null,
                Surcharge_Matrix__c: null, files: {}, other: {}
            }];
        });
    }

    removeRow(event) {
        const i = Number(event.currentTarget.dataset.index);
        this.rows = this.rows.filter((r, idx) => idx !== i);
    }

    updateRow(i, changes) {
        this.rows = this.rows.map((r, idx) => (idx === i ? { ...r, ...changes } : r));
    }

    handleRowInput(event) {
        const i = Number(event.target.dataset.index);
        const field = event.target.dataset.field;
        let value = event.detail && event.detail.value !== undefined ? event.detail.value : event.target.value;
        if (typeof value === 'string' && value.startsWith('missing:')) {
            this.errorText = 'There is no Coverage Level record named "' + value.substring(8) + '". Create it first or pick another.';
            return;
        }
        this.updateRow(i, { [field]: value || null });
    }

    handleMatrixChoice(event) {
        const i = Number(event.target.dataset.index);
        const kind = event.target.dataset.kind;
        const field = event.target.dataset.field;
        const value = event.detail.value;
        const row = this.rows[i];
        const other = { ...row.other, [kind]: value === OTHER };
        this.updateRow(i, { other, [field]: value === OTHER ? null : (value || null) });
    }

    handleMatrixTyped(event) {
        const i = Number(event.target.dataset.index);
        const field = event.target.dataset.field;
        this.updateRow(i, { [field]: event.target.value || null });
    }

    async saveRows() {
        const missing = this.rows.findIndex(r => !r.Source_Coverage_Level__c && !r.Coverage_Level__c && !r.New_Coverage_Level_Name__c);
        if (missing >= 0) {
            this.errorText = 'Coverage level ' + (missing + 1) + ': pick a coverage level to copy from, or type a new name.';
            return;
        }
        const records = this.rows.map(r => {
            const rec = { sobjectType: 'Program_Setup_Coverage__c' };
            ['Source_Coverage_Level__c', 'New_Coverage_Level_Name__c', 'Coverage_Level__c', 'Dealer_Program_Id__c',
                'Rate_Matrix__c', 'Option_Matrix__c', 'Surcharge_Matrix__c'].forEach(f => { rec[f] = r[f] || null; });
            if (this.isPartial) {
                rec.New_Coverage_Level_Name__c = null;
                rec.Coverage_Level__c = null;
                rec.Dealer_Program_Id__c = null;
            }
            if (!this.isAuto) {
                rec.Surcharge_Matrix__c = null;
            }
            if (this.isPartial) {
                KINDS.filter(k => !this.matrixTypes.includes(k.kind)).forEach(k => { rec[k.matrixField] = null; });
            }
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