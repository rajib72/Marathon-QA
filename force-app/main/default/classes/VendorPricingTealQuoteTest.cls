@IsTest
private class VendorPricingTealQuoteTest {
    @IsTest
    static void acceptsTealSuccessMessageWithPricedQuotes() {
        VendorPricingHttpTransport.Response response = payload(new Map<String, Object>{
            'partsFound' => new List<Object>{new Map<String, Object>{
                'quoteId' => '1',
                'quoteNo' => 'QA-TEAL-QUOTE',
                'customerPrice' => '100.00',
                'totalPrice' => '303.50',
                'shippingType' => 'Ground Freight',
                'warranty' => new Map<String, Object>{
                    'warrantyId' => 2,
                    'warrantyDescription' => '12/12 Parts Warranty, No Labor Warranty'
                }
            }},
            'errorMessage' => ' Success '
        });

        Map<String, Object> body = VendorPricingRuntime.requireTealQuoteJson(response);
        List<VendorPricingOffer> offers = VendorPricingPartOffers.parseOffers(
            'TEAL', VendorPricingRuntime.asList(body.get('partsFound')), 2
        );

        System.assertEquals(1, offers.size());
        System.assertEquals('QA-TEAL-QUOTE', offers[0].quoteNumber);
        System.assertEquals(Decimal.valueOf('200.00'), offers[0].comparisonAmount);
        System.assertEquals(Decimal.valueOf('303.50'), offers[0].vendorTotal);
        System.assertEquals('Ground Freight', offers[0].shippingType);
        System.assertEquals(1, offers[0].warranties.size());
    }

    @IsTest
    static void keepsPricedTealRowsWithAQuantityAvailabilityWarning() {
        VendorPricingPartOffers.Result result = new VendorPricingPartOffers.Result();
        VendorPricingPartOffers.appendQuoteResponse(result, 'TEAL', payload(new Map<String, Object>{
            'partsFound' => new List<Object>{
                new Map<String, Object>{
                    'quoteNo' => 'TEST-TEAL-TRANSMISSION',
                    'description' => 'Automatic Transmission Assembly',
                    'quotedPartNumber' => '20219-25530R',
                    'customerPrice' => '2000.00',
                    'totalPrice' => '3240.65'
                },
                new Map<String, Object>{'quotedPartNumber' => '20219-30510S'},
                new Map<String, Object>{'totalPrice' => '0.00'}
            },
            'errorMessage' => 'Quantity not available for this OEM Number LV6Z-7000-ARM (partnumber - 20219-30510S)'
        }), 1);

        System.assertEquals(1, result.offers.size());
        System.assertEquals('TEST-TEAL-TRANSMISSION', result.offers[0].quoteNumber);
        System.assertEquals(Decimal.valueOf('3240.65'), result.offers[0].vendorTotal);
        System.assertEquals(
            new List<String>{'Some matching Teal parts are unavailable in the requested quantity.'}, result.issues
        );
    }

    @IsTest
    static void rejectsUnpricedAvailabilityRowsAndOtherErrorsWithPricedRows() {
        assertTealRejected(payload(new Map<String, Object>{
            'partsFound' => new List<Object>{new Map<String, Object>{'totalPrice' => 'unavailable'}},
            'errorMessage' => 'Quantity not available for this OEM Number TEST'
        }), 'Teal returned a vendor error.');

        Map<String, Object> failed = new Map<String, Object>{
            'partsFound' => new List<Object>{new Map<String, Object>{'totalPrice' => '3240.65'}},
            'errorMessage' => 'Invalid PartDescription'
        };
        assertTealRejected(payload(failed), 'Teal returned a vendor error.');
        failed.put('errorMessage', 'Quantity not available for this OEM Number TEST');
        failed.put('succeeded', false);
        assertTealRejected(payload(failed), 'Teal returned a vendor error.');
    }

    @IsTest
    static void rejectsTealErrorsAndSuccessMessagesWithoutQuotes() {
        assertTealRejected(payload(new Map<String, Object>{
            'partsFound' => new List<Object>(), 'errorMessage' => 'Quantity not available'
        }), 'Teal returned a vendor error.');
        assertTealRejected(payload(new Map<String, Object>{
            'partsFound' => new List<Object>(), 'errorMessage' => 'success'
        }), 'Teal returned a vendor error.');
        assertTealRejected(payload(new Map<String, Object>{
            'partsFound' => new List<Object>{new Map<String, Object>{'quoteId' => '1'}},
            'errorMessage' => 'success', 'succeeded' => false
        }), 'Teal returned a vendor error.');
    }

