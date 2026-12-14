import { LightningElement, api } from 'lwc';
import { CloseActionScreenEvent } from 'lightning/actions';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import getContext from '@salesforce/apex/ClassRuleBuilderController.getContext';
import getMakes from '@salesforce/apex/ClassRuleBuilderController.getMakes';
import getValues from '@salesforce/apex/ClassRuleBuilderController.getValues';
import preview from '@salesforce/apex/ClassRuleBuilderController.preview';
import saveRule from '@salesforce/apex/ClassRuleBuilderController.saveRule';
import getApplyStatus from '@salesforce/apex/ClassRuleBuilderController.getApplyStatus';

// MIB-150 Rule Builder. Criteria values come from VIN Details, scoped by the other criteria.
const MORE_FIELDS = [
    { field: 'Body_Styles__c', label: 'Body Styles' },
    { field: 'Trims__c', label: 'Trims' },
    { field: 'Engines__c', label: 'Engines' },
    { field: 'Cylinders__c', label: 'Cylinders' },
    { field: 'Fuels__c', label: 'Fuels' },
    { field: 'Drives__c', label: 'Drives' },
    { field: 'Tonnages__c', label: 'Tonnages' }
];
const ASPIRATION_OPTIONS = [
    { label: 'Normally Aspirated', value: 'Normally Aspirated' },
    { label: 'Supercharged', value: 'Supercharged' },
    { label: 'Turbocharged', value: 'Turbocharged' }
];
const POLL_MS = 4000;
const POLL_MAX = 45;

function errorText(error) {
    if (!error) return 'Unknown error';
    if (error.body && error.body.message) return error.body.message;
    if (error.message) return error.message;
    return JSON.stringify(error);
}

function toOptions(valueCounts, selected) {
    const opts = (valueCounts || []).map((vc) => ({ label: `${vc.value} (${vc.count})`, value: vc.value }));
    const known = new Set(opts.map((o) => o.value.toUpperCase()));
    // Keep values already on the rule even if no VIN has them any more.
    (selected || []).forEach((v) => {
        if (!known.has(v.toUpperCase())) {
            opts.push({ label: `${v} (0)`, value: v });
        }
    });
    return opts;
}

export default class ClassRuleBuilder extends LightningElement {
    _recordId;
    loaded = false;
    loading = true;
    busy = false;
    error;

    ctx;
    ethnicity;
    ethnicityOptions = [];
    makeCounts = [];
    makes = [];
    allModels = false;
    modelCounts = [];
    models = [];
    more = MORE_FIELDS.map((f) => ({ ...f, counts: [], values: [], loaded: false, options: [] }));
    aspiration = [];
    prefixes = '';
    cls = '';
    active = true;

    result;
    savedRuleId;
    applyStatus;
    pollTimer;
    pollCount = 0;

    aspirationOptions = ASPIRATION_OPTIONS;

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

    disconnectedCallback() {
        this.stopPolling();
    }

    // ------------------------------------------------------------ getters

