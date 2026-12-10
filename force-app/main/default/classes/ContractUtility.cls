/**
 * @author Saurabh Rawat
 * @dateModified 2024-05-06
 * @description Utility class for handling operations related to contract.
 */
public class ContractUtility {
    
    /** Finds Contracts based on a list of policy numbers and return a map of policy number to Contract Ids.
     *  @param policyNumbers List of policy numbers to search for.
     *  @return Map containing the map of policy numbers to Contract Ids.
     */
    
    
    public static Map<String,InsurancePolicy> findContractsfromNumber(Set<String> policyNumbers){
        Map<String,InsurancePolicy> contractNameMap = new Map<String,InsurancePolicy> ();
        
        if(policyNumbers != null && policyNumbers.size()>0){
            // Query contracts where their Name matches any of the policy numbers. 
            List<InsurancePolicy> matchingContracts = [SELECT Id, Name,DLRS_Total_Funded_Amount_from_Funding__c,Net_Dealer_Cost__c FROM InsurancePolicy WHERE Name IN: policyNumbers];
            
            for(InsurancePolicy contract: matchingContracts){
                // Populate the map with Name as key and contract id as value.
                contractNameMap.put(contract.Name, contract);
            }
        }
        // return the map containing the mapping from policy numbers to contract Ids.
        return contractNameMap;
    }
    
    @TestVisible
    private static Boolean forceDbFallbackInTest = false;

    @TestVisible
    private static List<CalculationMatrixRow> testDbRowsOverride;

    /**
     * generic methods that queries DM rows
     */
    public static String fetchLookupTableRows(String lookupTableId, String lookupTableVersionId) {
        if (Test.isRunningTest() && forceDbFallbackInTest) {
            return buildLookupRowsJsonFromDb(lookupTableVersionId);
        }

        Http http = new Http();
        HttpRequest request = new HttpRequest();
        
        // Set HTTP method (e.g., POST or GET based on service mehtod)
        request.setMethod('GET');
        
        request.setHeader('Content-Type', 'application/json');
        request.setHeader('Authorization', 'Bearer ' + UserInfo.getSessionId());
        
        // Set the endpoint URL for the decision matrix service
        String domainURL = URL.getOrgDomainUrl().toExternalForm();
        request.setEndpoint(domainURL + '/services/data/v62.0/connect/omnistudio/decision-matrices/' + lookupTableId + '/versions/' + lookupTableVersionId + '/rows');
        
        // Send the HTTP request and get the response
        HttpResponse response = http.send(request);
        if (!Test.isRunningTest() && (response.getStatusCode() < 200 || response.getStatusCode() >= 300)) {
            // Lightning/LWC @AuraEnabled sessions are not REST-API enabled (401 INVALID_SESSION_ID);
            // fall back to querying CalculationMatrixRow directly so UI callers work seamlessly.
            return buildLookupRowsJsonFromDb(lookupTableVersionId);
        }
        return response.getBody();
    }

    @TestVisible
    private static String buildLookupRowsJsonFromDb(String lookupTableVersionId) {
        List<Map<String, Object>> rows = new List<Map<String, Object>>();
        if (String.isNotBlank(lookupTableVersionId)) {
            List<CalculationMatrixRow> matrixRows =
                (Test.isRunningTest() && testDbRowsOverride != null)
                ? testDbRowsOverride
                : [
                    SELECT Id, Name, InputData, OutputData
                    FROM CalculationMatrixRow
                    WHERE CalculationMatrixVersionId = :lookupTableVersionId
                ];
            for (CalculationMatrixRow rowRec : matrixRows) {
                Map<String, Object> mergedRowData = new Map<String, Object>();
                if (String.isNotBlank(rowRec.InputData)) {
                    Object parsedIn = JSON.deserializeUntyped(rowRec.InputData);
                    if (parsedIn instanceof Map<String, Object>) {
                        mergedRowData.putAll((Map<String, Object>) parsedIn);
                    }
                }
                if (String.isNotBlank(rowRec.OutputData)) {
                    Object parsedOut = JSON.deserializeUntyped(rowRec.OutputData);
                    if (parsedOut instanceof Map<String, Object>) {
                        mergedRowData.putAll((Map<String, Object>) parsedOut);
                    }
                }
                rows.add(new Map<String, Object>{
                    'id' => rowRec.Id,
                    'name' => rowRec.Name,
                    'rowData' => mergedRowData
                });
            }
        }
        return JSON.serialize(new Map<String, Object>{
            'message' => null,
            'rows' => rows
        });
    }
    
    
    /**
     * Calculates the refund amount for each contract in the list based on the total premium amount.
     * @param contractRefundInfo List of RefundRequest containing the contract information.
     * @return List of RefundRequest with updated refund amounts.
     */
@InvocableMethod(label='Calculate Refund Amount')
  public static List<RefundRequest> calculateRefundAmount(List<RefundRequest> contractRefundInfo) {
      for(RefundRequest contract : contractRefundInfo){
          contract.RefundAmount = (contract.TotalPremiumAmount!=null?contract.TotalPremiumAmount:0) *  0.5;
      }  
    return contractRefundInfo;
}
    /**
     * Inner class representing a request for a refund on a contract.
     */
    
   public class RefundRequest {
    @InvocableVariable(required=true)
     public String contractId;
    @InvocableVariable 
     public Double TotalPremiumAmount;
    @InvocableVariable
     public Double RefundAmount;
   }
}