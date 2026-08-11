/**
 * DigitalOcean Batch Inference helpers for the product-feedback demo.
 * Callouts use Named Credential DigitalOcean_Inference (Bearer via External Credential).
 * Presigned Spaces PUT/GET use Remote Site Settings for the account Spaces hosts.
 */
public with sharing class DigitalOceanBatchService {
    public static final String NAMED_CREDENTIAL = 'DigitalOcean_Inference';
    public static final String PROVIDER = 'openai';
    public static final String ENDPOINT = '/v1/chat/completions';
    public static final String MODEL = 'gpt-4o-mini';
    public static final String COMPLETION_WINDOW = '24h';

    private static final String SYSTEM_PROMPT =
        'You are an operations analyst for a product company. Given one product and its recent customer feedback, ' +
        'respond with ONLY valid JSON (no markdown) matching this schema:\n' +
        '{\n' +
        '  "product_external_id": string,\n' +
        '  "product_code": string,\n' +
        '  "summary": string,\n' +
        '  "themes": [string],\n' +
        '  "tasks": [\n' +
        '    {\n' +
        '      "Subject": string,\n' +
        '      "Description": string,\n' +
        '      "Priority": "High" | "Normal" | "Low",\n' +
        '      "ActivityDate": string (YYYY-MM-DD),\n' +
        '      "OwnerRole": "Product Owner" | "Warehouse Manager",\n' +
        '      "WhatExternalId": string\n' +
        '    }\n' +
        '  ]\n' +
        '}\n' +
        'Create 1–3 actionable Task records. Route quality/docs/firmware issues to Product Owner; ' +
        'logistics, packing, dock, calibration-on-floor, and throughput issues to Warehouse Manager. ' +
        'Use WhatExternalId = the product external id.';

    public class SubmitResult {
        public String fileId;
        public String batchId;
        public String requestId;
        public String status;
        public Integer productCount;
        public Integer feedbackCount;
    }

    public class PollResult {
        public String batchId;
        public String status;
        public Boolean resultAvailable;
        public String errorMessage;
        public Integer completed;
        public Integer failed;
        public Integer total;
    }

    public class ApplyResult {
        public String batchId;
        public Integer productsUpdated;
        public Integer tasksCreated;
        public Integer feedbackMarkedProcessed;
    }

    /**
     * Build JSONL from unprocessed Customer_Feedback__c, upload, and create a batch job.
     * Stamps Batch_Job_Id__c / Batch_Status__c on the included Product2 rows.
     */
    public static SubmitResult submitFeedbackBatch() {
        List<Product2> products = [
            SELECT Id, Name, ProductCode, Description, External_Id__c,
                (SELECT Id, External_Id__c, Customer_Name__c, Channel__c, Rating__c,
                        Submitted_At__c, Feedback__c
                 FROM Customer_Feedback__r
                 WHERE Processed__c = FALSE
                 ORDER BY Submitted_At__c ASC NULLS LAST)
            FROM Product2
            WHERE External_Id__c LIKE 'prod-%'
            ORDER BY ProductCode
        ];

        List<String> lines = new List<String>();
        List<Product2> productsInBatch = new List<Product2>();
        Integer feedbackCount = 0;

        for (Product2 product : products) {
            if (product.Customer_Feedback__r == null || product.Customer_Feedback__r.isEmpty()) {
                continue;
            }
            if (String.isBlank(product.External_Id__c)) {
                continue;
            }
            lines.add(buildJsonlLine(product));
            productsInBatch.add(product);
            feedbackCount += product.Customer_Feedback__r.size();
        }

        if (lines.isEmpty()) {
            throw new DigitalOceanBatchException('No unprocessed Customer_Feedback__c found for demo products.');
        }

        String jsonl = String.join(lines, '\n') + '\n';
        String fileName = 'sf-product-feedback-' + Datetime.now().formatGmt('yyyyMMdd-HHmmss') + '.jsonl';

        Map<String, Object> intent = createFileIntent(fileName);
        String fileId = (String) intent.get('file_id');
        String uploadUrl = (String) intent.get('upload_url');
        if (String.isBlank(fileId) || String.isBlank(uploadUrl)) {
            throw new DigitalOceanBatchException('File intent missing file_id/upload_url: ' + JSON.serialize(intent));
        }

        putPresigned(uploadUrl, jsonl);

        String requestId = UUID.randomUUID().toString();
        Map<String, Object> batch = createBatch(fileId, requestId);
        String batchId = (String) batch.get('batch_id');
        String status = (String) batch.get('status');
        if (String.isBlank(batchId)) {
            throw new DigitalOceanBatchException('Create batch missing batch_id: ' + JSON.serialize(batch));
        }

        for (Product2 product : productsInBatch) {
            product.Batch_Job_Id__c = batchId;
            product.Batch_Status__c = status;
        }
        update productsInBatch;

        SubmitResult result = new SubmitResult();
        result.fileId = fileId;
        result.batchId = batchId;
        result.requestId = requestId;
        result.status = status;
        result.productCount = productsInBatch.size();
        result.feedbackCount = feedbackCount;
        return result;
    }

    /** Single-shot status check for a batch id (or the latest stamped on demo products). */
    public static PollResult pollBatch() {
        return pollBatch(resolveBatchId(null), true);
    }

    public static PollResult pollBatch(String batchId) {
        return pollBatch(batchId, true);
    }

    /**
     * @param stampStatus when true, writes Batch_Status__c on matching Product2 rows.
     *        Pass false before further callouts in the same transaction (e.g. applyResults).
     */
    public static PollResult pollBatch(String batchId, Boolean stampStatus) {
        batchId = resolveBatchId(batchId);
        Map<String, Object> body = inferenceGet('/v1/batches/' + batchId);

        PollResult result = new PollResult();
        result.batchId = batchId;
        result.status = (String) body.get('status');
        result.resultAvailable = body.get('result_available') == true;
        result.errorMessage = (String) body.get('error_message');

        Map<String, Object> counts = (Map<String, Object>) body.get('request_counts');
        if (counts != null) {
            result.completed = toInt(counts.get('completed'));
            result.failed = toInt(counts.get('failed'));
            result.total = toInt(counts.get('total'));
        }

        if (stampStatus == true) {
            List<Product2> products = [
                SELECT Id, Batch_Status__c
                FROM Product2
                WHERE Batch_Job_Id__c = :batchId
            ];
            for (Product2 product : products) {
                product.Batch_Status__c = result.status;
            }
            if (!products.isEmpty()) {
                update products;
            }
        }

        if (result.status == 'failed' && String.isNotBlank(result.errorMessage)) {
            throw new DigitalOceanBatchException('Batch failed: ' + result.errorMessage);
        }
        return result;
    }

    /**
     * Download completed batch output, update Product2 summary fields,
     * insert Task records, and mark included feedback Processed__c = true.
     */
    public static ApplyResult applyResults() {
        return applyResults(resolveBatchId(null), true);
    }

    public static ApplyResult applyResults(String batchId, Boolean createTasks) {
        batchId = resolveBatchId(batchId);
        // Do not stamp Product2 here — that DML would block the results/download callouts below.
        PollResult poll = pollBatch(batchId, false);
        if (poll.status != 'completed') {
            throw new DigitalOceanBatchException(
                'Batch is not completed (status=' + poll.status + '). Re-run poll later.'
            );
        }

        Map<String, Object> resultsMeta = inferenceGet('/v1/batches/' + batchId + '/results');
        if (resultsMeta.get('result_available') != true) {
            throw new DigitalOceanBatchException('result_available=false; retry apply shortly.');
        }
        String downloadUrl = extractDownloadUrl(resultsMeta);
        if (String.isBlank(downloadUrl)) {
            throw new DigitalOceanBatchException('No download URL in results meta: ' + JSON.serialize(resultsMeta));
        }

        String outputJsonl = httpGetRaw(downloadUrl);
        Map<String, Product2> byExternalId = new Map<String, Product2>();
        for (Product2 product : [
            SELECT Id, External_Id__c, Batch_Job_Id__c
            FROM Product2
            WHERE Batch_Job_Id__c = :batchId
        ]) {
            byExternalId.put(product.External_Id__c, product);
        }

        List<Product2> toUpdate = new List<Product2>();
        List<Task> tasks = new List<Task>();
        Set<Id> productIds = new Set<Id>();

        for (String line : splitLines(outputJsonl)) {
            if (String.isBlank(line)) {
                continue;
            }
            Map<String, Object> row = (Map<String, Object>) JSON.deserializeUntyped(line);
            if (row.get('error') != null) {
                System.debug(LoggingLevel.WARN, 'Row error for ' + row.get('custom_id') + ': ' + row.get('error'));
                continue;
            }

            String content = extractAssistantContent(row);
            if (String.isBlank(content)) {
                continue;
            }

            Map<String, Object> payload = (Map<String, Object>) JSON.deserializeUntyped(content);
            String externalId = (String) payload.get('product_external_id');
            if (String.isBlank(externalId) && row.get('custom_id') != null) {
                String customId = (String) row.get('custom_id');
                if (customId.startsWith('product-')) {
                    externalId = customId.substring('product-'.length());
                }
            }

            Product2 product = byExternalId.get(externalId);
            if (product == null) {
                System.debug(LoggingLevel.WARN, 'No Product2 for external id ' + externalId);
                continue;
            }

            product.Feedback_Summary__c = (String) payload.get('summary');
            List<Object> themes = (List<Object>) payload.get('themes');
            if (themes != null) {
                List<String> themeStrings = new List<String>();
                for (Object theme : themes) {
                    themeStrings.add(String.valueOf(theme));
                }
                product.Feedback_Themes__c = String.join(themeStrings, ', ').left(255);
            }
            List<Object> taskObjs = (List<Object>) payload.get('tasks');
            product.Suggested_Tasks_JSON__c = taskObjs == null ? null : JSON.serializePretty(taskObjs);
            product.Batch_Status__c = 'applied';
            product.Batch_Completed_At__c = Datetime.now();
            toUpdate.add(product);
            productIds.add(product.Id);

            if (createTasks == true && taskObjs != null) {
                for (Object taskObj : taskObjs) {
                    Map<String, Object> t = (Map<String, Object>) taskObj;
                    Task task = new Task();
                    String ownerRole = (String) t.get('OwnerRole');
                    String subject = (String) t.get('Subject');
                    task.Subject = String.isBlank(ownerRole) ? subject : ('[' + ownerRole + '] ' + subject);
                    task.Description = (String) t.get('Description');
                    task.Priority = mapPriority((String) t.get('Priority'));
                    task.Status = 'Not Started';
                    task.WhatId = product.Id;
                    String activityDate = (String) t.get('ActivityDate');
                    if (String.isNotBlank(activityDate)) {
                        task.ActivityDate = Date.valueOf(activityDate);
                    }
                    tasks.add(task);
                }
            }
        }

        if (!toUpdate.isEmpty()) {
            update toUpdate;
        }
        if (!tasks.isEmpty()) {
            insert tasks;
        }

        Integer feedbackMarked = 0;
        if (!productIds.isEmpty()) {
            List<Customer_Feedback__c> feedback = [
                SELECT Id, Processed__c
                FROM Customer_Feedback__c
                WHERE Product__c IN :productIds AND Processed__c = FALSE
            ];
            for (Customer_Feedback__c row : feedback) {
                row.Processed__c = true;
            }
            if (!feedback.isEmpty()) {
                update feedback;
                feedbackMarked = feedback.size();
            }
        }

        ApplyResult result = new ApplyResult();
        result.batchId = batchId;
        result.productsUpdated = toUpdate.size();
        result.tasksCreated = tasks.size();
        result.feedbackMarkedProcessed = feedbackMarked;
        return result;
    }

    // -------------------------------------------------------------------------
    // JSONL / HTTP
    // -------------------------------------------------------------------------

    @TestVisible
    private static String buildJsonlLine(Product2 product) {
        List<Map<String, Object>> comments = new List<Map<String, Object>>();
        for (Customer_Feedback__c feedback : product.Customer_Feedback__r) {
            comments.add(new Map<String, Object>{
                'external_id' => feedback.External_Id__c,
                'customer' => feedback.Customer_Name__c,
                'channel' => feedback.Channel__c,
                'rating' => feedback.Rating__c,
                'submitted_at' => feedback.Submitted_At__c == null
                    ? null
                    : feedback.Submitted_At__c.formatGmt('yyyy-MM-dd\'T\'HH:mm:ss\'Z\''),
                'feedback' => feedback.Feedback__c
            });
        }

        Map<String, Object> userPayload = new Map<String, Object>{
            'product' => new Map<String, Object>{
                'external_id' => product.External_Id__c,
                'name' => product.Name,
                'product_code' => product.ProductCode,
                'description' => product.Description
            },
            'feedback' => comments
        };

        Map<String, Object> body = new Map<String, Object>{
            'model' => MODEL,
            'temperature' => 0.2,
            'response_format' => new Map<String, Object>{ 'type' => 'json_object' },
            'messages' => new List<Object>{
                new Map<String, Object>{ 'role' => 'system', 'content' => SYSTEM_PROMPT },
                new Map<String, Object>{ 'role' => 'user', 'content' => JSON.serialize(userPayload) }
            }
        };

        Map<String, Object> line = new Map<String, Object>{
            'custom_id' => 'product-' + product.External_Id__c,
            'method' => 'POST',
            'url' => ENDPOINT,
            'body' => body
        };
        return JSON.serialize(line);
    }

    private static Map<String, Object> createFileIntent(String fileName) {
        Map<String, Object> payload = new Map<String, Object>{ 'file_name' => fileName };
        return inferencePost('/v1/batches/files', JSON.serialize(payload));
    }

    private static Map<String, Object> createBatch(String fileId, String requestId) {
        Map<String, Object> payload = new Map<String, Object>{
            'file_id' => fileId,
            'provider' => PROVIDER,
            'endpoint' => ENDPOINT,
            'completion_window' => COMPLETION_WINDOW,
            'request_id' => requestId
        };
        return inferencePost('/v1/batches', JSON.serialize(payload));
    }

    private static Map<String, Object> inferencePost(String path, String body) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint('callout:' + NAMED_CREDENTIAL + path);
        req.setMethod('POST');
        req.setHeader('Content-Type', 'application/json');
        req.setHeader('Accept', 'application/json');
        req.setTimeout(120000);
        req.setBody(body);
        HttpResponse res = new Http().send(req);
        return parseJsonResponse(res, 'POST ' + path);
    }

    private static Map<String, Object> inferenceGet(String path) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint('callout:' + NAMED_CREDENTIAL + path);
        req.setMethod('GET');
        req.setHeader('Accept', 'application/json');
        req.setTimeout(120000);
        HttpResponse res = new Http().send(req);
        return parseJsonResponse(res, 'GET ' + path);
    }

    private static void putPresigned(String uploadUrl, String jsonl) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint(uploadUrl);
        req.setMethod('PUT');
        req.setHeader('Content-Type', 'application/octet-stream');
        req.setTimeout(120000);
        req.setBody(jsonl);
        HttpResponse res = new Http().send(req);
        Integer code = res.getStatusCode();
        if (code < 200 || code >= 300) {
            throw new DigitalOceanBatchException(
                'Presigned PUT failed HTTP ' + code + ': ' + res.getBody()
            );
        }
    }

    private static String httpGetRaw(String url) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint(url);
        req.setMethod('GET');
        req.setTimeout(120000);
        HttpResponse res = new Http().send(req);
        Integer code = res.getStatusCode();
        if (code < 200 || code >= 300) {
            throw new DigitalOceanBatchException(
                'Presigned GET failed HTTP ' + code + ': ' + res.getBody()
            );
        }
        return res.getBody();
    }

    private static Map<String, Object> parseJsonResponse(HttpResponse res, String label) {
        Integer code = res.getStatusCode();
        String body = res.getBody();
        if (code < 200 || code >= 300) {
            throw new DigitalOceanBatchException(label + ' failed HTTP ' + code + ': ' + body);
        }
        if (String.isBlank(body)) {
            return new Map<String, Object>();
        }
        return (Map<String, Object>) JSON.deserializeUntyped(body);
    }

    private static String extractDownloadUrl(Map<String, Object> resultsMeta) {
        if (resultsMeta.containsKey('output_file_url') && resultsMeta.get('output_file_url') != null) {
            return (String) resultsMeta.get('output_file_url');
        }
        Object download = resultsMeta.get('download');
        if (download instanceof Map<String, Object>) {
            Map<String, Object> downloadMap = (Map<String, Object>) download;
            if (downloadMap.get('presigned_url') != null) {
                return (String) downloadMap.get('presigned_url');
            }
        }
        return null;
    }

    private static String extractAssistantContent(Map<String, Object> row) {
        Object responseObj = row.get('response');
        if (!(responseObj instanceof Map<String, Object>)) {
            return null;
        }
        Map<String, Object> response = (Map<String, Object>) responseObj;
        Map<String, Object> body = response.containsKey('body')
            ? (Map<String, Object>) response.get('body')
            : response;
        List<Object> choices = (List<Object>) body.get('choices');
        if (choices == null || choices.isEmpty()) {
            return null;
        }
        Map<String, Object> choice0 = (Map<String, Object>) choices[0];
        Map<String, Object> message = (Map<String, Object>) choice0.get('message');
        if (message == null) {
            return null;
        }
        return (String) message.get('content');
    }

    private static String resolveBatchId(String batchId) {
        if (String.isNotBlank(batchId)) {
            return batchId;
        }
        List<Product2> products = [
            SELECT Batch_Job_Id__c
            FROM Product2
            WHERE Batch_Job_Id__c != NULL
            ORDER BY LastModifiedDate DESC
            LIMIT 1
        ];
        if (products.isEmpty() || String.isBlank(products[0].Batch_Job_Id__c)) {
            throw new DigitalOceanBatchException('No Batch_Job_Id__c found on Product2. Run submit first.');
        }
        return products[0].Batch_Job_Id__c;
    }

    private static String mapPriority(String priority) {
        if (priority == 'High') {
            return 'High';
        }
        if (priority == 'Low') {
            return 'Low';
        }
        return 'Normal';
    }

    private static Integer toInt(Object value) {
        if (value == null) {
            return null;
        }
        if (value instanceof Integer) {
            return (Integer) value;
        }
        if (value instanceof Decimal) {
            return ((Decimal) value).intValue();
        }
        return Integer.valueOf(String.valueOf(value));
    }

    private static List<String> splitLines(String text) {
        if (text == null) {
            return new List<String>();
        }
        return text.replace('\r\n', '\n').replace('\r', '\n').split('\n');
    }

    public class DigitalOceanBatchException extends Exception {
    }
}
