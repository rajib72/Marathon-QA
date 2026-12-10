/**
 * MRT3-46 Document Upload Tags.
 * One Claim record page component for the Claim's documents:
 *  - Upload: a compact "Add documents" row. Files go to standard Salesforce Files on the
 *    Claim (so S3FileMigrationBatch still moves them to S3 as today). Right after the upload
 *    a pop-up asks for tags (required) and an optional description; the same tags apply to
 *    every file unless a file is given its own. "Skip for now" leaves them untagged.
 *  - List: every document on the Claim with its tags and description, wherever it lives
 *    (Salesforce Files waiting for the batch, or V2_AWS3__File__c records already in S3).
 *    New files without tags show "Needs tags". Tag filter, View, and Edit.
 * Uploading and tagging need the Claims Document Tagging permission set and Claim edit access.
 * MIB-99: the Edit pop-up also renames the file for users with the Claims Rename Documents
 * permission set (Rename_Claim_Documents). The extension is kept; renamed files show their
 * original name as a tooltip. Only files still in Salesforce can be renamed: files in S3 keep
 * their name, because the AWS Files component pairs S3 files with their records by name.
 * MIB-94 Estimate reading (builds on MRT3-46): files saved with the "Estimate" tag are sent to
 * Claude right away (startExtraction). The estimateExtractionPanel child shows progress and
 * the review pop-up that creates Claim Items. "Read line items" re-reads an Estimate file
 * that is still in Salesforce.
 */
import { LightningElement, api, wire } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { RefreshEvent } from 'lightning/refresh';
import getTagOptions from '@salesforce/apex/ClaimDocumentController.getTagOptions';
import getClaimDocuments from '@salesforce/apex/ClaimDocumentController.getClaimDocuments';
import updateDocumentTags from '@salesforce/apex/ClaimDocumentController.updateDocumentTags';
import saveUploadedFileTags from '@salesforce/apex/ClaimDocumentController.saveUploadedFileTags';
import renameDocument from '@salesforce/apex/ClaimDocumentController.renameDocument';
import isEstimateReadingEnabled from '@salesforce/apex/EstimateExtractionController.isEnabled';
import getEstimateTriggerTag from '@salesforce/apex/EstimateExtractionController.getTriggerTag';
import startExtraction from '@salesforce/apex/EstimateExtractionController.startExtraction';

