import { LightningElement, api } from 'lwc';
import { OmniscriptBaseMixin } from 'omnistudio/omniscriptBaseMixin';

export default class IncludeRetailCostCheckbox extends OmniscriptBaseMixin(LightningElement) {
    @api recordTypeName;
    @api enforcedState;
    @api product;
    @api initialValue;

    checked = false;
    locked = false;
    initialized = false;

    renderedCallback() {
        if (this.initialized) return;
        this.initialized = true;

        const type = (this.recordTypeName || '').toUpperCase();
        const state = (this.enforcedState || '').toUpperCase();
        const product = (this.product || '').toUpperCase();

        this.locked =
            (type === 'AUTO WARRANTY' &&
                (state === 'FL' || product === 'MARATHON MBI')) ||
            (type === 'HOME WARRANTY' &&
                (state === 'FL' || state === 'CA'));
  
   //--

this.checked = this.locked || this.initialValue === true ||
    String(this.initialValue).toLowerCase() === 'true';

this.updateOmniScript(this.checked);

   //--
    }

    handleChange(event) {
        if (this.locked) return;

        this.checked = event.target.checked;
        this.updateOmniScript(this.checked);
    }

    updateOmniScript(value) {
        this.omniApplyCallResp({
            ReRatedAmount: {
                IncludeRetailCostInRecalculation: value
            }
        });
    }
}