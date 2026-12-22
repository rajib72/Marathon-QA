import { api } from 'lwc';
import LightningModal from 'lightning/modal';
import getPartQuotes from '@salesforce/apex/VendorPricingEditorController.getPartQuotes';
import confirmPartQuote from '@salesforce/apex/VendorPricingEditorController.confirmPartQuote';
import getLaborChoices from '@salesforce/apex/VendorPricingEditorController.getLaborChoices';

const TEAL = { code: 'TEAL', name: 'Teal' };
const PART_VENDORS = [TEAL, { code: 'CK', name: 'C&K' }];
const PREFERENCES = [
    { name: 'catalogCodes', label: 'Catalog' },
    { name: 'shippingCodes', label: 'Shipping' },
    { name: 'warrantyCodes', label: 'Warranty' }
];
const EMPTY_PREFERENCES = { catalogCodes: '', shippingCodes: '', warrantyCodes: '' };
const QUICK_OPTION = { label: 'Use quick search', value: '' };
const priceFormat = new Intl.NumberFormat(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 });

function message(error) {
    return error?.body?.message || error?.message || 'The vendor request could not be completed.';
}

function lineInput(line) {
    const { rowKey, claimItemId, detailType, partNumber, adjustedQuantity, coverageLevelDetailId, description } = line;
    return { rowKey, claimItemId, detailType, partNumber, adjustedQuantity, coverageLevelDetailId, description };
}

function amount(value) {
    return value != null && value !== '' && Number.isFinite(Number(value)) ? Number(value) : null;
}

function money(value) {
    const number = amount(value);
    return number === null ? '' : priceFormat.format(number);
}

function deliveryText(value) {
    return typeof value === 'string' ? value.replace(/^(\d{4}-\d{2}-\d{2})T.*$/, '$1') : '';
}

function warrantyOptions(offer) {
    return (offer?.warranties || []).filter((entry) => entry.id != null).map((entry) => ({
        label: [entry.label || entry.description || 'Warranty ' + entry.id, money(entry.price)]
            .filter(Boolean).join(' · '),
        value: String(entry.id)
    }));
}

function extraDetails(offer) {
    const fields = [
        ['Description', offer.description], ['Quoted part', offer.quotedPartNumber],
        ['Brand', offer.brand], ['Part type', offer.partType], ['List price', money(offer.listPrice)],
        ['Aftermarket list price', money(offer.aftermarketListPrice)],
        ['Tax', money(offer.tax)], ['Core', money(offer.coreValue)], ['Core shipping', money(offer.coreShipping)],
        ['Delivery cutoff', offer.deliveryCutoff], ['Match details', offer.matchDetails],
        ['Quote expires', offer.expiresAt]
    ];
    return [...fields, ...(offer.notes || []).map((note) => [note.label || 'Vendor note', note.message])]
        .filter(([, value]) => value != null && value !== '')
        .map(([label, value], index) => ({ key: String(index), label, value }));
}

function offerCards(row, offers) {
    const compared = offers.map((offer) => {
        const displayed = { ...offer, ...(offer.key === row.selectedKey ? row.preparedOffer : null) };
        const warrantyCount = warrantyOptions(displayed).length;
        const selectable = Boolean(displayed.quoteToken) && (displayed.vendor !== 'CK' || warrantyCount > 0);
        return { ...displayed, warrantyCount, selectable };
    });
    const selectableOffers = compared.filter((offer) => offer.selectable);
    const canRank = selectableOffers.length > 1 && !row.requests.some((request) => request.pending) &&
        selectableOffers.every((offer) => amount(offer.comparisonAmount) !== null);
    const priceRank = (offer) => (offer.selectable ? amount(offer.comparisonAmount) : null) ?? Infinity;
    const lowest = canRank ? selectableOffers.reduce((min, offer) => Math.min(min, priceRank(offer)), Infinity) : null;
    return compared.sort((first, second) => {
        const firstPrice = priceRank(first);
        const secondPrice = priceRank(second);
        return firstPrice === secondPrice ? 0 : firstPrice - secondPrice;
    }).map((offer) => {
        const selected = offer.key === row.selectedKey;
        const { selectable, warrantyCount } = offer;
        const isLowest = canRank && selectable && amount(offer.comparisonAmount) === lowest;
        const total = money(offer.vendorTotal);
        const awaitsWarrantyPrice = offer.vendor === 'CK' && selectable && !total;
        return {
            ...offer, selected, isLowest, selectable,
            cardClass: ['quote-card', isLowest && 'lowest', selected && 'selected'].filter(Boolean).join(' '),
            selectLabel: selected ? 'Selected' : 'Select Quote',
            selectDisabled: selected || row.checkingPrice || !selectable,
            comparableText: money(offer.comparisonAmount) || (awaitsWarrantyPrice ? 'After warranty pricing' : 'Not provided'),
            unitPriceText: money(offer.unitPrice),
            totalText: total || (awaitsWarrantyPrice ? 'After warranty pricing' : 'Not provided'),
            shippingText: money(offer.shipping),
            shippingMethod: offer.shippingType || 'Not provided',
            deliveryText: deliveryText(offer.deliveryDate),
            warrantyText: offer.warrantyLabel || (warrantyCount
                ? warrantyCount + (warrantyCount === 1 ? ' option' : ' options') : 'Not provided'),
            details: extraDetails(offer)
        };
    });
}