    @IsTest
    static void retainsHttpAndGenericResponseFailureChecks() {
        VendorPricingHttpTransport.Response response = payload(new Map<String, Object>{
            'partsFound' => new List<Object>{new Map<String, Object>{'quoteId' => '1'}},
            'errorMessage' => 'success'
        });
        try {
            VendorPricingRuntime.requireJson(response, 'C&K');
            System.assert(false, 'Expected a vendor error for the generic response.');
        } catch (VendorPricingRuntime.PricingException error) {
            System.assertEquals('C&K returned a vendor error.', error.getMessage());
        }

        response.success = false;
        response.code = 'HTTP_VENDOR_ERROR';
        assertTealRejected(response, 'Teal failed (HTTP_VENDOR_ERROR).');
    }

    @IsTest
    static void usesUnscopedDefaultsForOemPreferences() {
        List<Vendor_Value_Mapping__mdt> values = new List<Vendor_Value_Mapping__mdt>{
            new Vendor_Value_Mapping__mdt(
                Mapping_Group__c = 'SHIPPING_TYPE', Internal_Value__c = 'All', Vendor_Value__c = 'All'
            ),
            new Vendor_Value_Mapping__mdt(
                Mapping_Group__c = 'WARRANTY_TYPE', Internal_Value__c = 'All', Vendor_Value__c = 'All'
            ),
            new Vendor_Value_Mapping__mdt(
                Mapping_Group__c = 'SHIPPING_TYPE', Internal_Value__c = 'LTL',
                Vendor_Value__c = 'LTL Freight', Context_Code__c = 'POWERTRAIN'
            )
        };

        for (String groupName : new List<String>{'SHIPPING_TYPE', 'WARRANTY_TYPE'}) {
            List<VendorPricingPartOffers.PreferenceChoice> choices =
                VendorPricingPartOffers.preferenceChoices(values, groupName, null);
            System.assertEquals(1, choices.size());
            System.assertEquals('All', choices[0].label);
            System.assertEquals(new List<String>{'All'}, VendorPricingPartOffers.withBroadDefault(null, choices));
        }
        System.assertEquals(2, VendorPricingPartOffers.preferenceChoices(values, 'SHIPPING_TYPE', 'POWERTRAIN').size());
    }

    @IsTest
    static void reportsVinTermMissWithoutEchoingVehicleData() {
        String message = 'No result found for this VIN + Partdescription - MASKED_TEST_VIN Engine Oil Pump';
        VendorPricingHttpTransport.Response response = emptyQuote(message);
        // A recognized empty response should decode without a PricingException.
        Map<String, Object> decoded = VendorPricingRuntime.requireTealQuoteJson(response);
        System.assertEquals(0, VendorPricingRuntime.asList(decoded.get('partsFound')).size());
        assertNotice(response, 'No match for this VIN and part description. Try a verified OEM part number.');
    }

    @IsTest
    static void distinguishesOemMissAndUnavailableQuantity() {
        assertNotice(emptyQuote('No result found for this OEM Part number - QA123'),
            'No match for this OEM part number. Verify the number for this vehicle.');
        assertNotice(emptyQuote(' Quantity not available for this OEM Number QA123 (partnumber - TEST)'),
            'The requested quantity is unavailable for this OEM part number.');
        assertNotice(emptyQuote('  NO RESULT  FOUND FOR THIS VIN + Partdescription - TEST pump   '),
            'No match for this VIN and part description. Try a verified OEM part number.');
    }

