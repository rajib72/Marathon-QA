/**
 * @description MIB-150 Stage 3. Moves an old class guide (VIN Class rows that carry the old builder's Rule
 * text and no Class Guide lookup) into a Class Guide with Class Rules, then runs the differences report.
 *
 * Start it from Developer Console > Debug > Open Execute Anonymous Window, one line per guide:
 *     ClassGuideMigration.migrate('MARATHON MBI NEW CLASS GUIDE');
 * The run creates an INACTIVE guide with the old name, one rule per distinct old rule, a "Migration log"
 * file and a "Differences" file on the guide. Nothing changes on VIN Classes: the old rows stay until the
 * guide is activated with Take Over Existing Classes ticked (switch-over, after the report is signed off).
 * To run it again, delete the inactive guide (its rules go with it) and start again.
 *
 * How the old Rule text is read (format written by ClassGuideBuilderController.createRuleFieldData):
 *  - one "[Label] = value, value" line per criterion; values are separated by commas;
 *  - an empty value between commas (or a trailing comma) is the old builder's blank choice: "(blank)";
 *  - "[Makes] = All Makes": one rule per make of that ethnicity in Ethnicity Lookup;
 *  - "[Models] = All Models": Models left blank (all models);
 *  - the second "[Cylinders]" line with "Is Supercharged", "Is Turbocharged", "Normally Aspirated" is Aspiration.
 */
