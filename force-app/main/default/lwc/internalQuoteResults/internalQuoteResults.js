import { LightningElement, track, wire } from 'lwc';
import { CurrentPageReference, NavigationMixin } from 'lightning/navigation';

const AUTO_COLUMNS = [
    { label: 'Dealer Program ID', fieldName: 'dealerProgramId', type: 'text', sortable: true, initialWidth: 145 },
    { label: 'Product', fieldName: 'product', type: 'text', sortable: true, initialWidth: 165 },
    { label: 'Coverage Level', fieldName: 'coverageLevel', type: 'text', sortable: true, initialWidth: 155 },
    { label: 'New / Used', fieldName: 'newOrUsed', type: 'text', sortable: true, initialWidth: 110 },
    { label: 'Term (Months)', fieldName: 'contractTermMonths', type: 'number', sortable: true, initialWidth: 130 },
    { label: 'Term (Mileage)', fieldName: 'contractTermMileage', type: 'number', sortable: true, initialWidth: 135 },
    { label: 'Validation Days', fieldName: 'validationDays', type: 'number', sortable: true, initialWidth: 135 },
    { label: 'Validation Miles', fieldName: 'validationMiles', type: 'number', sortable: true, initialWidth: 135 },
    { label: 'Deductible', fieldName: 'deductible', type: 'currency', sortable: true, initialWidth: 120 },
    { label: 'Net Dealer Cost', fieldName: 'dealerCost', type: 'currency', sortable: true, initialWidth: 145 },
    { label: 'Monthly Dealer Cost', fieldName: 'monthlyDealerCost', type: 'currency', sortable: true, initialWidth: 165 },
    { label: 'Surcharges', fieldName: 'surcharges', type: 'text', sortable: true, initialWidth: 140 },
    { label: 'Rate Class', fieldName: 'rateClass', type: 'text', sortable: true, initialWidth: 115 }
];

const HOME_COLUMNS = [
    { label: 'Dealer Program ID', fieldName: 'dealerProgramId', type: 'text', sortable: true, initialWidth: 145 },
    { label: 'Product', fieldName: 'product', type: 'text', sortable: true, initialWidth: 170 },
    { label: 'Coverage Level', fieldName: 'coverageLevel', type: 'text', sortable: true, initialWidth: 155 },
    { label: 'Term (Months)', fieldName: 'contractTermMonths', type: 'number', sortable: true, initialWidth: 130 },
    { label: 'Validation Days', fieldName: 'validationDays', type: 'number', sortable: true, initialWidth: 135 },
    { label: 'Deductible', fieldName: 'deductible', type: 'currency', sortable: true, initialWidth: 120 },
    { label: 'Dealer Cost', fieldName: 'dealerCost', type: 'currency', sortable: true, initialWidth: 130 },
    { label: 'Monthly Dealer Cost', fieldName: 'monthlyDealerCost', type: 'currency', sortable: true, initialWidth: 165 },
    { label: 'Water Well Pump', fieldName: 'waterWellPump', type: 'text', initialWidth: 145 },
    { label: 'Refrigerator Ice Maker', fieldName: 'refrigeratorIceMaker', type: 'text', initialWidth: 170 },
    { label: 'Stand Alone Ice Maker', fieldName: 'standAloneIceMaker', type: 'text', initialWidth: 170 },
    { label: 'Secondary Refrigerator', fieldName: 'secondaryRefrigerator', type: 'text', initialWidth: 175 },
    { label: 'Secondary Freezer', fieldName: 'secondaryFreezer', type: 'text', initialWidth: 150 },
    { label: 'Swimming Pool', fieldName: 'swimmingPool', type: 'text', initialWidth: 135 },
    { label: 'Spa', fieldName: 'spa', type: 'text', initialWidth: 100 },
    { label: 'Clothes Washer / Dryer', fieldName: 'clothesWasherDryer', type: 'text', initialWidth: 175 },
    { label: 'Central Vac', fieldName: 'centralVac', type: 'text', initialWidth: 120 },
    { label: 'Garage Door Opener', fieldName: 'garageDoorOpener', type: 'text', initialWidth: 165 }
];

