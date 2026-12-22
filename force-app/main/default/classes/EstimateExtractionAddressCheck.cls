/*******************************************************************************************
* @File Name          : EstimateExtractionAddressCheck.cls
* @Description        : Fuzzy comparison of two postal addresses, used by estimate reading on
*                       home warranty Claims (MIB-94):
*                       - customer address on the estimate vs the contract holder's address
*                       - job site address on the estimate vs the contract's Residence Address
*                       Works on normalized parts (house number, street name without suffix or
*                       direction, unit ignored, ZIP5, city, state code), so "123 North Main
*                       Street Apt 4" matches "123 N Main St #4".
*                       Nothing is stored: callers keep only the outcome and which parts differ.
* Change History:
* DATE         AUTHOR                      Change Description
* ----------   --------------------        ---------------------------------------------
* 2026-12-15   (developer)                 MIB-94 Home warranty address check, initial version
******************************************************************************************/
public with sharing class EstimateExtractionAddressCheck {

    public enum Outcome { MATCHED, MISMATCHED, MISSING_ON_ESTIMATE, MISSING_ON_CONTRACT, INCOMPLETE }

    public static final String DIFF_NUMBER = 'house number';
    public static final String DIFF_STREET = 'street';
    public static final String DIFF_LOCATION = 'city/ZIP';

    public class Address {
        public String street;
        public String unit;
        public String city;
        public String state;
        public String postalCode;

        public Address() {}

        public Address(String street, String unit, String city, String state, String postalCode) {
            this.street = street;
            this.unit = unit;
            this.city = city;
            this.state = state;
            this.postalCode = postalCode;
        }

        public Boolean isBlank() {
            return String.isBlank(street) && String.isBlank(city) && String.isBlank(state) && String.isBlank(postalCode);
        }
    }

    public class Comparison {
        public Outcome outcome;
        public List<String> differences = new List<String>();
    }

    /** Builds an Address from Claude's tool answer ({street, unit, city, state, postal_code}); null if absent. */
    public static Address fromToolInput(Object value) {
        if (!(value instanceof Map<String, Object>)) {
            return null;
        }
        Map<String, Object> m = (Map<String, Object>) value;
        Address a = new Address(text(m.get('street')), text(m.get('unit')), text(m.get('city')),
                                text(m.get('state')), text(m.get('postal_code')));
        return a.isBlank() ? null : a;
    }

    public static Comparison compare(Address onEstimate, Address onContract) {
        Comparison result = new Comparison();
        if (onEstimate == null || onEstimate.isBlank()) {
            result.outcome = Outcome.MISSING_ON_ESTIMATE;
            return result;
        }
        if (onContract == null || onContract.isBlank()) {
            result.outcome = Outcome.MISSING_ON_CONTRACT;
            return result;
        }
        StreetParts e = parseStreet(onEstimate.street);
        StreetParts k = parseStreet(onContract.street);
        if (String.isBlank(e.name) || String.isBlank(k.name)) {
            result.outcome = Outcome.INCOMPLETE;
            return result;
        }

        if (String.isNotBlank(e.houseNumber) && String.isNotBlank(k.houseNumber) && e.houseNumber != k.houseNumber) {
            result.differences.add(DIFF_NUMBER);
        }
        if (!similar(e.name, k.name)) {
            result.differences.add(DIFF_STREET);
        }
        if (!sameLocation(onEstimate, onContract)) {
            result.differences.add(DIFF_LOCATION);
        }
        result.outcome = result.differences.isEmpty() ? Outcome.MATCHED : Outcome.MISMATCHED;
        return result;
    }

    // =========================================================
    // NORMALIZING
    // =========================================================

    public class StreetParts {
        public String houseNumber;
        public String name;   // street name without suffix, direction or unit, spaces removed
    }

    private static final Set<String> UNIT_WORDS = new Set<String>{
        'APT', 'APARTMENT', 'UNIT', 'STE', 'SUITE', '#', 'BLDG', 'BUILDING', 'LOT', 'SPC', 'SPACE', 'FL', 'FLOOR', 'RM', 'ROOM', 'TRLR'
    };

    private static final Set<String> DIRECTIONS = new Set<String>{
        'N', 'S', 'E', 'W', 'NE', 'NW', 'SE', 'SW',
        'NORTH', 'SOUTH', 'EAST', 'WEST', 'NORTHEAST', 'NORTHWEST', 'SOUTHEAST', 'SOUTHWEST'
    };

    private static final Set<String> SUFFIXES = new Set<String>{
        'ST', 'STREET', 'AVE', 'AV', 'AVENUE', 'RD', 'ROAD', 'DR', 'DRIVE', 'BLVD', 'BOULEVARD', 'LN', 'LANE',
        'CT', 'COURT', 'CIR', 'CIRCLE', 'PL', 'PLACE', 'TER', 'TERRACE', 'PKWY', 'PARKWAY', 'HWY', 'HIGHWAY',
        'TRL', 'TRAIL', 'WAY', 'PIKE', 'LOOP', 'SQ', 'SQUARE', 'XING', 'CROSSING', 'PT', 'POINT', 'RUN', 'PATH',
        'ALY', 'ALLEY', 'CV', 'COVE', 'EXPY', 'EXPRESSWAY', 'FWY', 'FREEWAY', 'TPKE', 'TURNPIKE'
    };

    @TestVisible
    private static StreetParts parseStreet(String street) {
        StreetParts p = new StreetParts();
        if (String.isBlank(street)) {
            return p;
        }
        String s = street.toUpperCase().replace('#', ' # ').replaceAll('[^A-Z0-9# ]', ' ').normalizeSpace();
        List<String> kept = new List<String>();
        for (String token : s.split(' ')) {
            if (UNIT_WORDS.contains(token)) {
                break; // the rest is the unit, which is not compared
            }
            if (p.houseNumber == null && kept.isEmpty() && token.left(1).isNumeric()) {
                p.houseNumber = token.replaceAll('[^0-9]', '');
                continue;
            }
            if (DIRECTIONS.contains(token) || SUFFIXES.contains(token)) {
                continue;
            }
            kept.add(token);
        }
        // "123 North St": everything was a direction or suffix, so keep the plain words
        if (kept.isEmpty()) {
            for (String token : s.split(' ')) {
                if (UNIT_WORDS.contains(token)) {
                    break;
                }
                if (!token.left(1).isNumeric()) {
                    kept.add(token);
                }
            }
        }
        p.name = String.join(kept, '');
        return p;
    }

    /** Small typos are allowed: 1 letter on short names, about 1 in 5 on longer ones. */
    @TestVisible
    private static Boolean similar(String a, String b) {
        if (a == b) {
            return true;
        }
        Integer allowed = Math.max(1, Math.min(a.length(), b.length()) / 5);
        return a.getLevenshteinDistance(b) <= allowed;
    }

    private static Boolean sameLocation(Address a, Address b) {
        String zipA = zip5(a.postalCode);
        String zipB = zip5(b.postalCode);
        String cityA = cityKey(a.city);
        String cityB = cityKey(b.city);
        String stateA = stateCode(a.state);
        String stateB = stateCode(b.state);
        Boolean citiesComparable = String.isNotBlank(cityA) && String.isNotBlank(cityB);
        Boolean cityOk = citiesComparable && similar(cityA, cityB);
        Boolean stateOk = String.isBlank(stateA) || String.isBlank(stateB) || stateA == stateB;

        if (String.isNotBlank(zipA) && String.isNotBlank(zipB)) {
            // A mistyped ZIP is forgiven when city and state agree
            return zipA == zipB || (cityOk && stateOk);
        }
        if (citiesComparable) {
            return cityOk && stateOk;
        }
        return stateOk;
    }

    @TestVisible
    private static String zip5(String postalCode) {
        if (String.isBlank(postalCode)) {
            return null;
        }
        String digits = postalCode.replaceAll('[^0-9]', '');
        return digits.length() >= 5 ? digits.left(5) : null;
    }

    private static String cityKey(String city) {
        if (String.isBlank(city)) {
            return null;
        }
        String c = ' ' + city.toUpperCase().replaceAll('[^A-Z ]', ' ').normalizeSpace() + ' ';
        c = c.replace(' SAINT ', ' ST ').replace(' FORT ', ' FT ').replace(' MOUNT ', ' MT ');
        return c.replace(' ', '');
    }

    private static final Map<String, String> STATE_NAMES = new Map<String, String>{
        'ALABAMA' => 'AL', 'ALASKA' => 'AK', 'ARIZONA' => 'AZ', 'ARKANSAS' => 'AR', 'CALIFORNIA' => 'CA',
        'COLORADO' => 'CO', 'CONNECTICUT' => 'CT', 'DELAWARE' => 'DE', 'DISTRICTOFCOLUMBIA' => 'DC',
        'FLORIDA' => 'FL', 'GEORGIA' => 'GA', 'HAWAII' => 'HI', 'IDAHO' => 'ID', 'ILLINOIS' => 'IL',
        'INDIANA' => 'IN', 'IOWA' => 'IA', 'KANSAS' => 'KS', 'KENTUCKY' => 'KY', 'LOUISIANA' => 'LA',
        'MAINE' => 'ME', 'MARYLAND' => 'MD', 'MASSACHUSETTS' => 'MA', 'MICHIGAN' => 'MI', 'MINNESOTA' => 'MN',
        'MISSISSIPPI' => 'MS', 'MISSOURI' => 'MO', 'MONTANA' => 'MT', 'NEBRASKA' => 'NE', 'NEVADA' => 'NV',
        'NEWHAMPSHIRE' => 'NH', 'NEWJERSEY' => 'NJ', 'NEWMEXICO' => 'NM', 'NEWYORK' => 'NY',
        'NORTHCAROLINA' => 'NC', 'NORTHDAKOTA' => 'ND', 'OHIO' => 'OH', 'OKLAHOMA' => 'OK', 'OREGON' => 'OR',
        'PENNSYLVANIA' => 'PA', 'RHODEISLAND' => 'RI', 'SOUTHCAROLINA' => 'SC', 'SOUTHDAKOTA' => 'SD',
        'TENNESSEE' => 'TN', 'TEXAS' => 'TX', 'UTAH' => 'UT', 'VERMONT' => 'VT', 'VIRGINIA' => 'VA',
        'WASHINGTON' => 'WA', 'WESTVIRGINIA' => 'WV', 'WISCONSIN' => 'WI', 'WYOMING' => 'WY', 'PUERTORICO' => 'PR'
    };

    @TestVisible
    private static String stateCode(String state) {
        if (String.isBlank(state)) {
            return null;
        }
        String s = state.toUpperCase().replaceAll('[^A-Z]', '');
        if (s.length() == 2) {
            return s;
        }
        return STATE_NAMES.containsKey(s) ? STATE_NAMES.get(s) : s;
    }

    private static String text(Object value) {
        return value == null ? null : String.valueOf(value).trim();
    }
}