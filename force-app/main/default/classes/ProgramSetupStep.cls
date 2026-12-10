/**
 * MIB-100 Program Setup wizard: base class for one wizard step (Matrices, Expression Sets, ...).
 *
 * The runner (ProgramSetupRunner) calls run() once per background job. A step that has more to do
 * returns next(...) and is called again with the next phase and the state it saved, so each job stays
 * within Salesforce's limits and never mixes record changes before callouts:
 * inside one run(), do callouts first, then return the record changes in the Result.
 */
public abstract class ProgramSetupStep {
    public static final String DONE = 'Done';
    public static final String FAILED = 'Failed';
    public static final String MANUAL = 'Manual';
    public static final String SKIPPED = 'Skipped';
    /** Not finished: call again right away with result.nextPhase. */
    public static final String NEXT = 'Next';
    /** Not finished: call again in about a minute (e.g. a row load still running). */
    public static final String RETRY = 'Retry';
    /** Not finished: something in the background (a deploy callback) will continue the run. */
    public static final String WAIT = 'Wait';

    public abstract Result run(Context c);

    /** What a step gets: the setup, its coverage levels, this step, the phase and saved state. */
    public class Context {
        public Program_Setup__c setup;
        public List<Program_Setup_Coverage__c> coverages;
        public Program_Setup_Step__c step;
        public Integer phase;
        public Map<String, Object> state;
    }

    /** What a step returns. */
    public class Result {
        public String status;
        public String message;
        public Integer nextPhase;
        public Map<String, Object> state;
        public List<Object> createdItems = new List<Object>();
        public List<SObject> recordUpdates = new List<SObject>();
    }

    public static Result done(String message) {
        return make(DONE, message);
    }

    public static Result failed(String message) {
        return make(FAILED, message);
    }

    public static Result manual(String instructions) {
        return make(MANUAL, instructions);
    }

    public static Result skipped(String message) {
        return make(SKIPPED, message);
    }

    public static Result next(Integer phase, Map<String, Object> state, String message) {
        Result r = make(NEXT, message);
        r.nextPhase = phase;
        r.state = state;
        return r;
    }

    public static Result retry(Integer phase, Map<String, Object> state, String message) {
        Result r = next(phase, state, message);
        r.status = RETRY;
        return r;
    }

    public static Result waitFor(Map<String, Object> state, String message) {
        Result r = make(WAIT, message);
        r.state = state;
        return r;
    }

    private static Result make(String status, String message) {
        Result r = new Result();
        r.status = status;
        r.message = message;
        return r;
    }

    /** The midnight (org time) the setup takes effect: start of every new version. */
    public static Datetime effectiveStart(Program_Setup__c setup) {
        return ProgramSetupApi.startOfDay(setup.Effective_Date__c);
    }

    /** A valid API name from free text: letters, digits and single underscores, starting with a letter. */
    public static String apiName(String text, Integer maxLength) {
        String n = text.replaceAll('[^A-Za-z0-9]+', '_').replaceAll('^_+', '').replaceAll('_+$', '');
        if (n == '' || !n.substring(0, 1).isAlpha()) {
            n = 'M_' + n;
        }
        n = n.left(maxLength);
        return n.endsWith('_') ? n.removeEnd('_') : n;
    }

    /** What to do by hand for the steps the wizard doesn't automate yet. */
    public static final Map<String, String> HOW_TO = new Map<String, String>{
        'Client' => 'Create the client Account (record type Selling Agency) with its Account Number, then put it in the Client field of this setup.',
        'Coverage_Levels' => 'Clone each source Coverage Level with its new name, then put it in the Coverage Level field of each Program Setup Coverage.',
        'Picklist_Values' => 'Add the new coverage level names to Allocation Code > Coverage Level, and the client to Allocation Code > Payee (Setup > Object Manager > Allocation Code > Fields).',
        'Dealer_Code_Lookup' => 'Add the new dealer program IDs to Dealer_Code_Lookup in a new version starting on the effective date.',
        'State_Set' => 'Clone the state set and add its rows to State_Set_Guide.',
        'Class_Guide' => 'Create or pick the class guide for this program.',
        'Allocations' => 'Clone the source program\'s Allocation Codes for the new client, product and coverage levels, starting on the effective date.',
        'Shared_Tables' => 'Add rows to Product_Coverage_Level_Details, Reinsurance_Company and ROP_Refund_Rules.',
        'Report_Request_Mapping' => 'Add a DecisionMatrixMapping record for each new matrix.',
        'Expression_Sets' => 'Add the new matrices to Rate_Sets, Options_Sets and Surcharge_Sets.',
        'Program_Check' => 'Make a test quote for each coverage level.'
    };
}