export default class InternalQuoteResults extends NavigationMixin(LightningElement) {

    @track request = {};
    @track quotes = [];

    isLoading = true;
    errorMessage = '';
    sortedBy = '';
    sortedDirection = 'asc';

    @wire(CurrentPageReference)
    handlePageReference() {
        // Reload sessionStorage whenever navigation state (e.g. c__requestId) changes
        // on an already-mounted tab so repeat quote submissions never show stale results.
        this.isLoading = true;
        this.errorMessage = '';
        this.sortedBy = '';
        this.sortedDirection = 'asc';
        this.loadResults();
    }

    connectedCallback() {
        this.loadResults();
    }

    loadResults() {
        try {
            const storedRequest = sessionStorage.getItem('internalQuoteRequest');
            const storedResults = sessionStorage.getItem('internalQuoteResults');

            this.request = storedRequest ? JSON.parse(storedRequest) : {};

            if (!storedResults) {
                this.quotes = [];
                return;
            }

            const parsedResults = JSON.parse(storedResults);

            // Supports either a direct list or a response containing quotes.
            let resultList = [];

            if (Array.isArray(parsedResults)) {
                resultList = parsedResults;
            } else if (parsedResults && Array.isArray(parsedResults.quotes)) {
                resultList = parsedResults.quotes;
            }

            // Handle a response containing an error.
            if (parsedResults && !Array.isArray(parsedResults)) {
                if (parsedResults.status && Number(parsedResults.status) !== 200) {
                    this.errorMessage = parsedResults.error || 'Unable to retrieve quotes.';
                    this.quotes = [];
                    return;
                }

                if (parsedResults.error) {
                    this.errorMessage = parsedResults.error;
                    this.quotes = [];
                    return;
                }
            }

            this.quotes = resultList
                .filter(item => item && Object.keys(item).length > 0)
                .map((item, index) => ({
                    ...item,
                    rowKey: String(index + 1)
                }));

        } catch (error) {
            this.errorMessage = 'Unable to load quote results. Please retrieve the quotes again.';
            this.quotes = [];

            // eslint-disable-next-line no-console
            console.error('Quote results loading error:', error);

        } finally {
            this.isLoading = false;
        }
    }

    handleSort(event) {
        const { fieldName, sortDirection } = event.detail;
        const cloneData = [...this.quotes];
        const isReverse = sortDirection === 'desc' ? -1 : 1;

        cloneData.sort((a, b) => {
            const valA = a[fieldName];
            const valB = b[fieldName];

            if (valA === valB) {
                return 0;
            }
            if (valA === null || valA === undefined || valA === '') {
                return 1;
            }
            if (valB === null || valB === undefined || valB === '') {
                return -1;
            }
            if (typeof valA === 'number' && typeof valB === 'number') {
                return (valA - valB) * isReverse;
            }
            return String(valA).localeCompare(String(valB), undefined, { numeric: true }) * isReverse;
        });

        this.quotes = cloneData;
        this.sortedBy = fieldName;
        this.sortedDirection = sortDirection;
    }

    handleNewQuoteRequest() {
        this[NavigationMixin.Navigate]({
            type: 'standard__component',
            attributes: {
                componentName: 'c__InternalQuoteRequestWrapper'
            }
        });
    }

    get columns() {
        if (this.isHome) {
            return HOME_COLUMNS;
        }
        return AUTO_COLUMNS;
    }

    get hasRequest() {
        return this.request && Object.keys(this.request).length > 0;
    }

    get hasQuotes() {
        return this.quotes && this.quotes.length > 0;
    }

    get quoteCount() {
        return this.quotes.length;
    }

    get showNoResults() {
        return !this.isLoading && !this.errorMessage && !this.hasQuotes;
    }

    get isAuto() {
        return this.request?.quoteType === 'Auto';
    }

    get isHome() {
        const qType = (this.request?.quoteType || '').toLowerCase();
        return qType === 'home' || qType === 'homewarranty' || qType === 'home warranty';
    }

    get hasOptions() {
        return Array.isArray(this.request?.options) && this.request.options.length > 0;
    }

    get optionsDisplay() {
        return this.request?.options ? this.request.options.join(', ') : '';
    }
}