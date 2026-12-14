/** Executes the existing part quote pipeline for one vendor and normalizes its response. */
public with sharing class VendorPricingPartOffers {
    public class Result {
        public List<VendorPricingOffer> offers = new List<VendorPricingOffer>();
        public List<String> issues = new List<String>();
    }

    public static Result quote(
        VendorPricingRequestContext context, String vendor, VendorPricingRequestBuilder.Options options
    ) {
        Result result = new Result();
        VendorPricingLineContext line = context.lines[0];
        if (line.detailType != 'Part' || (vendor != 'TEAL' && vendor != 'CK')) {
            throw new VendorPricingRuntime.PricingException('Select a Part row and a supported parts vendor.');
        }
        if (line.searchMode == 'PART_NUMBER') {
            options.searchVariantByRowKey.put(line.rowKey, 'OEM');
        } else if (String.isNotBlank(line.lossCategory)) {
            options.searchVariantByRowKey.put(line.rowKey, line.lossCategory);
            options.preferenceContextByRowKey.put(line.rowKey, 'POWERTRAIN');
        }
        VendorEndpointResolver.Result resolved = VendorEndpointResolver.resolve(context, options.searchVariantByRowKey);
        for (VendorPricingValidationService.Issue issue : resolved.validation.requestIssues) {
            result.issues.add(issue.message);
        }
        for (VendorPricingValidationService.LineResult validation : resolved.validation.lineResults) {
            for (VendorPricingValidationService.Issue issue : validation.issues) result.issues.add(issue.message);
        }
        if (!result.issues.isEmpty()) return result;

        for (VendorEndpointResolver.RowPlan plan : resolved.rows) {
            for (VendorEndpointResolver.Issue issue : plan.issues) {
                if (issue.vendorDeveloperName == null || issue.vendorDeveloperName == vendor) {
                    result.issues.add(issue.message);
                }
            }
            for (VendorEndpointResolver.Route route : plan.routes) {
                if (route.vendorDeveloperName != vendor) continue;
                return executeRoute(context, route, options);
            }
        }
        if (result.issues.isEmpty()) result.issues.add('No eligible ' + label(vendor) + ' quote route for this row.');
        return result;
    }

    private static Result executeRoute(
        VendorPricingRequestContext context, VendorEndpointResolver.Route route,
        VendorPricingRequestBuilder.Options options
    ) {
        Result result = new Result();
        VendorPricingLineContext line = context.lines[0];
        VendorPricingCalloutService.Result callout = VendorPricingCalloutService.execute(
            context, route, new Set<String>{line.rowKey}, options
        );
        for (VendorPricingRequestBuilder.Issue issue : callout.preparationIssues) result.issues.add(issue.message);
        for (VendorPricingCalloutService.BatchResult batch : callout.batches) {
            VendorPricingHttpTransport.Response response = batch.response;
            VendorPricingRuntime.log(route.vendorDeveloperName, 'QUOTE', response.code, response.statusCode);
            try {
                Map<String, Object> body = VendorPricingRuntime.requireJson(response, label(route.vendorDeveloperName));
                Object found = body.get('partsFound');
                if (!(found instanceof List<Object>)) {
                    throw new VendorPricingRuntime.PricingException('The vendor returned an unexpected quote response.');
                }
                result.offers.addAll(parseOffers(route.vendorDeveloperName, (List<Object>) found, line.adjustedQuantity));
            } catch (VendorPricingRuntime.PricingException error) {
                result.issues.add(error.getMessage());
            }
        }
        return result;
    }

    @TestVisible
    private static List<VendorPricingOffer> parseOffers(String vendor, List<Object> rows, Decimal quantity) {
        List<VendorPricingOffer> offers = new List<VendorPricingOffer>();
        for (Object entry : rows) {
            Map<String, Object> row = VendorPricingRuntime.asMap(entry);
            VendorPricingOffer offer = new VendorPricingOffer();
            offer.vendor = vendor;
            offer.vendorLabel = label(vendor);
            offer.quantity = quantity;
            offer.quoteId = str(row, 'quoteId');
            offer.quoteNumber = vendor == 'TEAL' ? str(row, 'quoteNo') : offer.quoteId;
            offer.catalog = str(row, 'partCatalog');
            offer.description = str(row, 'description');
            offer.brand = str(row, 'partBrand');
            offer.partType = str(row, 'partType');
            offer.aftermarketListPrice = amount(row, 'amListPrice');
            if (vendor == 'CK') offer.expiresAt = System.now().addDays(7);
            offer.quotedPartNumber = str(row, 'quotedPartNumber');
            offer.availability = str(row, 'stockStatus');
            offer.shippingType = str(row, 'shippingType');
            offer.deliveryDate = str(row, 'deliveryDate');
            offer.deliveryCutoff = str(row, 'deliveryDateCutoffUTC');
            offer.matchDetails = str(row, 'matchDetails');
            offer.unitPrice = amount(row, 'customerPrice');
            offer.listPrice = amount(row, 'listPrice');
            offer.coreValue = amount(row, 'coreValue');
            offer.coreShipping = amount(row, 'coreShipping');
            offer.shipping = amount(row, 'shippingPrice');
            offer.tax = amount(row, 'tax');
            offer.vendorTotal = vendor == 'TEAL' ? amount(row, 'totalPrice') : null;
            String stock = offer.availability == null ? '' : offer.availability.toLowerCase();
            Boolean unavailable = new Set<String>{'no','unavailable','out of stock','not available'}.contains(stock);
            if (!unavailable && offer.unitPrice != null && offer.unitPrice > 0 &&
                (vendor == 'TEAL' || new Set<String>{'OEMPart','OEMAftermarket','Aftermarket'}.contains(offer.catalog))) {
                offer.comparisonAmount = offer.unitPrice * quantity;
            }
            for (Object raw : VendorPricingRuntime.asList(row.get('warranties'))) {
                Map<String, Object> warrantyRow = VendorPricingRuntime.asMap(raw);
                VendorPricingOffer.Warranty warranty = new VendorPricingOffer.Warranty();
                Decimal idValue = amount(warrantyRow, 'warrantyId');
                warranty.id = idValue == null ? null : idValue.intValue();
                warranty.label = str(warrantyRow, 'warrantyDisplayName');
                warranty.description = str(warrantyRow, 'warrantyDescription');
                warranty.price = amount(warrantyRow, 'warrantyPrice');
                offer.warranties.add(warranty);
            }
            if (vendor == 'TEAL' && offer.warranties.size() == 1) {
                VendorPricingOffer.Warranty option = offer.warranties[0];
                offer.warrantyLabel = option.description == null ? option.label : option.description;
            }
            collectNotes(offer, row, 'messages', 'category');
            collectNotes(offer, row, 'warnings', 'header');
            for (Object raw : VendorPricingRuntime.asList(row.get('resourceUrls'))) {
                Map<String, Object> resource = VendorPricingRuntime.asMap(raw);
                String url = str(resource, 'url');
                if (url == null) continue;
                VendorPricingOffer.Note detail = new VendorPricingOffer.Note();
                detail.label = str(resource, 'description');
                if (detail.label == null) detail.label = 'Vendor Resource';
                detail.message = url;
                offer.notes.add(detail);
            }
            if (unavailable) {
                offer.vendorTotal = null;
            }
            offers.add(offer);
        }
        return offers;
    }

    private static void collectNotes(VendorPricingOffer offer, Map<String, Object> row, String field, String title) {
        for (Object entry : VendorPricingRuntime.asList(row.get(field))) {
            Map<String, Object> note = VendorPricingRuntime.asMap(entry);
            String content = str(note, 'content');
            if (content != null) {
                VendorPricingOffer.Note detail = new VendorPricingOffer.Note();
                detail.label = str(note, title);
                detail.message = content;
                offer.notes.add(detail);
            }
        }
    }

    public static VendorPricingOffer priceCkSelection(
        VendorPricingOffer offer, VendorPricingRequestContext context, Integer warrantyId
    ) {
        for (VendorPricingOffer.Warranty warranty : offer.warranties) {
            if (warranty.id != null && warranty.id == warrantyId) {
                offer.warrantyId = warrantyId;
                offer.warrantyLabel = String.isBlank(warranty.label) ? warranty.description : warranty.label;
                break;
            }
        }
        if (offer.warrantyId == null) {
            throw new VendorPricingRuntime.PricingException('Choose a warranty provided for this quote.');
        }
        VendorPricingMetadataRepository.CalloutConfiguration config = VendorPricingRuntime.endpoint(
            'CK', 'DETAILED_PRICE_CHECK', 'POST_SELECTION_ONLY'
        );
        if (config.endpoint.HTTP_Method__c != 'POST' || config.endpoint.Relative_Path__c != '/v4/detailedPriceCheck') {
            throw new VendorPricingRuntime.PricingException('Check the C&K selected-offer price endpoint.');
        }
        Map<String, Object> request = new Map<String, Object>{
            'repairFacility' => new Map<String, Object>{'addressDetails' => orderAddress(context)},
            'parts' => new List<Object>{new Map<String, Object>{
                'quoteId' => offer.quoteId, 'quantity' => offer.quantity, 'warrantyId' => offer.warrantyId
            }}
        };
        VendorPricingHttpTransport.Response response = VendorPricingRuntime.send(config, JSON.serialize(request));
        VendorPricingRuntime.log('CK', 'SELECTED_PRICE', response.code, response.statusCode);
        Map<String, Object> body = VendorPricingRuntime.requireJson(response, 'C&K selected-offer price');
        return applyCkPrice(offer, body);
    }

    @TestVisible
    private static VendorPricingOffer applyCkPrice(VendorPricingOffer offer, Map<String, Object> body) {
        Decimal total = amount(body, 'totalOrderCost');
        List<Object> subtotals = VendorPricingRuntime.asList(body.get('subtotals'));
        if (str(body, 'orderId') != '0' || total == null || total <= 0 || subtotals.size() != 1) {
            throw new VendorPricingRuntime.PricingException('C&K did not return a total for the selected quote.');
        }
        Map<String, Object> subtotal = VendorPricingRuntime.asMap(subtotals[0]);
        offer.vendorTotal = total;
        offer.tax = amount(body, 'totalOrderTax');
        offer.shipping = amount(subtotal, 'shippingCostTotal');
        offer.coreShipping = amount(subtotal, 'coreShippingCostTotal');
        Decimal partCost = amount(subtotal, 'partCostTotal');
        if (partCost != null && partCost > 0) {
            offer.comparisonAmount = partCost;
            offer.unitPrice = partCost / offer.quantity;
        }
        return offer;
    }

    public static Map<String, Object> orderAddress(VendorPricingRequestContext context) {
        return new Map<String, Object>{
            'address1' => context.repairShopStreet, 'city' => context.repairShopCity,
            'postalCode' => context.repairShopPostalCode, 'stateCode' => context.repairShopState,
            'countryCode' => VendorPricingRuntime.countryCode(context.repairShopCountry)
        };
    }

    public static String label(String vendor) {
        return vendor == 'TEAL' ? 'Teal' : 'C&K';
    }

    private static String str(Map<String, Object> row, String key) {
        return VendorPricingRuntime.toText(row.get(key));
    }

    private static Decimal amount(Map<String, Object> row, String key) {
        return VendorPricingRuntime.toNumber(row.get(key));
    }
}