function usableLaborChoices(labor) {
    return (labor?.choices || []).filter((choice) => amount(choice.standardTime) !== null);
}

function selectedLabor(row) {
    return usableLaborChoices(row.labor).find((choice) => choice.key === row.laborKey);
}

export default class VendorPricingModal extends LightningModal {
    @api claimId;
    @api selectedLines = [];

    rows = [];
    lookupStarted = false;
    stopRequests = false;
    preferencesOpen = false;
    preferenceDraft = { ...EMPTY_PREFERENCES };

    connectedCallback() {
        if (this.lookupStarted) return;
        this.lookupStarted = true;
        this.rows = this.selectedLines.map((line, index) => ({
            key: line.rowKey,
            line: lineInput(line),
            title: 'Item ' + (index + 1) + ' · ' + line.detailType,
            job: line.jobNumber || '—',
            lossComponent: line.lossComponentName || line.description || '—',
            partNumber: line.partNumber || '—',
            adjustedQuantity: line.adjustedQuantity ?? '—',
            isPart: line.detailType === 'Part',
            requests: line.detailType === 'Part'
                ? PART_VENDORS.map((vendor) => ({ ...vendor, pending: true, offers: [], issues: [] }))
                : [],
            selectedKey: '',
            warrantyId: '',
            preparedOffer: null,
            checkingPrice: false,
            priceError: '',
            labor: null,
            laborPending: line.detailType === 'Labor',
            laborError: '',
            vehicleId: '',
            componentKey: '',
            laborKey: ''
        }));

        if (this.rows.length === 0) {
            this.close();
            return;
        }

        const partKeys = this.rows.filter((row) => row.isPart).map((row) => row.key);
        const laborKeys = this.rows.filter((row) => !row.isPart).map((row) => row.key);
        // Process each vendor's selected rows in order. A slow vendor does not block the other vendor.
        return Promise.all([
            ...PART_VENDORS.map((vendor) => this.loadVendorRows(vendor, partKeys)),
            this.loadLaborRows(laborKeys)
        ]);
    }

    disconnectedCallback() {
        this.stopRequests = true;
    }

    rowFor(key) {
        return this.rows.find((row) => row.key === key);
    }

    updateRow(key, update) {
        if (!this.stopRequests) {
            this.rows = this.rows.map((row) => row.key === key ? { ...row, ...update(row) } : row);
        }
    }