    get title() {
        if (!this.ctx) return 'Class Rule';
        return this.ctx.ruleId ? `Edit ${this.ctx.ruleName}` : `New rule for ${this.ctx.guideName}`;
    }
    get makeOptions() {
        return toOptions(this.makeCounts, this.makes);
    }
    get modelOptions() {
        return toOptions(this.modelCounts, this.models);
    }
    get hasScope() {
        return !!this.ethnicity && this.makes.length > 0;
    }
    get noScope() {
        return !this.hasScope;
    }
    get showModels() {
        return this.hasScope && !this.allModels;
    }
    get cantSave() {
        return this.busy || !this.hasScope || !this.cls || (!this.allModels && this.models.length === 0) || !!this.savedRuleId;
    }
    get hasOverlaps() {
        return this.result && this.result.overlaps && this.result.overlaps.length > 0;
    }
    get sampleRows() {
        return (this.result && this.result.sample) || [];
    }
    get hasSample() {
        return this.sampleRows.length > 0;
    }
    get sampleColumns() {
        return [
            { label: 'Squish VIN', fieldName: 'VIN_SIGNI_PATTRN_MASK__c' },
            { label: 'Make', fieldName: 'MAK_NM__c' },
            { label: 'Model', fieldName: 'MDL_DESC__c' },
            { label: 'Year', fieldName: 'MDL_YR__c', initialWidth: 70 },
            { label: 'Trim', fieldName: 'TRIM_DESC__c' },
            { label: 'Engine', fieldName: 'ENG_MDL_DESC__c' }
        ];
    }
    get matchText() {
        if (!this.result || this.result.matchCount === null || this.result.matchCount === undefined) return '';
        return `${this.result.matchCount.toLocaleString()} VINs match (specificity ${this.result.specificity}).`;
    }
    get overlapLines() {
        return (this.result && this.result.overlaps ? this.result.overlaps : []).map(
            (o) => ({
                key: o.ruleId,
                text: `${o.ruleName}, class ${o.cls}: ${o.summary}. ${o.count.toLocaleString()} VINs in common.`
            })
        );
    }
    get statusText() {
        if (!this.applyStatus) return 'Saved. Waiting for the background apply...';
        const s = this.applyStatus;
        if (!s.guideActive) return 'Saved. The guide is inactive, so the rule will be applied when the guide is activated.';
        if (s.status === 'Applied') {
            const n = s.matchedCount === null || s.matchedCount === undefined ? 0 : s.matchedCount;
            return `Applied: this rule now sets the class of ${Number(n).toLocaleString()} VINs.`;
        }
        if (s.status === 'Error') return `Applied with errors: ${s.error || 'see the QDX log'}`;
        if (this.pollCount >= POLL_MAX) return `Still ${s.status}. It keeps running in the background; check Apply Status on the rule.`;
        return `Apply status: ${s.status}...`;
    }
    get saved() {
        return !!this.savedRuleId;
    }
    get notSaved() {
        return !this.savedRuleId;
    }

    // ------------------------------------------------------------ loading

    async load() {
        this.loading = true;
        try {
            this.ctx = await getContext({ recordId: this._recordId });
            this.ethnicityOptions = this.ctx.ethnicities.map((e) => ({ label: e, value: e }));
            const c = this.ctx.criteria || {};
            this.ethnicity = (c.Ethnicity__c || [])[0];
            this.makes = c.Makes__c || [];
            this.models = c.Models__c || [];
            this.allModels = !!this.ctx.ruleId && this.models.length === 0;
            this.aspiration = (c.Aspiration__c || []).map((a) => {
                const u = a.toUpperCase().replace(/^IS /, '');
                return ASPIRATION_OPTIONS.find((o) => o.value.toUpperCase() === u)?.value || a;
            });
            this.prefixes = (c.VIN_Prefixes__c || []).join('; ');
            this.cls = this.ctx.cls || '';
            this.active = this.ctx.active !== false;
            this.more = this.more.map((m) => ({ ...m, values: c[m.field] || [] }));
            if (this.ethnicity) {
                await this.loadMakes();
            }
            if (this.hasScope) {
                await this.loadModels();
                for (const m of this.more) {
                    if (m.values.length > 0) {
                        await this.loadField(m.field);
                    }
                }
            }
        } catch (e) {
            this.error = errorText(e);
        } finally {
            this.loading = false;
        }
    }

    criteria(skipField) {
        const c = {
            Ethnicity__c: this.ethnicity ? [this.ethnicity] : [],
            Makes__c: this.makes,
            Models__c: this.allModels ? [] : this.models,
            Aspiration__c: this.aspiration,
            VIN_Prefixes__c: this.prefixes ? this.prefixes.split(/[;,\s]+/).filter((p) => p) : []
        };
        this.more.forEach((m) => {
            c[m.field] = m.values;
        });
        if (skipField) delete c[skipField];
        return c;
    }

    async loadMakes() {
        this.makeCounts = await getMakes({ ethnicity: this.ethnicity });
    }

    async loadModels() {
        this.modelCounts = await getValues({ criteriaJson: JSON.stringify(this.criteria('Models__c')), ruleField: 'Models__c' });
    }