public without sharing class ClassGuideMigration {

    public static final String ALL_MAKES = 'ALL MAKES';
    public static final String ALL_MODELS = 'ALL MODELS';
    public static final String BLANK = '(blank)';

    static final Pattern RULE_LINE = Pattern.compile('^\\s*\\[([^\\]]+)\\]\\s*=(.*)$');

    static final Map<String, String> LABEL_TO_FIELD = new Map<String, String>{
        'ETHNICITY' => 'Ethnicity__c', 'MAKES' => 'Makes__c', 'MODELS' => 'Models__c',
        'BODY STYLE' => 'Body_Styles__c', 'TRIMS' => 'Trims__c', 'ENGINES' => 'Engines__c',
        'CYLINDERS' => 'Cylinders__c', 'ASPIRATION' => 'Aspiration__c', 'FUEL' => 'Fuels__c',
        'DRIVETRAIN' => 'Drives__c', 'TONNAGE' => 'Tonnages__c', 'VIN PREFIX' => 'VIN_Prefixes__c'
    };

    static final Map<String, String> ASPIRATION_VALUES = new Map<String, String>{
        'IS SUPERCHARGED' => 'Supercharged', 'SUPERCHARGED' => 'Supercharged',
        'IS TURBOCHARGED' => 'Turbocharged', 'TURBOCHARGED' => 'Turbocharged',
        'NORMALLY ASPIRATED' => 'Normally Aspirated'
    };

    /** Tests set the makes per ethnicity instead of reading Ethnicity Lookup. Keys in upper case. */
    @TestVisible static Map<String, List<String>> makesOverride;

    public class MigrationException extends Exception {}

    // ------------------------------------------------------------------ start

    /** Starts the migration of one old guide. Returns the job Id. */
    public static Id migrate(String guideName) {
        return migrate(guideName, true);
    }

    public static Id migrate(String guideName, Boolean runDifferences) {
        if (String.isBlank(guideName)) {
            throw new MigrationException('Give the old class guide name, as on VIN Class (Class Guide Name).');
        }
        String name = guideName.trim();
        List<Class_Guide__c> existing = [
            SELECT Id, (SELECT Id FROM Class_Rules__r LIMIT 1) FROM Class_Guide__c WHERE Name = :name LIMIT 1];
        if (!existing.isEmpty() && !existing[0].Class_Rules__r.isEmpty()) {
            throw new MigrationException('Class Guide "' + name + '" already has rules. To migrate again, '
                + 'delete that guide (it must be inactive; its rules go with it) and run this again.');
        }
        if ([SELECT Id FROM VIN_Class__c WHERE Class_Guide_Name__c = :name AND Class_Guide__c = null LIMIT 1].isEmpty()) {
            throw new MigrationException('No old VIN Classes found for "' + name + '". Check the spelling '
                + '(it must match Class Guide Name on VIN Class).');
        }
        return Database.executeBatch(new ClassGuideMigrationBatch(name, runDifferences), ClassGuideMigrationBatch.SCOPE_SIZE);
    }

    // ------------------------------------------------------------------ parse

    public class ParsedRule {
        public Map<String, String> criteria = new Map<String, String>();
        public Boolean allMakes = false;
        public List<String> problems = new List<String>();

        public Boolean isValid() {
            return problems.isEmpty();
        }

        /** Same key = same rule, whatever the spacing or letter case of the old text. */
        public String key() {
            List<String> parts = new List<String>();
            for (String f : ClassificationEngine.RULE_CRITERIA_FIELDS) {
                String v = criteria.get(f);
                parts.add(f + '=' + (v == null ? '' : v.toUpperCase()));
            }
            parts.add('ALLMAKES=' + allMakes);
            return String.join(parts, '|');
        }
    }

    public static ParsedRule parse(String text) {
        ParsedRule p = new ParsedRule();
        if (String.isBlank(text)) {
            p.problems.add('No rule text');
            return p;
        }
        for (String line : text.replace('\r', '').split('\n')) {
            if (String.isBlank(line)) {
                continue;
            }
            Matcher m = RULE_LINE.matcher(line);
            if (!m.matches()) {
                p.problems.add('Unreadable line "' + line.trim().left(80) + '"');
                continue;
            }
            String label = m.group(1).trim().toUpperCase();
            String field = LABEL_TO_FIELD.get(label);
            if (field == null) {
                p.problems.add('Unknown label [' + m.group(1).trim() + ']');
                continue;
            }
            List<String> values = splitOld(m.group(2));
            if (values.isEmpty()) {
                continue;
            }
            if (field == 'Cylinders__c' && isAspiration(values)) {
                field = 'Aspiration__c';
            }
            if (field == 'Aspiration__c') {
                List<String> mapped = new List<String>();
                for (String v : values) {
                    String a = ASPIRATION_VALUES.get(v.toUpperCase());
                    if (a == null) {
                        p.problems.add('Unknown aspiration "' + v + '"');
                    } else {
                        mapped.add(a);
                    }
                }
                values = mapped;
            }
            if (field == 'Makes__c' && values.size() == 1 && values[0].toUpperCase() == ALL_MAKES) {
                p.allMakes = true;
                continue;
            }
            if (field == 'Models__c' && values.size() == 1 && values[0].toUpperCase() == ALL_MODELS) {
                continue;
            }
            List<String> kept = new List<String>();
            Set<String> seen = new Set<String>();
            for (String v : values) {
                String val = v;
                if (val == '') {
                    // A blank choice only exists for the detail criteria; ignore it elsewhere.
                    if (field == 'Ethnicity__c' || field == 'Makes__c' || field == 'Models__c'
                            || field == 'VIN_Prefixes__c' || field == 'Aspiration__c') {
                        continue;
                    }
                    val = BLANK;
                }
                if (!seen.contains(val.toUpperCase())) {
                    seen.add(val.toUpperCase());
                    kept.add(val);
                }
            }
            if (kept.isEmpty()) {
                continue;
            }
            if (p.criteria.containsKey(field)) {
                p.problems.add('[' + m.group(1).trim() + '] appears twice');
                continue;
            }
            p.criteria.put(field, String.join(kept, '; '));
        }
        if (!p.criteria.containsKey('Ethnicity__c')) {
            p.problems.add('No ethnicity');
        }
        if (!p.allMakes && !p.criteria.containsKey('Makes__c')) {
            p.problems.add('No makes');
        }
        return p;
    }

    /** Splits an old value list on commas, keeping empty values (the old blank choice) as ''. */
    @TestVisible
    static List<String> splitOld(String raw) {
        List<String> out = new List<String>();
        if (raw == null || raw.trim() == '') {
            return out;
        }
        for (String part : raw.split(',', -1)) {
            out.add(part.trim());
        }
        return out;
    }

    static Boolean isAspiration(List<String> values) {
        Boolean hasValue = false;
        for (String v : values) {
            if (v == '') {
                continue;
            }
            if (!ASPIRATION_VALUES.containsKey(v.toUpperCase())) {
                return false;
            }
            hasValue = true;
        }
        return hasValue;
    }

    /** Makes for "All Makes": the Ethnicity Lookup makes of the ethnicity, like the old builder's list. */
    public static List<String> makesFor(String ethnicity) {
        List<String> out = new List<String>();
        Set<String> seen = new Set<String>();
        for (String eth : ethnicity.split(';')) {
            String e = eth.trim();
            if (e == '') {
                continue;
            }
            List<String> found = new List<String>();
            if (makesOverride != null) {
                List<String> o = makesOverride.get(e.toUpperCase());
                if (o != null) {
                    found.addAll(o);
                }
            } else {
                for (Ethnicity_Lookup__mdt m : [SELECT Label FROM Ethnicity_Lookup__mdt WHERE Ethnicity__c = :e ORDER BY Label]) {
                    found.add(m.Label);
                }
            }
            for (String mk : found) {
                if (mk != null && mk.trim() != '' && mk.trim().toUpperCase() != ALL_MAKES && !seen.contains(mk.trim().toUpperCase())) {
                    seen.add(mk.trim().toUpperCase());
                    out.add(mk.trim());
                }
            }
        }
        return out;
    }

    // ------------------------------------------------------------------ files

    public static String csvCell(Object value) {
        String s = value == null ? '' : String.valueOf(value);
        if (s.contains('"') || s.contains(',') || s.contains('\n') || s.contains('\r')) {
            s = '"' + s.replace('"', '""') + '"';
        }
        return s;
    }

    public static String csvLine(List<Object> cells) {
        List<String> out = new List<String>();
        for (Object c : cells) {
            out.add(csvCell(c));
        }
        return String.join(out, ',') + '\n';
    }

    /** Saves a CSV file on the guide (Files related list). */
    public static Id saveFile(Id guideId, String title, String description, String csv) {
        ContentVersion cv = new ContentVersion(
            Title = title.left(255), PathOnClient = title.left(200) + '.csv', VersionData = Blob.valueOf(csv),
            Description = description == null ? null : description.left(1000), FirstPublishLocationId = guideId);
        insert cv;
        return cv.Id;
    }

    public static String stamp() {
        return System.now().format('yyyy-MM-dd HH:mm');
    }
}