    get displayRows() {
        return this.rows.map((row) => {
            if (row.isPart) {
                const offers = row.requests.flatMap((request) => request.offers);
                const current = offers.find((offer) => offer.key === row.selectedKey);
                const options = warrantyOptions(current);
                const pendingVendors = row.requests.filter((request) => request.pending).map((request) => request.name);
                const pending = pendingVendors.length > 0;
                return {
                    ...row,
                    cards: offerCards(row, offers),
                    hasOffers: offers.length > 0,
                    offerCount: offers.length,
                    searchBasis: String(row.line.partNumber ?? '').trim() ? 'Part Number' : 'Loss Component',
                    pending, noOffers: offers.length === 0 && !pending,
                    pendingVendors: pendingVendors.join(', '),
                    issues: row.requests.flatMap((request) => request.issues),
                    selection: current,
                    warrantyOptions: options,
                    chooseWarranty: current?.vendor === 'CK' && options.length > 1,
                    verifiedTotal: money(row.preparedOffer?.vendorTotal)
                };
            }
            return {
                ...row,
                vehicleOptions: (row.labor?.vehicles || []).map((entry) => ({ label: entry.label, value: entry.id })),
                showVehicleSelect: (row.labor?.vehicles || []).length > 1,
                componentOptions: (row.labor?.components || []).map((entry) => ({ label: entry.label, value: entry.key })),
                laborOptions: usableLaborChoices(row.labor).map((entry) => ({
                    label: [entry.operation, entry.qualifier, entry.standardTime]
                        .filter((value) => value != null && value !== '').join(' · '),
                    value: entry.key
                })),
                selectedLabor: selectedLabor(row)
            };
        });
    }

    get selections() {
        return this.rows.flatMap((row) => {
            if (row.isPart) {
                const offer = row.preparedOffer;
                return offer ? [{
                    rowKey: row.key, detailType: 'Part', quoteToken: offer.quoteToken,
                    quoteNumber: offer.quoteNumber, total: offer.vendorTotal
                }] : [];
            }
            const choice = selectedLabor(row);
            return choice ? [{
                rowKey: row.key, detailType: 'Labor', standardTime: choice.standardTime,
                payeeId: row.labor.repairShopId, payeeName: row.labor.repairShopName
            }] : [];
        });
    }

    get hasPartRows() { return this.rows.some((row) => row.isPart); }
    get modalTitle() {
        if (!this.rows.length) return 'Vendor Pricing';
        if (this.rows.every((row) => row.isPart)) return 'Parts Pricing Comparison';
        return this.hasPartRows ? 'Vendor Pricing' : 'Labor Standard Time';
    }
    get hasMultipleRows() { return this.rows.length > 1; }
    get tealRequests() {
        return this.rows.flatMap((row) => row.requests.filter((request) => request.code === TEAL.code));
    }
    get tealSearchPending() { return this.tealRequests.some((request) => request.pending); }
    get preferenceFields() {
        const applicable = this.tealRequests.filter((request) => request.preferences);
        const pending = this.tealSearchPending;
        return PREFERENCES.map(({ name, label }) => {
            const first = applicable[0]?.preferences[name] || [];
            const shared = first.filter((option) => option.label?.trim().toLowerCase() !== 'all' &&
                applicable.every((request) => (request.preferences[name] || []).some((entry) =>
                    entry.value === option.value && entry.label === option.label)));
            shared.sort((a, b) => a.label.localeCompare(b.label));
            return {
                name, label, options: [QUICK_OPTION, ...shared], value: this.preferenceDraft[name],
                disabled: shared.length === 0 || pending
            };
        });
    }
    get hasSharedPreferences() { return this.preferenceFields.some((field) => field.options.length > 1); }
    get searchTealDisabled() {
        return this.tealSearchPending || !this.hasSharedPreferences || this.rows.some((row) => row.checkingPrice);
    }
    get preferenceButtonLabel() { return this.preferencesOpen ? 'Hide Pricing Preferences' : 'Pricing Preferences'; }
    get applyDisabled() { return this.selections.length === 0 || this.rows.some((row) => row.checkingPrice); }
    get applyLabel() { return 'Apply Selected (' + this.selections.length + ')'; }
    get closeLabel() { return this.selections.length ? 'Cancel' : 'Close'; }

    handleTogglePreferences() {
        this.preferencesOpen = !this.preferencesOpen;
    }

    handlePreferenceChange(event) {
        const { name } = event.currentTarget;
        const value = event.detail.value;
        if (this.preferenceFields.some((field) => field.name === name &&
            field.options.some((option) => option.value === value))) {
            this.preferenceDraft = { ...this.preferenceDraft, [name]: value };
        }
    }

