/**
 * MIB-93 Estimate line-item reading (builds on MRT3-46).
 * Shown inside "Claim Documents (with Tags)". When files tagged "Estimate" are saved,
 * claimDocumentList calls startExtraction and then refresh() on this panel.
 *  - Lists the Claim's estimate extractions with their status; checks again every few
 *    seconds while any file is still being read.
 *  - Review: the proposed lines grouped by job, each with its matched coverage level detail
 *    and whether it is covered on this contract's coverage level. The adjuster can untick,
 *    edit, or pick another coverage level detail, then create the Claim Items.
 *  - MIB-94 (2026-12-15), home warranty Claims: address mismatches (estimate customer vs
 *    contract holder, estimate job site vs Residence Address) show as a red alert at the top
 *    of the review and as "Address mismatch" in the list. The Type list comes from the
 *    result (includes Flat Rate where the org has it).
 * Nothing is written to Claim Items until the adjuster clicks "Create Claim Items".
 */
import { LightningElement, api, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import isEnabled from '@salesforce/apex/EstimateExtractionController.isEnabled';
import getExtractions from '@salesforce/apex/EstimateExtractionController.getExtractions';
import getCoverageOption from '@salesforce/apex/EstimateExtractionController.getCoverageOption';
import createClaimItems from '@salesforce/apex/EstimateExtractionController.createClaimItems';
import dismissExtraction from '@salesforce/apex/EstimateExtractionController.dismissExtraction';

const POLL_MS = 5000;
const MAX_POLLS = 60; // about 5 minutes
const STATUS = {
    QUEUED: 'Queued',
    READY: 'Ready for Review',
    CREATED: 'Items Created',
    FAILED: 'Failed'
};
const COVERAGE_CLASS = {
    Covered: 'slds-badge slds-theme_success',
    'Not covered': 'slds-badge slds-theme_error',
    'No match': 'slds-badge slds-theme_warning'
};
// Used for results read before MIB-94's home changes (they carry no detailTypes)
const DEFAULT_TYPES = ['Part', 'Labor', 'Sublet', 'Towing', 'Rental', 'Inspection', 'Other'];
const KIND_LABELS = {
    estimate: 'Estimate',
    repair_order: 'Repair order',
    final_invoice: 'Final invoice',
    parts_quote: 'Parts quote',
    email_quote: 'Email quote',
    other: 'Other document'
};

export default class EstimateExtractionPanel extends LightningElement {
    @api recordId;

    enabled = false;
    extractions = [];
    pollTimer;
    pollCount = 0;

    // Review state
    reviewing; // extraction row
    lines = [];
    isCreating = false;
    editingCoverageKey; // line whose coverage picker is open

    @wire(isEnabled)
    wiredEnabled({ data }) {
        this.enabled = data === true;
        if (this.enabled) {
            this.load();
        }
    }

    disconnectedCallback() {
        this.stopPolling();
    }

    /** Called by claimDocumentList after it queues new files. */
    @api
    refresh() {
        this.pollCount = 0;
        this.load();
    }

    async load() {
        if (!this.recordId || !this.enabled) {
            return;
        }
        try {
            const rows = await getExtractions({ claimId: this.recordId });
            this.extractions = rows.map((row) => this.decorate(row));
            if (this.extractions.some((row) => row.status === STATUS.QUEUED)) {
                this.schedulePoll();
            } else {
                this.stopPolling();
            }
        } catch (error) {
            this.stopPolling();
            this.toast('Could not load estimates', reduceError(error), 'error');
        }
    }

    schedulePoll() {
        this.stopPolling();
        if (this.pollCount >= MAX_POLLS) {
            return;
        }
        this.pollCount += 1;
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this.pollTimer = setTimeout(() => this.load(), POLL_MS);
    }

    stopPolling() {
        if (this.pollTimer) {
            clearTimeout(this.pollTimer);
            this.pollTimer = undefined;
        }
    }

    decorate(row) {
        const r = row.result;
        const isQueued = row.status === STATUS.QUEUED;
        const isReady = row.status === STATUS.READY;
        const hasAddressAlert = isReady && !!r && !!r.addressAlerts && r.addressAlerts.length > 0;
        let summary = '';
        if (isReady && r) {
            const notCovered = r.lines.filter((l) => l.coverageStatus !== 'Covered').length;
            summary =
                `${r.shopName || 'Unknown shop'} · ${r.lines.length} lines · total ${money(r.grandTotal)}` +
                (notCovered ? ` · ${notCovered} not covered or unmatched` : '') +
                (r.warnings && r.warnings.length ? ` · ${r.warnings.length} warning(s)` : '');
        } else if (row.status === STATUS.CREATED) {
            summary = `${row.itemsCreated || 0} Claim Items created`;
        }
        return {
            ...row,
            isQueued,
            isReady,
            isFailed: row.status === STATUS.FAILED,
            canDismiss: isReady || row.status === STATUS.FAILED,
            statusLabel: isQueued ? 'Reading…' : row.status,
            summary,
            hasAddressAlert
        };
    }

    get hasExtractions() {
        return this.enabled && this.extractions.length > 0;
    }

    // ---------- Review ----------

    get isReviewing() {
        return !!this.reviewing;
    }

    get result() {
        return this.reviewing ? this.reviewing.result : undefined;
    }

    get reviewTitle() {
        return this.reviewing ? `Review estimate: ${this.reviewing.fileName}` : '';
    }

    get documentKindLabel() {
        return this.result ? KIND_LABELS[this.result.documentKind] || this.result.documentKind : '';
    }

    get hasAddressAlerts() {
        return this.result && this.result.addressAlerts && this.result.addressAlerts.length > 0;
    }

    get hasWarnings() {
        return this.result && this.result.warnings && this.result.warnings.length > 0;
    }

    get hasIgnored() {
        return this.result && this.result.ignoredContent && this.result.ignoredContent.length > 0;
    }

    get totalsText() {
        const r = this.result;
        if (!r) {
            return '';
        }
        return `Lines ${money(r.linesTotal)} + tax ${money(r.taxTotal || 0)} · estimate total ${money(r.grandTotal)}`;
    }

    get totalsClass() {
        return this.result && this.result.totalsMatch ? 'slds-text-color_success' : 'slds-text-color_error';
    }

    get coverageFilter() {
        return {
            criteria: [
                {
                    fieldPath: 'Coverage_Level__c',
                    operator: 'eq',
                    value: this.result ? this.result.coverageLevelId : null
                }
            ]
        };
    }

    get typeOptions() {
        const types =
            this.result && this.result.detailTypes && this.result.detailTypes.length
                ? this.result.detailTypes
                : DEFAULT_TYPES;
        return types.map((v) => ({ label: v, value: v }));
    }

    /** Lines grouped by job (in the order Claude read them), for the review table. */
    get viewJobs() {
        const jobs = [];
        const byKey = new Map();
        this.lines.forEach((l) => {
            let job = byKey.get(l.jobKey);
            if (!job) {
                job = { key: l.jobKey, jobNumber: l.jobNumber, title: l.jobTitle, subtotal: 0, lines: [] };
                byKey.set(l.jobKey, job);
                jobs.push(job);
            }
            if (l.include) {
                job.subtotal += Number(l.lineTotal) || 0;
            }
            const overMax = l.maxCoverageAmount != null && l.lineTotal != null && l.lineTotal > l.maxCoverageAmount;
            job.lines.push({
                ...l,
                coverageClass: COVERAGE_CLASS[l.coverageStatus] || 'slds-badge',
                componentText: l.componentLabel || 'No component matched',
                maxText: l.maxCoverageAmount != null ? `Max ${money(l.maxCoverageAmount)}` : '',
                overMax,
                lowConfidence: l.matchConfidence === 'low',
                rowClass: l.include ? 'line-row' : 'line-row excluded',
                isEditingCoverage: this.editingCoverageKey === l.key,
                coverageLinkLabel: this.editingCoverageKey === l.key ? 'Done' : 'Change'
            });
        });
        return jobs.map((j) => ({ ...j, subtotalText: money(j.subtotal) }));
    }

    get selectedCount() {
        return this.lines.filter((l) => l.include).length;
    }

    get selectedTotal() {
        return money(this.lines.filter((l) => l.include).reduce((sum, l) => sum + (Number(l.lineTotal) || 0), 0));
    }

    get selectedUncovered() {
        return this.lines.filter((l) => l.include && l.coverageStatus !== 'Covered').length;
    }

    get createDisabled() {
        return this.isCreating || this.selectedCount === 0;
    }

    get createLabel() {
        const n = this.selectedCount;
        return `Create ${n} Claim Item${n === 1 ? '' : 's'}`;
    }

    openReview(event) {
        const row = this.extractions.find((x) => x.id === event.target.dataset.id);
        if (!row || !row.result) {
            return;
        }
        this.reviewing = row;
        // jobKey keeps a job's lines together while its job number is being edited
        this.lines = row.result.lines.map((l) => ({ ...l, jobKey: `J${l.jobNumber}-${l.jobTitle || ''}` }));
        this.editingCoverageKey = undefined;
    }

    closeReview() {
        this.reviewing = undefined;
        this.lines = [];
        this.editingCoverageKey = undefined;
    }

    /** Job # is edited once per job and applied to all of that job's lines. */
    handleJobNumber(event) {
        const jobKey = event.target.dataset.job;
        const value = event.detail.value;
        const jobNumber = value === '' || value === null ? null : Number(value);
        this.lines = this.lines.map((l) => (l.jobKey === jobKey ? { ...l, jobNumber } : l));
    }

    toggleCoverageEdit(event) {
        const key = event.target.dataset.key;
        this.editingCoverageKey = this.editingCoverageKey === key ? undefined : key;
    }

    updateLine(key, change) {
        this.lines = this.lines.map((l) => (l.key === key ? { ...l, ...change } : l));
    }

    handleInclude(event) {
        this.updateLine(event.target.dataset.key, { include: event.target.checked });
    }

    handleField(event) {
        const key = event.target.dataset.key;
        const field = event.target.dataset.field;
        let value = event.detail.value;
        if (['quantity', 'unitPrice', 'lineTotal', 'jobNumber'].includes(field)) {
            value = value === '' || value === null ? null : Number(value);
        }
        const change = { [field]: value };
        // Keep the line total in step when quantity or price changes
        if (field === 'quantity' || field === 'unitPrice') {
            const line = this.lines.find((l) => l.key === key);
            const qty = field === 'quantity' ? value : line.quantity;
            const price = field === 'unitPrice' ? value : line.unitPrice;
            if (qty != null && price != null) {
                change.lineTotal = Math.round(qty * price * 100) / 100;
            }
        }
        this.updateLine(key, change);
    }

    async handleComponentChange(event) {
        const key = event.target.dataset.key;
        const detailId = event.detail.recordId;
        try {
            const coverage = await getCoverageOption({ claimId: this.recordId, coverageLevelDetailId: detailId });
            this.updateLine(key, {
                coverageLevelDetailId: coverage.coverageLevelDetailId,
                lossComponentId: coverage.lossComponentId,
                componentLabel: coverage.componentLabel,
                coverageStatus: coverage.coverageStatus,
                maxCoverageAmount: coverage.maxCoverageAmount,
                limitApplication: coverage.limitApplication,
                matchConfidence: detailId ? 'adjuster' : 'none'
            });
            this.editingCoverageKey = undefined;
        } catch (error) {
            this.toast('Could not check coverage', reduceError(error), 'error');
        }
    }

    async createItems() {
        this.isCreating = true;
        try {
            const created = await createClaimItems({
                extractionId: this.reviewing.id,
                linesJson: JSON.stringify(this.lines)
            });
            this.toast('Claim Items created', `${created} Claim Item${created === 1 ? '' : 's'} created.`, 'success');
            this.closeReview();
            this.load();
            // Let the Claim page (related lists) refresh
            this.dispatchEvent(new CustomEvent('itemscreated', { detail: { count: created } }));
        } catch (error) {
            this.toast('Claim Items not created', reduceError(error), 'error');
        } finally {
            this.isCreating = false;
        }
    }

    async dismiss(event) {
        const id = event.target.dataset.id;
        try {
            await dismissExtraction({ extractionId: id });
            if (this.reviewing && this.reviewing.id === id) {
                this.closeReview();
            }
            this.load();
        } catch (error) {
            this.toast('Could not dismiss', reduceError(error), 'error');
        }
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}

function money(value) {
    if (value === null || value === undefined || value === '') {
        return '—';
    }
    return new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD' }).format(Number(value));
}

function reduceError(error) {
    if (!error) {
        return 'Unknown error.';
    }
    if (Array.isArray(error.body)) {
        return error.body.map((e) => e.message).join(', ');
    }
    if (error.body && typeof error.body.message === 'string') {
        return error.body.message;
    }
    return error.message || 'Unknown error.';
}