    @IsTest
    static void rejectsUnknownMessagesFailuresAndMalformedCollections() {
        String text = 'No result found for this VIN + Partdescription - TEST pump';
        String genericError = 'Teal returned a vendor error.';
        assertTealRejected(emptyQuote('Unknown supplier error'), genericError);
        assertTealRejected(payload(new Map<String, Object>{'errorMessage' => text}), genericError);
        for (Object invalid : new List<Object>{null, '[]', new Map<String, Object>(),
            new List<Object>{new Map<String, Object>{'quoteNo' => 'QA'}}}) {
            assertTealRejected(payload(new Map<String, Object>{
                'partsFound' => invalid, 'errorMessage' => text
            }), genericError);
        }
        assertTealRejected(payload(new Map<String, Object>{
            'partsFound' => new List<Object>(), 'errorMessage' => text, 'succeeded' => false
        }), genericError);
        assertTealRejected(payload(new Map<String, Object>{
            'partsFound' => new List<Object>(), 'errorMessage' => text, 'error' => 'invalid'
        }), genericError);
        VendorPricingHttpTransport.Response bad = emptyQuote(text);
        bad.success = false;
        bad.statusCode = 400;
        bad.code = 'HTTP_REQUEST_REJECTED';
        assertTealRejected(bad, 'Teal failed (HTTP_REQUEST_REJECTED).');
        bad = emptyQuote(text);
        bad.body = '{';
        assertTealRejected(bad, 'Teal returned invalid JSON.');
    }

    @IsTest
    static void keepsPricedOffersAndOtherVendorBehavior() {
        VendorPricingPartOffers.Result result = new VendorPricingPartOffers.Result();
        VendorPricingPartOffers.appendQuoteResponse(result, 'TEAL', payload(new Map<String, Object>{
            'partsFound' => new List<Object>{new Map<String, Object>{
                'quoteNo' => 'TEST-04', 'quoteId' => '1', 'customerPrice' => '100.00', 'totalPrice' => '337.75'
            }}, 'errorMessage' => 'success'
        }), 2);
        System.assertEquals(1, result.offers.size());
        System.assertEquals(0, result.issues.size());
        System.assertEquals(Decimal.valueOf('200'), result.offers[0].comparisonAmount);
        System.assertEquals(Decimal.valueOf('337.75'), result.offers[0].vendorTotal);
        VendorPricingPartOffers.appendQuoteResponse(result, 'TEAL',
            emptyQuote('No result found for this OEM Part number - TEST'), 1);
        System.assertEquals(1, result.offers.size());
        System.assertEquals(1, result.issues.size());
        VendorPricingPartOffers.Result ck = new VendorPricingPartOffers.Result();
        VendorPricingPartOffers.appendQuoteResponse(ck, 'CK',
            emptyQuote('No result found for this OEM Part number - TEST'), 1);
        System.assertEquals(new List<String>{'C&K returned a vendor error.'}, ck.issues);
        VendorPricingPartOffers.appendQuoteResponse(ck, 'CK', payload(new Map<String, Object>{
            'partsFound' => new List<Object>{new Map<String, Object>{
                'quoteId' => 'TEST-CK', 'customerPrice' => '1458.00', 'partCatalog' => 'UsedPowertrain'
            }}
        }), 1);
        System.assertEquals(1, ck.offers.size());
        System.assertEquals(null, ck.offers[0].vendorTotal);
    }

    private static VendorPricingHttpTransport.Response emptyQuote(String message) {
        return payload(new Map<String, Object>{'partsFound' => new List<Object>(), 'errorMessage' => message});
    }

    private static void assertNotice(VendorPricingHttpTransport.Response response, String expected) {
        VendorPricingPartOffers.Result result = new VendorPricingPartOffers.Result();
        VendorPricingPartOffers.appendQuoteResponse(result, 'TEAL', response, 1);
        System.assertEquals(0, result.offers.size());
        System.assertEquals(new List<String>{expected}, result.issues);
        System.assertEquals(false, result.issues[0].contains('MASKED_TEST_VIN'));
    }

    private static VendorPricingHttpTransport.Response payload(Map<String, Object> data) {
        VendorPricingHttpTransport.Response response = new VendorPricingHttpTransport.Response();
        response.success = true;
        response.statusCode = 200;
        response.body = JSON.serialize(data);
        return response;
    }

    private static void assertTealRejected(VendorPricingHttpTransport.Response response, String message) {
        try {
            VendorPricingRuntime.requireTealQuoteJson(response);
            System.assert(false, 'Expected an unsuccessful Teal quote response.');
        } catch (VendorPricingRuntime.PricingException error) {
            System.assertEquals(message, error.getMessage());
        }
    }
}