    async handleSearchTeal() {
        if (this.searchTealDisabled || this.stopRequests) return;
        const preferences = Object.fromEntries(this.preferenceFields.map((field) => [
            field.name, field.options.some((option) => option.value === field.value) ? field.value : ''
        ]));
        this.preferenceDraft = preferences;
        const keys = this.rows.filter((row) => row.requests.some((request) =>
            request.code === TEAL.code && request.preferences)).map((row) => row.key);
        const pendingKeys = new Set(keys);
        this.rows = this.rows.map((row) => {
            if (!pendingKeys.has(row.key)) return row;
            const teal = row.requests.find((request) => request.code === TEAL.code);
            const repriceSelectedTeal = teal.offers.some((offer) => offer.key === row.selectedKey);
            return {
                ...row, requests: row.requests.map((request) => request === teal
                    ? { ...request, offers: [], issues: [], pending: true } : request),
                ...(repriceSelectedTeal ? {
                    selectedKey: '', warrantyId: '', preparedOffer: null, priceError: ''
                } : {})
            };
        });
        await this.loadVendorRows(TEAL, keys, preferences);
    }

    async loadVendorRows(vendor, keys, preferences = EMPTY_PREFERENCES) {
        for (const key of keys) {
            if (this.stopRequests) break;
            await this.loadPartQuotes(key, vendor, preferences);
        }
    }

    async loadPartQuotes(key, vendor, preferences) {
        let offers = [];
        let issues = [];
        let tealPreferences = null;
        try {
            const vendorOptions = (name) => vendor.code === TEAL.code && preferences[name]
                ? [preferences[name]] : [];
            const reply = await getPartQuotes({
                claimId: this.claimId, line: this.rowFor(key).line, vendor: vendor.code,
                catalogCodes: vendorOptions('catalogCodes'),
                shippingCodes: vendorOptions('shippingCodes'),
                warrantyCodes: vendorOptions('warrantyCodes')
            });
            const response = JSON.parse(reply);
            if (!Array.isArray(response?.offers) || !Array.isArray(response?.issues)) {
                throw new Error('The vendor returned an unreadable quote response.');
            }
            offers = response.offers.map((offer, index) => ({
                ...offer, key: vendor.code + '-' + index, vendor: vendor.code,
                vendorLabel: offer.vendorLabel || vendor.name,
                availability: offer.availability || 'Not provided'
            }));
            issues = response.issues.length
                ? response.issues
                : (offers.length === 0 ? ['No quotes returned.'] : []);
            tealPreferences = response.tealPreferences || null;
        } catch (error) {
            issues = [message(error)];
        }
        this.updateRow(key, (row) => ({
            requests: row.requests.map((request) => request.code === vendor.code
                ? { ...request, pending: false, offers,
                    preferences: tealPreferences ?? request.preferences,
                    issues: [...new Set(issues)].map((issue) => vendor.name + ' · ' + issue) }
                : request)
        }));
    }

    async handleSelectQuote(event) {
        const { rowKey, offerKey } = event.currentTarget.dataset;
        const row = this.rowFor(rowKey);
        if (!row || row.checkingPrice || row.selectedKey === offerKey) return;
        const offer = row.requests.flatMap((request) => request.offers).find((entry) => entry.key === offerKey);
        if (!offer?.quoteToken) return;

        const options = warrantyOptions(offer);
        const needsWarranty = offer.vendor === 'CK';
        if (needsWarranty && options.length === 0) return;
        const warrantyId = needsWarranty && options.length === 1 ? options[0].value : '';
        this.updateRow(rowKey, () => ({
            selectedKey: offerKey, warrantyId, preparedOffer: null, priceError: ''
        }));
        if (!needsWarranty || warrantyId !== '') await this.checkPrice(rowKey);
    }

    async handleWarranty(event) {
        const { rowKey } = event.currentTarget.dataset;
        const row = this.rowFor(rowKey);
        const value = event.detail.value;
        if (!row || row.checkingPrice || row.warrantyId === value) return;
        const offer = row.requests.flatMap((request) => request.offers).find((entry) => entry.key === row.selectedKey);
        if (!warrantyOptions(offer).some((option) => option.value === value)) return;

        this.updateRow(rowKey, () => ({ warrantyId: value, preparedOffer: null, priceError: '' }));
        await this.checkPrice(rowKey);
    }

