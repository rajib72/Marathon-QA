import { LightningElement, api, wire } from 'lwc';
import { getRecord } from 'lightning/uiRecordApi';
import getTableConfig from '@salesforce/apex/ContractSummaryTableController.getTableConfig';

// MIB-130: contract fee and commission summary table (Commissions or Funding).
// Layout from custom metadata; values through Lightning Data Service, so
// field-level security applies (a field the user can't see shows blank).
export default class ContractFinancialSummaryTable extends LightningElement {
    @api recordId;
    @api tableName = 'Commissions';

    config;
    record;
    error;

    @wire(getTableConfig, { tableName: '$tableName' })
    wiredConfig({ data, error }) {
        if (data) {
            this.config = data;
            this.error = undefined;
        } else if (error) {
            this.error = error;
        }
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
        return !this.error && (!this.config || !this.record);
    }

    get rows() {
        if (!this.config || !this.record) {
            return [];
        }
        const fields = this.record.fields;
        const rows = [];
        this.config.rows.forEach((row) => {
            let hasValue = false;
            const cells = this.config.columns.map((col) => {
                const apiName = row.fields[col];
                const field = apiName ? fields[apiName] : undefined;
                const value = field && field.value !== null && field.value !== undefined ? Number(field.value) : null;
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