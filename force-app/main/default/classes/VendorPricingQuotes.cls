/** Verifies vendor quotes across editor requests and applies the confirmed total on save. */
public with sharing class VendorPricingQuotes {
    private static final String CERTIFICATE_NAME = 'Vendor_Pricing_Quote_Signing';
    private static final String ALGORITHM = 'RSA-SHA256';
    private static final String INVALID_QUOTE = 'This vendor quote could not be verified. Get a new quote.';
    private static final String CERTIFICATE_ERROR =
        'Configure the Vendor_Pricing_Quote_Signing certificate in Certificate and Key Management.';
    private static final Set<String> UNAVAILABLE =
        new Set<String>{'no', 'unavailable', 'out of stock', 'not available'};

    private static Set<Id> applying = new Set<Id>();
    private static Map<String, Integer> insertPins = new Map<String, Integer>();
    @TestVisible private static QuoteSignature signatureService = new QuoteSignature();

    public virtual class QuoteSignature {
        public virtual Blob sign(Blob data) {
            return Crypto.signWithCertificate(ALGORITHM, data, CERTIFICATE_NAME);
        }

        public virtual Boolean verify(Blob data, Blob signature) {
            return Crypto.verify(ALGORITHM, data, signature, CERTIFICATE_NAME);
        }
    }

    private class QuoteToken {
        public Id userId;
        public String fingerprint;
        public String nonce;
        public Boolean confirmed;
        public String vendor;
        public String quoteNumber;
        public String quoteId;
        public Decimal quantity;
        public Decimal total;
        public Datetime expiresAt;
        public List<VendorPricingOffer.Warranty> warranties;
    }

    public static void signOffers(VendorPricingRequestContext context, List<VendorPricingOffer> offers) {
        String requestFingerprint = fingerprint(context, context.lines[0]);
        Integer quoteNumberLength = ClaimItem.Vendor_Quote_Number__c.getDescribe().getLength();
        for (VendorPricingOffer offer : offers) {
            if (String.isBlank(offer.quoteNumber) || offer.quoteNumber.length() > quoteNumberLength ||
                (offer.availability != null && UNAVAILABLE.contains(offer.availability.toLowerCase())) ||
                (offer.vendor == 'TEAL' && (offer.vendorTotal == null || offer.vendorTotal <= 0)) ||
                (offer.vendor == 'CK' && (String.isBlank(offer.quoteId) || offer.warranties.isEmpty()))) {
                continue;
            }
            QuoteToken token = new QuoteToken();
            token.userId = UserInfo.getUserId();
            token.fingerprint = requestFingerprint;
            token.nonce = String.valueOf(Crypto.getRandomLong());
            token.confirmed = false;
            token.vendor = offer.vendor;
            token.quoteNumber = offer.quoteNumber;
            token.quoteId = offer.quoteId;
            token.quantity = offer.quantity;
            token.total = offer.vendorTotal;
            token.expiresAt = offer.expiresAt;
            token.warranties = offer.vendor == 'CK' ? offer.warranties : null;
            offer.quoteToken = sign(token);
        }
    }

    public static VendorPricingOffer prepare(
        VendorPricingRequestContext context, String quoteToken, Integer warrantyId
    ) {
        QuoteToken token = verify(quoteToken, context, context.lines[0], false);
        VendorPricingOffer offer = new VendorPricingOffer();
        offer.vendor = token.vendor;
        offer.quoteId = token.quoteId;
        offer.quoteNumber = token.quoteNumber;
        offer.quantity = token.quantity;
        offer.vendorTotal = token.total;
        offer.expiresAt = token.expiresAt;
        if (token.vendor == 'CK') {
            offer.warranties = token.warranties;
            offer = VendorPricingPartOffers.priceCkSelection(offer, context, warrantyId);
        }
        if (offer.vendorTotal == null || offer.vendorTotal <= 0) {
            throw new VendorPricingRuntime.PricingException('This quote has no payable total.');
        }
        token.total = offer.vendorTotal;
        token.confirmed = true;
        token.warranties = null;
        offer.quoteToken = sign(token);
        return offer;
    }

    public static Map<Integer, VendorPricingOffer> validateSave(
        Id claimId, List<ClaimItem> drafts, List<String> quoteTokens
    ) {
        Map<Integer, VendorPricingOffer> selected = new Map<Integer, VendorPricingOffer>();
        if (quoteTokens == null) return selected;
        if (quoteTokens.size() != drafts.size()) {
            throw new VendorPricingRuntime.PricingException('Reload the selected Claim Items.');
        }

        List<VendorPricingLineInput> inputs = new List<VendorPricingLineInput>();
        Set<String> usedTokens = new Set<String>();
        for (Integer index = 0; index < quoteTokens.size(); index++) {
            String token = quoteTokens[index];
            if (String.isBlank(token)) continue;
            if (usedTokens.contains(token)) {
                throw new VendorPricingRuntime.PricingException('Get a separate quote for each Claim Item.');
            }
            usedTokens.add(token);
            ClaimItem item = drafts[index];
            checkPermissions(item.Id == null);
            VendorPricingLineInput input = new VendorPricingLineInput();
            input.rowKey = String.valueOf(index);
            input.claimItemId = item.Id;
            input.detailType = item.Detail_Type__c;
            input.partNumber = item.Part_Number__c;
            input.adjustedQuantity = item.Quantity__c;
            input.coverageLevelDetailId = item.Coverage_Level_Detail__c;
            input.description = item.Description;
            inputs.add(input);
        }
        if (inputs.isEmpty()) return selected;

        VendorPricingRequestContext context = VendorPricingContextService.build(claimId, inputs);
        for (VendorPricingLineContext line : context.lines) {
            Integer index = Integer.valueOf(line.rowKey);
            selected.put(index, confirmedQuote(quoteTokens[index], context, line));
        }
        if (selected.size() != inputs.size()) {
            throw new VendorPricingRuntime.PricingException(INVALID_QUOTE);
        }
        return selected;
    }

    @TestVisible
    private static VendorPricingOffer confirmedQuote(
        String quoteToken, VendorPricingRequestContext context, VendorPricingLineContext line
    ) {
        QuoteToken token = verify(quoteToken, context, line, true);
        if (token.total == null || token.total <= 0) {
            throw new VendorPricingRuntime.PricingException(INVALID_QUOTE);
        }
        VendorPricingOffer offer = new VendorPricingOffer();
        offer.quoteNumber = token.quoteNumber;
        offer.vendorTotal = token.total;
        return offer;
    }

    public static void applyForSave(Map<Integer, VendorPricingOffer> selected, Map<Integer, ClaimItem> items) {
        for (Integer index : selected.keySet()) {
            ClaimItem item = items.get(index);
            if (item == null) {
                throw new VendorPricingRuntime.PricingException('The selected Claim Item could not be saved.');
            }
            VendorPricingOffer quote = selected.get(index);
            item.Vendor_Quote_Number__c = quote.quoteNumber;
            item.Rate__c = quote.vendorTotal;
            if (item.Id == null) {
                String key = item.ClaimId + ':' + item.Vendor_Quote_Number__c;
                insertPins.put(key, insertPins.containsKey(key) ? insertPins.get(key) + 1 : 1);
            } else {
                applying.add(item.Id);
            }
        }
    }

    public static void clearSaveContext() {
        applying.clear();
        insertPins.clear();
    }

    public static void handleBeforeInsert(List<ClaimItem> items) {
        for (ClaimItem item : items) {
            if (String.isBlank(item.Vendor_Quote_Number__c)) continue;
            String key = item.ClaimId + ':' + item.Vendor_Quote_Number__c;
            Integer remaining = insertPins.get(key);
            if (remaining == null || remaining == 0) {
                item.Vendor_Quote_Number__c = null;
            } else {
                insertPins.put(key, remaining - 1);
            }
        }
    }

    public static void handleBeforeUpdate(Map<Id, ClaimItem> previous, List<ClaimItem> changed) {
        for (ClaimItem item : changed) {
            ClaimItem old = previous.get(item.Id);
            if (old == null || applying.contains(item.Id)) continue;
            Boolean changedInput = old.Payee_Name__c != item.Payee_Name__c ||
                old.ClaimId != item.ClaimId || old.Detail_Type__c != item.Detail_Type__c ||
                old.Quantity__c != item.Quantity__c || old.Part_Number__c != item.Part_Number__c ||
                old.Coverage_Level_Detail__c != item.Coverage_Level_Detail__c;
            Boolean wasQuoted = String.isNotBlank(old.Vendor_Quote_Number__c);
            Boolean changedRate = wasQuoted && old.Rate__c != item.Rate__c;
            item.Vendor_Quote_Number__c = changedInput || changedRate ? null : old.Vendor_Quote_Number__c;
            if (wasQuoted && changedInput && !changedRate) {
                item.Rate__c = null;
            }
        }
    }

    private static String sign(QuoteToken token) {
        Blob data = Blob.valueOf(JSON.serialize(token, true));
        Blob signature;
        try {
            signature = signatureService.sign(data);
        } catch (Exception error) {
            throw new VendorPricingRuntime.PricingException(CERTIFICATE_ERROR);
        }
        return EncodingUtil.base64Encode(data) + '.' + EncodingUtil.base64Encode(signature);
    }

    private static QuoteToken verify(
        String quoteToken, VendorPricingRequestContext context, VendorPricingLineContext line,
        Boolean confirmed
    ) {
        if (String.isBlank(quoteToken)) throw new VendorPricingRuntime.PricingException(INVALID_QUOTE);
        List<String> pieces = quoteToken.split('[.]');
        if (pieces.size() != 2) throw new VendorPricingRuntime.PricingException(INVALID_QUOTE);
        Blob data;
        Blob signature;
        try {
            data = EncodingUtil.base64Decode(pieces[0]);
            signature = EncodingUtil.base64Decode(pieces[1]);
        } catch (Exception error) {
            throw new VendorPricingRuntime.PricingException(INVALID_QUOTE);
        }
        Boolean verified;
        try {
            verified = signatureService.verify(data, signature);
        } catch (Exception error) {
            throw new VendorPricingRuntime.PricingException(CERTIFICATE_ERROR);
        }
        if (!verified) throw new VendorPricingRuntime.PricingException(INVALID_QUOTE);

        QuoteToken token = (QuoteToken) JSON.deserialize(data.toString(), QuoteToken.class);
        if (token == null || token.confirmed != confirmed || token.userId != UserInfo.getUserId() ||
            (token.vendor != 'TEAL' && token.vendor != 'CK') || String.isBlank(token.quoteNumber)) {
            throw new VendorPricingRuntime.PricingException(INVALID_QUOTE);
        }
        if (token.expiresAt != null && token.expiresAt <= System.now()) {
            throw new VendorPricingRuntime.PricingException('This vendor quote expired. Get a new quote.');
        }
        if (line.detailType != 'Part' || line.adjustedQuantity == null || line.adjustedQuantity <= 0 ||
            line.adjustedQuantity != line.adjustedQuantity.setScale(0, System.RoundingMode.DOWN) ||
            token.quantity != line.adjustedQuantity || token.fingerprint != fingerprint(context, line)) {
            throw new VendorPricingRuntime.PricingException('The Claim Item or Repair Shop changed. Get a new quote.');
        }
        return token;
    }

    private static String fingerprint(VendorPricingRequestContext context, VendorPricingLineContext line) {
        List<Object> inputs = new List<Object>{
            UserInfo.getOrganizationId(), context.claimId, line.claimItemId, context.vin, context.currentMileage,
            context.repairShopAccountId, context.repairShopStreet, context.repairShopCity, context.repairShopState,
            context.repairShopPostalCode, context.repairShopCountry, line.partNumber,
            line.coverageLevelDetailId, line.lossCategory, line.detailType
        };
        return EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(JSON.serialize(inputs))));
    }

    private static void checkPermissions(Boolean inserting) {
        Schema.DescribeSObjectResult item = ClaimItem.SObjectType.getDescribe();
        Schema.DescribeFieldResult rate = ClaimItem.Rate__c.getDescribe();
        if (inserting ? (!item.isCreateable() || !rate.isCreateable()) :
            (!item.isUpdateable() || !rate.isUpdateable())) {
            throw new VendorPricingRuntime.PricingException('You do not have permission to apply the quote.');
        }
    }
}