    handleClearQuote(event) {
        const { rowKey } = event.currentTarget.dataset;
        if (this.rowFor(rowKey)?.checkingPrice) return;
        this.updateRow(rowKey, () => ({
            selectedKey: '', warrantyId: '', preparedOffer: null, priceError: ''
        }));
    }

    handleRetryPrice(event) {
        return this.checkPrice(event.currentTarget.dataset.rowKey);
    }

    async checkPrice(key) {
        const row = this.rowFor(key);
        if (!row || row.checkingPrice || this.stopRequests) return;
        const offer = row.requests.flatMap((request) => request.offers).find((entry) => entry.key === row.selectedKey);
        if (!offer?.quoteToken || (offer.vendor === 'CK' && row.warrantyId === '')) return;

        this.updateRow(key, () => ({ checkingPrice: true, preparedOffer: null, priceError: '' }));
        try {
            const reply = await confirmPartQuote({
                claimId: this.claimId, line: row.line, quoteToken: offer.quoteToken,
                warrantyId: row.warrantyId === '' ? null : Number(row.warrantyId)
            });
            const verified = JSON.parse(reply);
            const total = amount(verified?.vendorTotal);
            if (!verified?.quoteToken || !verified.quoteNumber || total === null || total <= 0) {
                throw new Error('The vendor did not return a verified total for this selection.');
            }
            const preparedOffer = {
                ...verified, notes: offer.notes, warranties: offer.warranties
            };
            if (offer.vendor === 'CK') {
                preparedOffer.shipping = verified.shipping ?? null;
                preparedOffer.tax = verified.tax ?? null;
                preparedOffer.coreShipping = verified.coreShipping ?? null;
            }
            this.updateRow(key, () => ({ preparedOffer }));
        } catch (error) {
            this.updateRow(key, () => ({ priceError: message(error) }));
        } finally {
            this.updateRow(key, () => ({ checkingPrice: false }));
        }
    }

    async loadLaborRows(keys) {
        for (const key of keys) {
            if (this.stopRequests) break;
            await this.loadLabor(key, '', '');
        }
    }

    async loadLabor(key, vehicleId, componentKey) {
        if (this.stopRequests) return;
        this.updateRow(key, () => ({
            laborPending: true, laborError: '', laborKey: '', vehicleId, componentKey
        }));
        try {
            const reply = await getLaborChoices({
                claimId: this.claimId, line: this.rowFor(key).line,
                carId: vehicleId || null, componentKey: componentKey || null
            });
            const labor = JSON.parse(reply);
            let laborError = '';
            if (!labor.vehicles.length) laborError = 'ALLDATA found no vehicle for the Contract VIN.';
            else if (labor.selectedCarId && !labor.components.length) {
                laborError = 'The vehicle has no Parts and Labor components.';
            } else if (componentKey && !usableLaborChoices(labor).length) {
                laborError = 'This component has no usable Standard Time.';
            }
            this.updateRow(key, () => ({ labor, vehicleId: labor.selectedCarId || '', laborError }));
        } catch (error) {
            this.updateRow(key, (row) => ({
                laborError: message(error),
                labor: row.labor ? {
                    ...row.labor, ...(componentKey ? {} : { components: [] }), choices: []
                } : null
            }));
        } finally {
            this.updateRow(key, () => ({ laborPending: false }));
        }
    }

    handleVehicle(event) {
        const { rowKey } = event.currentTarget.dataset;
        if (this.rowFor(rowKey)?.laborPending) return;
        return this.loadLabor(rowKey, event.detail.value, '');
    }

    handleComponent(event) {
        const { rowKey } = event.currentTarget.dataset;
        const row = this.rowFor(rowKey);
        if (!row || row.laborPending) return;
        return this.loadLabor(rowKey, row.vehicleId, event.detail.value);
    }

    handleLabor(event) {
        const { rowKey } = event.currentTarget.dataset;
        if (this.rowFor(rowKey)?.laborPending) return;
        this.updateRow(rowKey, () => ({ laborKey: event.detail.value }));
    }

    handleApply() {
        if (this.applyDisabled) return;
        this.stopRequests = true;
        this.close(this.selections);
    }

    handleClose() {
        this.stopRequests = true;
        this.close();
    }
}