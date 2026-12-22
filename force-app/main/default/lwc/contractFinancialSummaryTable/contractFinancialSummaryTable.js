import { LightningElement, api, wire } from 'lwc';
import { getRecord } from 'lightning/uiRecordApi';
import getTableConfig from '@salesforce/apex/ContractSummaryTableController.getTableConfig';
import getAllocationTotals from '@salesforce/apex/ContractSummaryTableController.getAllocationTotals';

// MIB-130: contract fee and commission summary table (Commissions or Funding).
// Layout from custom metadata; values through Lightning Data Service, so
// field-level security applies (a field the user can't see shows blank).
// The Funding table's Funding and ROP columns are the contract's funding (P)
// and ROP (R) allocation totals by descriptor, read from Apex in user mode.
// A blank amount shows as 0 (2026-12-18). A cell stays empty only when the
// type has no field for that column, or the user can't read the field or
// the allocations.
export default class ContractFinancialSummaryTable extends LightningElement {
    @api tableName = 'Commissions';

    config;
    record;
    allocationTotals;
    error;
    _recordId;
    _allocationsRequested;

    @api
    get recordId() {
        return this._recordId;
    }
    set recordId(value) {
        this._recordId = value;
        this.loadAllocations();
    }

    @wire(getTableConfig, { tableName: '$tableName' })
    wiredConfig({ data, error }) {
        if (data) {
            this.config = data;
            this.error = undefined;
            this.loadAllocations();
        } else if (error) {
            this.error = error;
        }
    }

    get hasAllocationColumns() {
        return !!this.config && Object.keys(this.config.allocationColumns || {}).length > 0;
    }

    loadAllocations() {
        if (!this.hasAllocationColumns || !this._recordId || this._allocationsRequested === this._recordId) {
            return;
        }
        this._allocationsRequested = this._recordId;
        getAllocationTotals({ contractId: this._recordId })
            .then((result) => {
                this.allocationTotals = result;
            })
            .catch((error) => {
                this.error = error;
            });
    }

    // optionalFields: a field the user can't read is left out instead of failing the whole record
    get optionalFields() {
        if (!this.config) {
            return undefined;
        }
        const names = new Set();
        this.config.rows.forEach((row) => Object.values(row.fields).forEach((f) => names.add('InsurancePolicy.' + f)));
        return [...names];
    }

    @wire(getRecord, { recordId: '$recordId', optionalFields: '$optionalFields' })
    wiredRecord({ data, error }) {
        if (data) {
            this.record = data;
        } else if (error) {
            this.error = error;
        }
    }

    get title() {
        return this.tableName === 'Funding' ? 'Funding' : 'Commissions';
    }

    get columns() {
        return this.config ? this.config.columns : [];
    }

    get loading() {
        return !this.error && (!this.config || !this.record || (this.hasAllocationColumns && !this.allocationTotals));
    }

    // Returns the amount, 0 for a blank amount, or null (empty cell) when there is
    // no field for this column or the user can't read it
    cellValue(row, col) {
        const allocationType = this.config.allocationColumns ? this.config.allocationColumns[col] : undefined;
        if (allocationType) {
            if (!this.allocationTotals || this.allocationTotals.accessible === false) {
                return null;
            }
            const totals = this.allocationTotals.totals ? this.allocationTotals.totals[row.label] : undefined;
            const amount = totals ? totals[allocationType] : undefined;
            return amount !== null && amount !== undefined ? Number(amount) : 0;
        }
        const apiName = row.fields[col];
        if (!apiName) {
            return null;
        }
        // optionalFields leaves out a field the user can't read
        const field = this.record.fields[apiName];
        if (!field) {
            return null;
        }
        return field.value !== null && field.value !== undefined ? Number(field.value) : 0;
    }

    get rows() {
        if (this.loading || this.error) {
            return [];
        }
        const rows = [];
        this.config.rows.forEach((row) => {
            let hasValue = false;
            const cells = this.config.columns.map((col) => {
                const value = this.cellValue(row, col);
                if (value !== null && !Number.isNaN(value) && value !== 0) {
                    hasValue = true;
                }
                return { key: row.label + '|' + col, value, blank: value === null || Number.isNaN(value) };
            });
            // Hide rows whose values are all zero or blank
            if (hasValue) {
                rows.push({ key: row.label, label: row.label, cells });
            }
        });
        return rows;
    }

    get hasRows() {
        return this.rows.length > 0;
    }

    get noRows() {
        return !this.loading && !this.error && this.rows.length === 0;
    }

    get errorMessage() {
        if (!this.error) {
            return '';
        }
        const body = this.error.body;
        return body && body.message ? body.message : 'Could not load the summary table.';
    }
}