const SOURCE_SALESFORCE = 'Salesforce';
const FILTER_UNTAGGED = '__untagged';
const FILTER_NEEDS_TAGS = '__needstags';
const NEEDS_TAGS = 'Needs tags';
const NO_TAGS = 'No tags';
const LOCATION_LABELS = {
    Salesforce: 'Salesforce (moving to S3)',
    S3: 'S3'
};
// MIB-99: same rules as ClaimDocumentController.cleanFileName
const NAME_MAX = 255;
const BLOCKED_NAME_CHARS = /[/\\:*?"<>|#%]/;
const BLOCKED_NAME_TEXT = '/ \\ : * ? " < > | # %';

export default class ClaimDocumentList extends NavigationMixin(LightningElement) {
    @api recordId;

    rows = [];
    allTags = [];
    canEdit = false;
    canRename = false;
    filterTag = '';
    isLoading = false;
    hasLoaded = false;
    errorMessage;

    // Estimate reading
    estimateReadingEnabled = false;
    estimateTag = 'Estimate';

    // Tag-new-uploads pop-up state
    newFiles = []; // { documentId, name, custom, tags, description }
    batchTags = [];
    batchDescription = '';
    isSavingUploads = false;

    // Edit pop-up state
    editRow;
    editTags = [];
    editDescription = '';
    editName = '';
    editExtension = '';
    originalEditName = '';
    isSavingEdit = false;

    @wire(getTagOptions)
    wiredTags({ data, error }) {
        if (data) {
            this.allTags = data;
        } else if (error) {
            this.errorMessage = reduceError(error);
        }
    }

    @wire(isEstimateReadingEnabled)
    wiredEstimateEnabled({ data }) {
        this.estimateReadingEnabled = data === true;
    }

    @wire(getEstimateTriggerTag)
    wiredEstimateTag({ data }) {
        if (data) {
            this.estimateTag = data;
        }
    }

    connectedCallback() {
        this.load();
    }

    async load() {
        if (!this.recordId) {
            return;
        }
        this.isLoading = true;
        this.errorMessage = undefined;
        try {
            const result = await getClaimDocuments({ claimId: this.recordId });
            this.canEdit = result.canEdit;
            this.canRename = result.canRename;
            this.rows = (result.documents || []).map((doc) => {
                const untagged = !doc.tags || doc.tags.length === 0;
                // Only files still waiting in Salesforce are flagged; older S3 files from before
                // tagging existed simply show no tags (no bulk backfill, per the MRT3-46 decision).
                const needsTags = untagged && doc.source === SOURCE_SALESFORCE;
                let tagsText = untagged ? '' : doc.tags.join(', ');
                if (needsTags) {
                    tagsText = NEEDS_TAGS;
                }
                return {
                    ...doc,
                    untagged,
                    needsTags,
                    tagsText,
                    tagsClass: needsTags ? 'slds-text-color_error' : '',
                    locationLabel: LOCATION_LABELS[doc.source] || doc.source,
                    // MIB-99: original name as a tooltip on renamed files
                    nameTooltip: doc.originalFileName ? `Original name: ${doc.originalFileName}` : doc.fileName
                };
            });
        } catch (error) {
            this.rows = [];
            this.errorMessage = reduceError(error);
        } finally {
            this.isLoading = false;
            this.hasLoaded = true;
        }
    }

    // ---------- Table ----------

    get columns() {
        return [
            {
                label: 'File Name',
                type: 'button',
                typeAttributes: {
                    label: { fieldName: 'fileName' },
                    title: { fieldName: 'nameTooltip' },
                    name: 'view',
                    variant: 'base'
                },
                wrapText: true
            },
            {
                label: 'Tags',
                fieldName: 'tagsText',
                wrapText: true,
                cellAttributes: { class: { fieldName: 'tagsClass' } }
            },
            { label: 'Description', fieldName: 'description', wrapText: true },
            { label: 'Location', fieldName: 'locationLabel', initialWidth: 120, wrapText: true },
            {
                label: 'Added',
                fieldName: 'addedDate',
                type: 'date',
                initialWidth: 120,
                typeAttributes: { year: 'numeric', month: 'short', day: '2-digit' }
            },
            { type: 'action', typeAttributes: { rowActions: this.getRowActions.bind(this) } }
        ];
    }

    /** Row menu; "Read line items" only for Estimate files still in Salesforce. */
    getRowActions(row, doneCallback) {
        const actions = [{ label: 'View', name: 'view' }];
        if (this.canEdit || this.canRename) {
            actions.push({ label: 'Edit', name: 'edit' });
        }
        if (this.canEdit && this.canReadEstimate(row)) {
            actions.push({ label: 'Read line items', name: 'readEstimate' });
        }
        doneCallback(actions);
    }

    canReadEstimate(row) {
        return (
            this.estimateReadingEnabled &&
            row.source === SOURCE_SALESFORCE &&
            (row.tags || []).includes(this.estimateTag)
        );
    }

    get filteredRows() {
        if (!this.filterTag) {
            return this.rows;
        }
        if (this.filterTag === FILTER_UNTAGGED) {
            return this.rows.filter((row) => row.untagged);
        }
        if (this.filterTag === FILTER_NEEDS_TAGS) {
            return this.rows.filter((row) => row.needsTags);
        }
        return this.rows.filter((row) => (row.tags || []).includes(this.filterTag));
    }

    get filterOptions() {
        return [
            { label: 'All tags', value: '' },
            { label: NEEDS_TAGS + ' (new files)', value: FILTER_NEEDS_TAGS },
            { label: NO_TAGS + ' (any file)', value: FILTER_UNTAGGED },
            ...this.allTags
        ];
    }

    get cardTitle() {
        const total = this.rows.length;
        const shown = this.filteredRows.length;
        return this.filterTag ? `Claim Documents (${shown} of ${total})` : `Claim Documents (${total})`;
    }

    get untaggedCount() {
        return this.rows.filter((row) => row.needsTags).length;
    }

    get untaggedMessage() {
        const n = this.untaggedCount;
        return `${n} new document${n === 1 ? '' : 's'} on this Claim ${n === 1 ? 'needs' : 'need'} tags.`;
    }

    get hasRows() {
        return this.filteredRows.length > 0;
    }

    get showEmpty() {
        return this.hasLoaded && !this.isLoading && !this.errorMessage && !this.hasRows;
    }

    get emptyMessage() {
        return this.filterTag ? 'No documents match this filter.' : 'No documents on this Claim yet.';
    }

    handleFilterChange(event) {
        this.filterTag = event.detail.value;
    }

    showUntagged() {
        this.filterTag = FILTER_NEEDS_TAGS;
    }

    handleRefresh() {
        this.load();
        this.refreshEstimatePanel();
    }

    handleRowAction(event) {
        const actionName = event.detail.action.name;
        const row = event.detail.row;
        if (actionName === 'edit') {
            this.openEdit(row);
        } else if (actionName === 'readEstimate') {
            this.readEstimates([row.contentDocumentId]);
        } else {
            this.viewFile(row);
        }
    }

    viewFile(row) {
        if (row.source === SOURCE_SALESFORCE) {
            this[NavigationMixin.Navigate]({
                type: 'standard__namedPage',
                attributes: { pageName: 'filePreview' },
                state: { selectedRecordId: row.contentDocumentId }
            });
        } else {
            // S3 files open from their V2_AWS3__File__c record (the AWS S3 package handles access)
            this[NavigationMixin.Navigate]({
                type: 'standard__recordPage',
                attributes: { recordId: row.recordId, objectApiName: 'V2_AWS3__File__c', actionName: 'view' }
            });
        }
    }

    // ---------- Upload, then tag the new files ----------

    handleUploadFinished(event) {
        const files = event.detail.files || [];
        if (files.length === 0) {
            return;
        }
        this.newFiles = files.map((file) => ({
            documentId: file.documentId,
            name: file.name,
            custom: false,
            tags: [],
            description: ''
        }));
        this.batchTags = [];
        this.batchDescription = '';
        // Show the new files in the list straight away (as "Needs tags" until saved)
        this.load();
    }

    get isTaggingUploads() {
        return this.newFiles.length > 0;
    }

    get uploadModalTitle() {
        const n = this.newFiles.length;
        return `Tag ${n} uploaded file${n === 1 ? '' : 's'}`;
    }

    get batchTagOptions() {
        return this.toOptions(this.batchTags);
    }

    get uploadRows() {
        return this.newFiles.map((file) => ({
            ...file,
            tagOptions: this.toOptions(file.tags),
            missingTags: file.custom && file.tags.length === 0
        }));
    }

    /** True when every file has at least one tag (its own, or the shared ones). */
    get saveUploadsDisabled() {
        if (this.isSavingUploads) {
            return true;
        }
        return this.newFiles.some((file) =>
            file.custom ? file.tags.length === 0 : this.batchTags.length === 0
        );
    }

    handleBatchTagToggle(event) {
        this.batchTags = toggle(this.batchTags, event.target.dataset.value, event.target.checked);
    }

    handleBatchDescriptionChange(event) {
        this.batchDescription = event.detail.value;
    }

    handleCustomToggle(event) {
        const id = event.target.dataset.id;
        const custom = event.target.checked;
        this.updateFile(id, (file) => ({
            ...file,
            custom,
            // Start from the shared choices so only the differences need changing
            tags: custom ? [...this.batchTags] : [],
            description: custom ? this.batchDescription : ''
        }));
    }

    handleFileTagToggle(event) {
        const id = event.target.dataset.id;
        const value = event.target.dataset.value;
        const checked = event.target.checked;
        this.updateFile(id, (file) => ({ ...file, tags: toggle(file.tags, value, checked) }));
    }

    handleFileDescriptionChange(event) {
        const id = event.target.dataset.id;
        const description = event.detail.value;
        this.updateFile(id, (file) => ({ ...file, description }));
    }

    updateFile(documentId, change) {
        this.newFiles = this.newFiles.map((file) => (file.documentId === documentId ? change(file) : file));
    }

    async saveUploadTags() {
        // Files with the same tags and description are saved together
        const groups = new Map();
        this.newFiles.forEach((file) => {
            const tags = file.custom ? file.tags : this.batchTags;
            const description = file.custom ? file.description : this.batchDescription;
            const key = JSON.stringify([[...tags].sort(), description || '']);
            if (!groups.has(key)) {
                groups.set(key, { tags, description, documentIds: [] });
            }
            groups.get(key).documentIds.push(file.documentId);
        });

        this.isSavingUploads = true;
        let saved = 0;
        const total = this.newFiles.length;
        const estimateIds = [];
        try {
            for (const group of groups.values()) {
                // eslint-disable-next-line no-await-in-loop
                saved += await saveUploadedFileTags({
                    claimId: this.recordId,
                    contentDocumentIds: group.documentIds,
                    tags: group.tags,
                    description: group.description
                });
                if (group.tags.includes(this.estimateTag)) {
                    estimateIds.push(...group.documentIds);
                }
            }
            if (saved < total) {
                this.toast(
                    'Some files were not tagged',
                    `${saved} of ${total} files were tagged. Use Edit in the list for the rest.`,
                    'warning'
                );
            } else {
                this.toast('Tags saved', `${saved} file${saved === 1 ? '' : 's'} tagged.`, 'success');
            }
            this.newFiles = [];
        } catch (error) {
            this.toast(
                'Tags not saved',
                `${reduceError(error)} The files are uploaded; use Edit in the list to add tags.`,
                'error'
            );
        } finally {
            this.isSavingUploads = false;
            this.load();
        }
        if (estimateIds.length > 0) {
            this.readEstimates(estimateIds);
        }
    }

    skipUploadTags() {
        const n = this.newFiles.length;
        this.newFiles = [];
        this.toast(
            'Files uploaded without tags',
            `${n} file${n === 1 ? '' : 's'} marked "Needs tags". Use Edit in the list to add them.`,
            'warning'
        );
        this.load();
    }

    // ---------- Estimate reading ----------

    async readEstimates(contentDocumentIds) {
        if (!this.estimateReadingEnabled || contentDocumentIds.length === 0) {
            return;
        }
        try {
            const result = await startExtraction({ claimId: this.recordId, contentDocumentIds });
            const queued = result.queued || 0;
            const tooLarge = result.tooLarge || [];
            if (queued > 0) {
                this.toast(
                    'Reading estimate',
                    `Claude is reading ${queued} estimate${queued === 1 ? '' : 's'}. ` +
                        'The lines will be ready for review here in about a minute.',
                    'info'
                );
            }
            if (tooLarge.length > 0) {
                this.toast(
                    'Estimate too large to read',
                    `${tooLarge.join(', ')} ${tooLarge.length === 1 ? 'is' : 'are'} over the ` +
                        `${result.maxFileSizeMb} MB limit. Enter the lines by hand, or upload a smaller copy.`,
                    'warning'
                );
            }
            if (queued === 0 && tooLarge.length === 0) {
                this.toast('Estimate not read', 'Only PDF and image files can be read.', 'warning');
            }
            this.refreshEstimatePanel();
        } catch (error) {
            this.toast('Estimate not read', reduceError(error), 'error');
        }
    }

    refreshEstimatePanel() {
        const panel = this.template.querySelector('c-estimate-extraction-panel');
        if (panel) {
            panel.refresh();
        }
    }

    /** Claim Items were created from an estimate: refresh the rest of the Claim page. */
    handleItemsCreated() {
        this.dispatchEvent(new RefreshEvent());
    }

    // ---------- Edit (one existing file): name, tags, description ----------

    get isEditing() {
        return !!this.editRow;
    }

    get editFileName() {
        return this.editRow ? this.editRow.fileName : '';
    }

    get editOriginalName() {
        return this.editRow && this.editRow.originalFileName ? `Original name: ${this.editRow.originalFileName}` : '';
    }

    get editExtensionText() {
        return this.editExtension ? '.' + this.editExtension : '';
    }

    get editTagOptions() {
        return this.toOptions(this.editTags);
    }

    /** MIB-99: only files still in Salesforce can be renamed. */
    get canRenameThis() {
        return this.canRename && !!this.editRow && this.editRow.source === SOURCE_SALESFORCE;
    }

    get renameBlockedForS3() {
        return this.canRename && !!this.editRow && this.editRow.source !== SOURCE_SALESFORCE;
    }

    get nameChanged() {
        return this.canRenameThis && (this.editName || '').trim() !== this.originalEditName;
    }

    /** Same checks as the server, so the user sees the problem before saving. */
    get nameError() {
        if (!this.canRenameThis) {
            return '';
        }
        const name = (this.editName || '').trim();
        if (!name) {
            return 'Enter a file name.';
        }
        if (BLOCKED_NAME_CHARS.test(name)) {
            return `The file name can't contain these characters: ${BLOCKED_NAME_TEXT}`;
        }
        if (name.length + this.editExtensionText.length > NAME_MAX) {
            return 'The file name is too long. Use 255 characters or fewer, including the extension.';
        }
        return '';
    }

    get saveDisabled() {
        if (this.isSavingEdit || this.nameError) {
            return true;
        }
        // Tags stay required when saving tags; a rename alone doesn't need them
        const savesTags = this.canEdit && this.editTags.length > 0;
        return !savesTags && !this.nameChanged;
    }

    openEdit(row) {
        this.editRow = row;
        this.editTags = [...(row.tags || [])];
        this.editDescription = row.description || '';
        this.editExtension = row.fileType || '';
        this.editName = stripExtension(row.fileName || '', this.editExtension);
        this.originalEditName = this.editName;
    }

    closeEdit() {
        this.editRow = undefined;
        this.editTags = [];
        this.editDescription = '';
        this.editName = '';
        this.editExtension = '';
        this.originalEditName = '';
    }

    handleEditNameChange(event) {
        this.editName = event.detail.value;
    }

    handleEditTagToggle(event) {
        this.editTags = toggle(this.editTags, event.target.dataset.value, event.target.checked);
    }

    handleEditDescriptionChange(event) {
        this.editDescription = event.detail.value;
    }

    async saveEdit() {
        this.isSavingEdit = true;
        try {
            if (this.nameChanged) {
                await renameDocument({
                    claimId: this.recordId,
                    recordId: this.editRow.recordId,
                    newName: this.editName.trim()
                });
            }
            if (this.canEdit && this.editTags.length > 0) {
                await updateDocumentTags({
                    claimId: this.recordId,
                    recordId: this.editRow.recordId,
                    tags: this.editTags,
                    description: this.editDescription
                });
            }
            this.toast('Saved', undefined, 'success');
            this.closeEdit();
            this.load();
        } catch (error) {
            this.toast('Not saved', reduceError(error), 'error');
            this.load();
        } finally {
            this.isSavingEdit = false;
        }
    }

    // ---------- Helpers ----------

    toOptions(selected) {
        return this.allTags.map((tag) => ({
            label: tag.label,
            value: tag.value,
            checked: selected.includes(tag.value)
        }));
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}

function toggle(list, value, checked) {
    if (checked) {
        return list.includes(value) ? list : [...list, value];
    }
    return list.filter((item) => item !== value);
}

function stripExtension(name, extension) {
    if (extension && name.toLowerCase().endsWith('.' + extension.toLowerCase())) {
        return name.slice(0, name.length - extension.length - 1);
    }
    return name;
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