    async loadField(field) {
        const counts = await getValues({ criteriaJson: JSON.stringify(this.criteria(field)), ruleField: field });
        this.more = this.more.map((m) =>
            m.field === field ? { ...m, counts, loaded: true, options: toOptions(counts, m.values) } : m
        );
    }

    resetMore() {
        this.more = this.more.map((m) => ({ ...m, counts: [], loaded: false, options: toOptions([], m.values) }));
    }

    // ------------------------------------------------------------ handlers

    async run(fn) {
        this.busy = true;
        this.error = undefined;
        try {
            await fn();
        } catch (e) {
            this.error = errorText(e);
        } finally {
            this.busy = false;
        }
    }

    handleEthnicity(event) {
        this.ethnicity = event.detail.value;
        this.makes = [];
        this.models = [];
        this.modelCounts = [];
        this.result = undefined;
        this.resetMore();
        this.run(() => this.loadMakes());
    }

    handleMakes(event) {
        this.makes = event.detail.value;
        this.result = undefined;
        this.resetMore();
        if (this.hasScope) {
            this.run(() => this.loadModels());
        } else {
            this.modelCounts = [];
        }
    }

    handleAllModels(event) {
        this.allModels = event.target.checked;
        this.result = undefined;
        this.resetMore();
    }

    handleModels(event) {
        this.models = event.detail.value;
        this.result = undefined;
        this.resetMore();
    }

    handleLoadField(event) {
        const field = event.target.dataset.field;
        this.run(() => this.loadField(field));
    }

    handleMoreValues(event) {
        const field = event.target.dataset.field;
        const values = event.detail.value;
        this.more = this.more.map((m) => (m.field === field ? { ...m, values } : m));
        this.result = undefined;
    }

    handleAspiration(event) {
        this.aspiration = event.detail.value;
        this.result = undefined;
    }

    handlePrefixes(event) {
        this.prefixes = event.detail.value;
        this.result = undefined;
    }

    handleClass(event) {
        this.cls = event.detail.value;
    }

    handleActive(event) {
        this.active = event.target.checked;
    }

    handlePreview() {
        this.run(async () => {
            this.result = await preview({
                guideId: this.ctx.guideId,
                ruleId: this.ctx.ruleId,
                criteriaJson: JSON.stringify(this.criteria())
            });
        });
    }

    handleSave() {
        this.run(async () => {
            const ruleId = await saveRule({
                guideId: this.ctx.guideId,
                ruleId: this.ctx.ruleId,
                criteriaJson: JSON.stringify(this.criteria()),
                cls: this.cls,
                active: this.active
            });
            this.savedRuleId = ruleId;
            this.dispatchEvent(new ShowToastEvent({ title: 'Rule saved', message: 'The background apply has been queued.', variant: 'success' }));
            this.startPolling();
        });
    }

    handleClose() {
        const ids = [this._recordId, this.savedRuleId].filter((x) => x).map((recordId) => ({ recordId }));
        if (ids.length) {
            notifyRecordUpdateAvailable(ids);
        }
        this.stopPolling();
        this.dispatchEvent(new CloseActionScreenEvent());
    }

    // ------------------------------------------------------------ apply status

    startPolling() {
        this.pollCount = 0;
        this.poll();
    }

    async poll() {
        try {
            this.applyStatus = await getApplyStatus({ ruleId: this.savedRuleId });
        } catch (e) {
            this.error = errorText(e);
            return;
        }
        this.pollCount += 1;
        const s = this.applyStatus;
        const done = !s.guideActive || s.status === 'Applied' || s.status === 'Error' || this.pollCount >= POLL_MAX;
        if (!done) {
            // eslint-disable-next-line @lwc/lwc/no-async-operation
            this.pollTimer = setTimeout(() => this.poll(), POLL_MS);
        }
    }

    stopPolling() {
        if (this.pollTimer) {
            clearTimeout(this.pollTimer);
            this.pollTimer = undefined;
        }
    }
}