@RestResource(urlMapping='/customer-webhook/v1')
global with sharing class CustomerWebhookAPI {

    global class WebhookData {
        public String requestId;
        public String eventType;
    }

    global class APIResponse {
        public Boolean success;
        public String message;
        public String requestId;
    }

    @HttpPost
    global static APIResponse receiveData() {

        APIResponse response = new APIResponse();

        try {

            // Step 1: Receive JSON from external application
            RestRequest req = RestContext.request;

            if (req == null || req.requestBody == null ||
                req.requestBody.size() == 0) {

                RestContext.response.statusCode = 400;
                response.success = false;
                response.message = 'Request body is required';
                return response;
            }

            String jsonBody = req.requestBody.toString();

            // Step 2: Deserialize received JSON
            WebhookData data =
                (WebhookData) JSON.deserialize(
                    jsonBody,
                    WebhookData.class
                );

            // Step 3: Validate request
            if (data == null ||
                String.isBlank(data.requestId)) {

                RestContext.response.statusCode = 400;
                response.success = false;
                response.message = 'Request ID is required';
                return response;
            }

            // Step 4: Log successful receipt
            System.debug(
                LoggingLevel.INFO,
                'Webhook request received. Request ID: '
                + data.requestId
            );

            // Step 5: Return success response
            response.success = true;
            response.message =
                'Webhook request received successfully';
            response.requestId = data.requestId;

            RestContext.response.statusCode = 200;

        } catch (Exception ex) {

            System.debug(
                LoggingLevel.ERROR,
                'Webhook Error: ' + ex.getMessage()
            );

            RestContext.response.statusCode = 400;
            response.success = false;
            response.message = 'Invalid webhook request';
        }

        return response;
    }
}