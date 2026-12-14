/** Normalized part quote with a signed token for server-side confirmation and save. */
public class VendorPricingOffer {
    public String quoteToken;
    // Earlier order components can still reference these fields in upgraded orgs.
    public Id selectionId;
    public String inputFingerprint;
    public String vendor;
    public String vendorLabel;
    public String quoteNumber;
    public String quoteId;
    public String catalog;
    public String description;
    public String quotedPartNumber;
    public String availability;
    public String shippingType;
    public String deliveryDate;
    public String deliveryCutoff;
    public String matchDetails;
    public Decimal quantity;
    public Decimal unitPrice;
    public Decimal comparisonAmount;
    public Decimal vendorTotal;
    public Decimal shipping;
    public Decimal coreValue;
    public Decimal coreShipping;
    public Decimal tax;
    public Decimal listPrice;
    public Integer warrantyId;
    public String warrantyLabel;
    public Datetime expiresAt;
    public String brand;
    public String partType;
    public Decimal aftermarketListPrice;
    public List<Warranty> warranties = new List<Warranty>();
    public List<Note> notes = new List<Note>();

    public class Warranty {
        public Integer id;
        public String label;
        public String description;
        public Decimal price;
    }

    public class Note {
        public String label;
        public String message;
    }
}