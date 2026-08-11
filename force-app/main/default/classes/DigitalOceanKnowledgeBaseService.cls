/**
 * DigitalOcean Knowledge Base helpers (file ingest + retrieve + optional answer).
 *
 * Callout topology (External Services + Named Credentials):
 * - DigitalOceanPlatform  / DigitalOcean_API       → control-plane KB APIs
 * - DigitalOceanKBRetrieve / DigitalOcean_KB        → kbaas retrieve
 * - DigitalOceanInference / DigitalOcean_Inference → chat completions
 * - DigitalOceanKBUpload  / DigitalOcean_KB_Upload → Spaces binary PUT (Example 13)
 *
 * Platform + Inference OpenAPI specs are reduced from DigitalOcean's shipped
 * DigitalOcean-public.v2 via OpenAPI reduce tooling.
 * Retrieve is a small overlay (not in the public v2 bundle).
 *
 * Preferred ingest: Salesforce File (ContentDocument) → External Service putObject
 * (platform streams up to ~16MB; no Apex VersionData heap copy).
 */
public with sharing class DigitalOceanKnowledgeBaseService {
    public static final String API_NAMED_CREDENTIAL = 'DigitalOcean_API';
    public static final String KB_NAMED_CREDENTIAL = 'DigitalOcean_KB';
    public static final String INFERENCE_NAMED_CREDENTIAL = 'DigitalOcean_Inference';

    public static final String DEFAULT_REGION = 'tor1';
    public static final String DEFAULT_EMBEDDING_MODEL_UUID = '22653204-79ed-11ef-bf8f-4e013e2ddde4'; // GTE Large EN v1.5
    public static final String DEFAULT_CHAT_MODEL = 'llama3.3-70b-instruct';
    public static final Integer DEFAULT_NUM_RESULTS = 12;
    public static final Decimal DEFAULT_ALPHA = 0.35;
    public static final String APP_TAG = 'sf-file-chat';

    public class DigitalOceanKnowledgeBaseException extends Exception {
    }

    public class PresignedUpload {
        public String requestId;
        public String objectKey;
        public String originalFileName;
        public String presignedUrl;
        public String expiresAt;
    }

    public class CreateKbResult {
        public String knowledgeBaseUuid;
        public String name;
        public String region;
        public String databaseId;
    }

    public class RetrieveResult {
        public Integer totalResults;
        public List<RetrieveChunk> chunks;
    }

    public class RetrieveChunk {
        public String textContent;
        public Integer pageNumber;
        public String itemName;
        public String chunkCategory;
    }

    public class AnswerResult {
        public String question;
        public String model;
        public String answer;
        public RetrieveResult retrieveResult;
    }

    /**
     * Request a presigned upload URL for a local/in-memory file.
     * fileSizeBytes must match the Blob that will be PUT.
     */
    public static PresignedUpload createPresignedUpload(String fileName, Long fileSizeBytes) {
        if (String.isBlank(fileName) || fileSizeBytes == null || fileSizeBytes <= 0) {
            throw new DigitalOceanKnowledgeBaseException('fileName and positive fileSizeBytes are required.');
        }

        Map<String, Object> file = new Map<String, Object>{
            'file_name' => fileName,
            'file_size' => String.valueOf(fileSizeBytes)
        };
        Map<String, Object> body = new Map<String, Object>{
            'files' => new List<Object>{ file }
        };

        Map<String, Object> res = platformCreateFileUploadPresignedUrls(body);

        List<Object> uploads = (List<Object>) res.get('uploads');
        if (uploads == null || uploads.isEmpty()) {
            throw new DigitalOceanKnowledgeBaseException('Presigned response missing uploads: ' + JSON.serialize(res));
        }
        Map<String, Object> upload = (Map<String, Object>) uploads[0];

        PresignedUpload out = new PresignedUpload();
        out.requestId = (String) res.get('request_id');
        out.objectKey = (String) upload.get('object_key');
        out.originalFileName = (String) upload.get('original_file_name');
        out.presignedUrl = (String) upload.get('presigned_url');
        out.expiresAt = (String) upload.get('expires_at');
        if (String.isBlank(out.presignedUrl) || String.isBlank(out.objectKey)) {
            throw new DigitalOceanKnowledgeBaseException('Presigned response missing url/object_key: ' + JSON.serialize(res));
        }
        return out;
    }

    /**
     * Preferred: PUT via External Service DigitalOceanKBUpload (OpenAPI Example 13 binary).
     * Pass a Salesforce File ContentDocument Id — platform streams bytes (up to ~16MB)
     * without loading VersionData onto the Apex heap.
     *
     * Requires Named Credential DigitalOcean_KB_Upload (NoAuthentication) +
     * External Service DigitalOceanKBUpload.
     */
    public static void putPresignedFromContentDocument(
        String uploadUrl,
        String contentDocumentId,
        String contentType
    ) {
        if (String.isBlank(uploadUrl) || String.isBlank(contentDocumentId)) {
            throw new DigitalOceanKnowledgeBaseException('uploadUrl and contentDocumentId are required.');
        }
        if (String.isBlank(contentType)) {
            contentType = 'application/octet-stream';
        }

        Map<String, String> parts = parsePresignedUrl(uploadUrl);
        ExternalService.DigitalOceanKBUpload svc = new ExternalService.DigitalOceanKBUpload();
        ExternalService.DigitalOceanKBUpload.putObject_Request req =
            new ExternalService.DigitalOceanKBUpload.putObject_Request();
        req.key = parts.get('key');
        // OpenAPI names with '-' become Apex properties with 'x2d' (hex for '-')
        req.Contentx2dType = contentType;
        req.Xx2dAmzx2dAlgorithm = parts.get('X-Amz-Algorithm');
        req.Xx2dAmzx2dCredential = parts.get('X-Amz-Credential');
        req.Xx2dAmzx2dDate = parts.get('X-Amz-Date');
        req.Xx2dAmzx2dExpires = parts.get('X-Amz-Expires');
        req.Xx2dAmzx2dSignedHeaders = parts.get('X-Amz-SignedHeaders');
        req.Xx2dAmzx2dSignature = parts.get('X-Amz-Signature');
        // Winter '26+ External Services binary: body is ContentDocument Id pointer
        req.body = contentDocumentId;

        try {
            ExternalService.DigitalOceanKBUpload.putObject_Response res = svc.putObject(req);
            Integer code = res == null ? null : res.responseCode;
            if (code != null && (code < 200 || code >= 300)) {
                throw new DigitalOceanKnowledgeBaseException(
                    'External Service putObject failed HTTP ' + code
                );
            }
        } catch (ExternalService.DigitalOceanKBUpload.putObject_ResponseException e) {
            throw new DigitalOceanKnowledgeBaseException(
                'External Service putObject failed HTTP ' +
                e.responseCode +
                ': ' +
                e.defaultResponse
            );
        }
    }

    /**
     * Legacy Blob PUT (Remote Site allowlisted host). Hits Apex heap — prefer
     * putPresignedFromContentDocument for files larger than a few MB.
     */
    public static void putPresigned(String uploadUrl, Blob fileBody, String contentType) {
        if (String.isBlank(uploadUrl) || fileBody == null) {
            throw new DigitalOceanKnowledgeBaseException('uploadUrl and fileBody are required.');
        }
        HttpRequest req = new HttpRequest();
        req.setEndpoint(uploadUrl);
        req.setMethod('PUT');
        req.setHeader('Content-Type', String.isBlank(contentType) ? 'application/octet-stream' : contentType);
        req.setTimeout(120000);
        req.setBodyAsBlob(fileBody);
        HttpResponse res = new Http().send(req);
        Integer code = res.getStatusCode();
        if (code < 200 || code >= 300) {
            throw new DigitalOceanKnowledgeBaseException(
                'Presigned PUT failed HTTP ' + code + ': ' + res.getBody()
            );
        }
    }

    /**
     * Parse DO/S3-style presigned URL into path key + query params for External Service.
     */
    public static Map<String, String> parsePresignedUrl(String uploadUrl) {
        Integer schemeIdx = uploadUrl.indexOf('://');
        Integer pathStart = uploadUrl.indexOf('/', schemeIdx + 3);
        Integer queryStart = uploadUrl.indexOf('?');
        if (pathStart < 0) {
            throw new DigitalOceanKnowledgeBaseException('Invalid upload URL (no path): ' + uploadUrl);
        }
        String keyPath = queryStart > 0
            ? uploadUrl.substring(pathStart + 1, queryStart)
            : uploadUrl.substring(pathStart + 1);
        // object key is path without leading slash; may include folders
        Map<String, String> out = new Map<String, String>{ 'key' => EncodingUtil.urlDecode(keyPath, 'UTF-8') };
        if (queryStart > 0) {
            String query = uploadUrl.substring(queryStart + 1);
            for (String pair : query.split('&')) {
                if (String.isBlank(pair)) {
                    continue;
                }
                Integer eq = pair.indexOf('=');
                if (eq < 0) {
                    out.put(EncodingUtil.urlDecode(pair, 'UTF-8'), '');
                } else {
                    String k = EncodingUtil.urlDecode(pair.substring(0, eq), 'UTF-8');
                    String v = EncodingUtil.urlDecode(pair.substring(eq + 1), 'UTF-8');
                    out.put(k, v);
                }
            }
        }
        for (String required : new List<String>{
            'X-Amz-Algorithm',
            'X-Amz-Credential',
            'X-Amz-Date',
            'X-Amz-Expires',
            'X-Amz-SignedHeaders',
            'X-Amz-Signature'
        }) {
            if (String.isBlank(out.get(required))) {
                throw new DigitalOceanKnowledgeBaseException(
                    'Presigned URL missing query param ' + required
                );
            }
        }
        return out;
    }

    /**
     * Create a KB with a previously uploaded file_upload_data_source (create-time only path).
     * File upload cannot be added later via the add-datasource API.
     */
    public static CreateKbResult createKnowledgeBaseWithFile(
        String name,
        String projectId,
        String region,
        String embeddingModelUuid,
        String originalFileName,
        Long sizeInBytes,
        String storedObjectKey
    ) {
        if (String.isBlank(name) || String.isBlank(projectId) || String.isBlank(storedObjectKey)) {
            throw new DigitalOceanKnowledgeBaseException('name, projectId, and storedObjectKey are required.');
        }
        if (String.isBlank(region)) {
            region = DEFAULT_REGION;
        }
        if (String.isBlank(embeddingModelUuid)) {
            embeddingModelUuid = DEFAULT_EMBEDDING_MODEL_UUID;
        }

        Map<String, Object> fileDs = new Map<String, Object>{
            'original_file_name' => originalFileName,
            'size_in_bytes' => String.valueOf(sizeInBytes),
            'stored_object_key' => storedObjectKey
        };
        Map<String, Object> datasource = new Map<String, Object>{
            'file_upload_data_source' => fileDs,
            'chunking_algorithm' => 'CHUNKING_ALGORITHM_SECTION_BASED',
            'chunking_options' => new Map<String, Object>{ 'max_chunk_size' => 500 }
        };
        Map<String, Object> body = new Map<String, Object>{
            'name' => name,
            'region' => region,
            'project_id' => projectId,
            'embedding_model_uuid' => embeddingModelUuid,
            'tags' => new List<String>{ 'sf-do-sample', 'apex-kb', APP_TAG },
            'datasources' => new List<Object>{ datasource }
        };

        Map<String, Object> res = platformCreateKnowledgeBase(body);
        Map<String, Object> kb = (Map<String, Object>) res.get('knowledge_base');
        if (kb == null) {
            throw new DigitalOceanKnowledgeBaseException('Create KB missing knowledge_base: ' + JSON.serialize(res));
        }

        CreateKbResult out = new CreateKbResult();
        out.knowledgeBaseUuid = (String) kb.get('uuid');
        out.name = (String) kb.get('name');
        out.region = (String) kb.get('region');
        out.databaseId = (String) kb.get('database_id');
        return out;
    }

    /**
     * Preferred ingest: Salesforce File (ContentDocument) → DO KB.
     * Uses External Service binary streaming (Example 13) for the Spaces PUT.
     */
    public static CreateKbResult ingestContentDocumentToNewKnowledgeBase(
        String kbName,
        String projectId,
        Id contentDocumentId
    ) {
        if (contentDocumentId == null) {
            throw new DigitalOceanKnowledgeBaseException('contentDocumentId is required.');
        }
        ContentVersion cv = [
            SELECT Id, Title, PathOnClient, FileExtension, ContentSize, FileType, ContentDocumentId
            FROM ContentVersion
            WHERE ContentDocumentId = :contentDocumentId AND IsLatest = TRUE
            LIMIT 1
        ];
        // Prefer Title (+ extension); PathOnClient from sf data create file can be an absolute local path.
        String fileName = cv.Title;
        if (String.isBlank(fileName) && !String.isBlank(cv.PathOnClient)) {
            fileName = cv.PathOnClient.substringAfterLast('/');
            if (String.isBlank(fileName)) {
                fileName = cv.PathOnClient;
            }
        }
        if (String.isBlank(fileName)) {
            fileName = 'upload.bin';
        } else if (!String.isBlank(cv.FileExtension) && !fileName.contains('.')) {
            fileName = fileName + '.' + cv.FileExtension;
        }
        String contentType = contentTypeFor(cv);
        Long size = cv.ContentSize == null ? 0 : Long.valueOf(String.valueOf(cv.ContentSize));

        PresignedUpload upload = createPresignedUpload(fileName, size);
        putPresignedFromContentDocument(upload.presignedUrl, String.valueOf(contentDocumentId), contentType);
        return createKnowledgeBaseWithFile(
            kbName,
            projectId,
            DEFAULT_REGION,
            DEFAULT_EMBEDDING_MODEL_UUID,
            fileName,
            size,
            upload.objectKey
        );
    }

    /**
     * Legacy Blob ingest. Hits Apex heap — prefer ingestContentDocumentToNewKnowledgeBase.
     */
    public static CreateKbResult ingestFileToNewKnowledgeBase(
        String kbName,
        String projectId,
        String fileName,
        Blob fileBody,
        String contentType
    ) {
        Long size = fileBody == null ? 0 : fileBody.size();
        PresignedUpload upload = createPresignedUpload(fileName, size);
        putPresigned(upload.presignedUrl, fileBody, contentType);
        return createKnowledgeBaseWithFile(
            kbName,
            projectId,
            DEFAULT_REGION,
            DEFAULT_EMBEDDING_MODEL_UUID,
            fileName,
            size,
            upload.objectKey
        );
    }

    private static String contentTypeFor(ContentVersion cv) {
        String ext = cv.FileExtension == null ? '' : cv.FileExtension.toLowerCase();
        if (ext == 'pdf' || cv.FileType == 'PDF') {
            return 'application/pdf';
        }
        if (ext == 'txt' || ext == 'md' || ext == 'csv' || ext == 'json' || ext == 'xml' || ext == 'html') {
            return 'text/plain';
        }
        return 'application/octet-stream';
    }

    public class IndexingStatus {
        @AuraEnabled
        public String knowledgeBaseUuid;
        @AuraEnabled
        public String name;
        @AuraEnabled
        public String region;
        @AuraEnabled
        public String databaseId;
        @AuraEnabled
        public String databaseStatus;
        @AuraEnabled
        public String jobStatus;
        @AuraEnabled
        public String jobPhase;
        @AuraEnabled
        public String jobUuid;
        @AuraEnabled
        public Long tokens;
        @AuraEnabled
        public Integer totalDatasources;
        @AuraEnabled
        public Integer completedDatasources;
        @AuraEnabled
        public String dataSourceJobStatus;
        @AuraEnabled
        public String startedAt;
        @AuraEnabled
        public String finishedAt;
        @AuraEnabled
        public Boolean isComplete;
        @AuraEnabled
        public Boolean isFailed;
    }

    public class DocumentItem implements Comparable {
        @AuraEnabled
        public String id;
        @AuraEnabled
        public String title;
        @AuraEnabled
        public String knowledgeBaseName;
        @AuraEnabled
        public String createdAt;
        @AuraEnabled
        public String createdAtLabel;
        @AuraEnabled
        public String statusKey;
        @AuraEnabled
        public String statusLabel;
        @AuraEnabled
        public Integer progressPercent;
        @AuraEnabled
        public Boolean isReady;
        @AuraEnabled
        public Boolean isPreparing;
        @AuraEnabled
        public Boolean isFailed;
        @AuraEnabled
        public String cssClass;

        public Integer compareTo(Object other) {
            DocumentItem rhs = (DocumentItem) other;
            if (this.createdAt == rhs.createdAt) {
                return 0;
            }
            if (this.createdAt == null) {
                return 1;
            }
            if (rhs.createdAt == null) {
                return -1;
            }
            // Newest first
            return rhs.createdAt.compareTo(this.createdAt);
        }
    }

    /**
     * List Knowledge Bases created by this Salesforce app (tagged), newest first.
     * Hydrates status from the list payload / detail and original file name from data sources.
     */
    public static List<DocumentItem> listAppDocuments() {
        Map<String, Object> res = platformListKnowledgeBases(100);
        List<Object> kbs = (List<Object>) res.get('knowledge_bases');
        List<DocumentItem> out = new List<DocumentItem>();
        if (kbs == null) {
            return out;
        }
        for (Object rowObj : kbs) {
            Map<String, Object> kb = (Map<String, Object>) rowObj;
            if (!isAppKnowledgeBase(kb)) {
                continue;
            }
            DocumentItem item = toDocumentItem(kb);
            item.title = resolveOriginalFileName((String) kb.get('uuid'), item.knowledgeBaseName);
            out.add(item);
        }
        out.sort();
        return out;
    }

    private static Boolean isAppKnowledgeBase(Map<String, Object> kb) {
        String name = (String) kb.get('name');
        if (!String.isBlank(name) && name.startsWith('sf-kb-')) {
            return true;
        }
        List<Object> tags = (List<Object>) kb.get('tags');
        if (tags == null) {
            return false;
        }
        for (Object tagObj : tags) {
            String tag = String.valueOf(tagObj);
            if (tag == APP_TAG || tag == 'apex-kb' || tag == 'sf-do-sample') {
                return true;
            }
        }
        return false;
    }

    private static DocumentItem toDocumentItem(Map<String, Object> kb) {
        IndexingStatus status = indexingStatusFromKbMap(kb);
        DocumentItem item = new DocumentItem();
        item.id = (String) kb.get('uuid');
        item.knowledgeBaseName = (String) kb.get('name');
        item.title = item.knowledgeBaseName;
        item.createdAt = (String) kb.get('created_at');
        item.createdAtLabel = formatCreatedAt(item.createdAt);
        item.isReady = status.isComplete == true;
        item.isFailed = status.isFailed == true;
        item.isPreparing = !item.isReady && !item.isFailed;
        if (item.isReady) {
            item.statusKey = 'ready';
            item.statusLabel = 'Ready';
            item.progressPercent = 100;
            item.cssClass = 'doc-row doc-ready';
        } else if (item.isFailed) {
            item.statusKey = 'failed';
            item.statusLabel = 'Failed';
            item.progressPercent = 0;
            item.cssClass = 'doc-row doc-failed';
        } else {
            item.statusKey = 'preparing';
            item.statusLabel = 'Preparing';
            item.progressPercent = estimateProgress(status);
            item.cssClass = 'doc-row doc-preparing';
        }
        return item;
    }

    private static IndexingStatus indexingStatusFromKbMap(Map<String, Object> kb) {
        IndexingStatus out = new IndexingStatus();
        out.knowledgeBaseUuid = (String) kb.get('uuid');
        out.name = (String) kb.get('name');
        out.region = (String) kb.get('region');
        out.databaseId = (String) kb.get('database_id');
        out.databaseStatus = (String) kb.get('database_status');
        Map<String, Object> job = (Map<String, Object>) kb.get('last_indexing_job');
        if (job != null) {
            out.jobUuid = (String) job.get('uuid');
            out.jobStatus = (String) job.get('status');
            out.jobPhase = (String) job.get('phase');
            out.startedAt = (String) job.get('started_at');
            out.finishedAt = (String) job.get('finished_at');
            Object totalDs = job.get('total_datasources');
            Object doneDs = job.get('completed_datasources');
            if (totalDs != null) {
                out.totalDatasources = Integer.valueOf(String.valueOf(totalDs));
            }
            if (doneDs != null) {
                out.completedDatasources = Integer.valueOf(String.valueOf(doneDs));
            }
        }
        String js = out.jobStatus == null ? '' : out.jobStatus;
        out.isComplete = js.contains('COMPLETED') || js.contains('SUCCESS');
        out.isFailed = js.contains('FAILED') || js.contains('CANCEL');
        // List payloads sometimes omit the job while OpenSearch is still provisioning.
        if (!out.isComplete && !out.isFailed && String.isBlank(js)) {
            String db = out.databaseStatus == null ? '' : out.databaseStatus.toUpperCase();
            if (db.contains('ONLINE') || db.contains('READY')) {
                // Fall through as preparing; caller may refresh via getIndexingStatus.
            }
        }
        return out;
    }

    private static Integer estimateProgress(IndexingStatus status) {
        if (status == null) {
            return 35;
        }
        if (
            status.totalDatasources != null &&
            status.totalDatasources > 0 &&
            status.completedDatasources != null
        ) {
            Decimal ratio = Decimal.valueOf(status.completedDatasources) /
                Decimal.valueOf(status.totalDatasources);
            return Integer.valueOf(Math.min(95, Math.round(50 + ratio * 45)));
        }
        String db = status.databaseStatus == null ? '' : status.databaseStatus.toUpperCase();
        if (!db.contains('ONLINE') && !db.contains('READY') && !String.isBlank(db)) {
            return 40;
        }
        return 60;
    }

    private static String resolveOriginalFileName(String knowledgeBaseUuid, String fallback) {
        if (String.isBlank(knowledgeBaseUuid)) {
            return fallback;
        }
        try {
            Map<String, Object> res = platformListKnowledgeBaseDataSources(knowledgeBaseUuid);
            List<Object> sources = (List<Object>) res.get('knowledge_base_data_sources');
            if (sources == null || sources.isEmpty()) {
                return fallback;
            }
            Map<String, Object> first = (Map<String, Object>) sources[0];
            Map<String, Object> fileDs = (Map<String, Object>) first.get('file_upload_data_source');
            if (fileDs != null) {
                String original = (String) fileDs.get('original_file_name');
                if (!String.isBlank(original)) {
                    return original;
                }
            }
        } catch (Exception e) {
            // Fall back to KB name if data-source lookup fails.
        }
        return fallback;
    }

    private static String formatCreatedAt(String iso) {
        if (String.isBlank(iso)) {
            return '';
        }
        try {
            // e.g. 2026-08-06T13:22:11Z
            String normalized = iso.replace('T', ' ').replace('Z', ' UTC');
            if (normalized.length() >= 16) {
                return normalized.substring(0, 16) + ' UTC';
            }
            return normalized;
        } catch (Exception e) {
            return iso;
        }
    }

    /**
     * GET /v2/gen-ai/knowledge_bases/{uuid} — raw response (includes last_indexing_job when present).
     */
    public static Map<String, Object> getKnowledgeBase(String knowledgeBaseUuid) {
        if (String.isBlank(knowledgeBaseUuid)) {
            throw new DigitalOceanKnowledgeBaseException('knowledgeBaseUuid is required.');
        }
        return platformGetKnowledgeBase(knowledgeBaseUuid);
    }

    /**
     * Convenience wrapper over getKnowledgeBase for CLI/manual polling.
     * Call repeatedly from anon Apex / sf apex run — no sleep loop in Apex.
     */
    public static IndexingStatus getIndexingStatus(String knowledgeBaseUuid) {
        Map<String, Object> res = getKnowledgeBase(knowledgeBaseUuid);
        Map<String, Object> kb = (Map<String, Object>) res.get('knowledge_base');
        if (kb == null) {
            throw new DigitalOceanKnowledgeBaseException(
                'getKnowledgeBase missing knowledge_base: ' + JSON.serialize(res)
            );
        }
        IndexingStatus out = indexingStatusFromKbMap(kb);
        Map<String, Object> job = (Map<String, Object>) kb.get('last_indexing_job');
        if (job != null) {
            Object tokens = job.get('tokens');
            if (tokens == null) {
                tokens = job.get('total_tokens');
            }
            if (tokens != null) {
                out.tokens = Long.valueOf(String.valueOf(tokens));
            }
            List<Object> dsJobs = (List<Object>) job.get('data_source_jobs');
            if (dsJobs != null && !dsJobs.isEmpty()) {
                Map<String, Object> ds0 = (Map<String, Object>) dsJobs[0];
                out.dataSourceJobStatus = (String) ds0.get('status');
            }
        }
        return out;
    }

    public static RetrieveResult retrieve(
        String knowledgeBaseUuid,
        String query,
        Integer numResults,
        Decimal alpha
    ) {
        if (String.isBlank(knowledgeBaseUuid) || String.isBlank(query)) {
            throw new DigitalOceanKnowledgeBaseException('knowledgeBaseUuid and query are required.');
        }
        if (numResults == null || numResults <= 0) {
            numResults = DEFAULT_NUM_RESULTS;
        }
        if (alpha == null) {
            alpha = DEFAULT_ALPHA;
        }

        Map<String, Object> res = kbRetrieveChunks(knowledgeBaseUuid, query, numResults, alpha);
        RetrieveResult out = new RetrieveResult();
        Object total = res.get('total_results');
        out.totalResults = total == null ? 0 : Integer.valueOf(String.valueOf(total));
        out.chunks = new List<RetrieveChunk>();

        List<Object> results = (List<Object>) res.get('results');
        if (results == null) {
            return out;
        }
        for (Object rowObj : results) {
            Map<String, Object> row = (Map<String, Object>) rowObj;
            RetrieveChunk chunk = new RetrieveChunk();
            chunk.textContent = (String) row.get('text_content');
            Map<String, Object> meta = (Map<String, Object>) row.get('metadata');
            if (meta != null) {
                chunk.itemName = (String) meta.get('item_name');
                chunk.chunkCategory = (String) meta.get('chunk_category');
                Object page = meta.get('page_number');
                if (page != null) {
                    chunk.pageNumber = Integer.valueOf(String.valueOf(page));
                }
            }
            out.chunks.add(chunk);
        }
        return out;
    }

    /**
     * Retrieve chunks then answer with serverless inference (DigitalOcean_Inference NC).
     */
    public static AnswerResult answerFromKnowledgeBase(
        String knowledgeBaseUuid,
        String question,
        String chatModel,
        Integer numResults
    ) {
        if (String.isBlank(chatModel)) {
            chatModel = DEFAULT_CHAT_MODEL;
        }
        RetrieveResult retrieved = retrieve(knowledgeBaseUuid, question, numResults, DEFAULT_ALPHA);
        String context = buildContext(retrieved);

        String systemPrompt =
            'You help the user understand the selected document. ' +
            'Use ONLY the document text provided below. Be direct and concise. ' +
            'If the text does not contain enough information to answer, say exactly: ' +
            '"I can\'t find that in this document." ' +
            'Do not mention chunks, retrieval, embeddings, excerpts, or knowledge bases in the answer. ' +
            'If the question depends on a diagram, figure, or table that is not clearly described in the text, ' +
            'say that the visual detail isn\'t available in the extracted text. ' +
            'Never invent pinouts, values, labels, or other facts. ' +
            'When page numbers are available in the source text, you may mention them naturally.';

        Map<String, Object> userMsg = new Map<String, Object>{
            'role' => 'user',
            'content' =>
                'Question:\n' +
                question +
                '\n\nDocument text:\n\n' +
                context
        };
        Map<String, Object> systemMsg = new Map<String, Object>{
            'role' => 'system',
            'content' => systemPrompt
        };
        Map<String, Object> body = new Map<String, Object>{
            'model' => chatModel,
            'temperature' => 0.2,
            'max_tokens' => 2000,
            'messages' => new List<Object>{ systemMsg, userMsg }
        };

        Map<String, Object> res = inferenceCreateChatCompletion(body);
        List<Object> choices = (List<Object>) res.get('choices');
        if (choices == null || choices.isEmpty()) {
            throw new DigitalOceanKnowledgeBaseException('Chat completion missing choices: ' + JSON.serialize(res));
        }
        Map<String, Object> choice = (Map<String, Object>) choices[0];
        Map<String, Object> message = (Map<String, Object>) choice.get('message');
        String content = message == null ? null : (String) message.get('content');
        if (String.isBlank(content) && message != null) {
            // Reasoning models may only populate reasoning_content when truncated.
            content = (String) message.get('reasoning_content');
        }

        AnswerResult out = new AnswerResult();
        out.question = question;
        out.model = chatModel;
        out.answer = content;
        out.retrieveResult = retrieved;
        return out;
    }

    // --- HTTP helpers ---

    private static String buildContext(RetrieveResult retrieved) {
        if (retrieved == null || retrieved.chunks == null || retrieved.chunks.isEmpty()) {
            return '(no matching document text found)';
        }
        List<String> parts = new List<String>();
        for (RetrieveChunk chunk : retrieved.chunks) {
            String header;
            if (chunk.pageNumber != null) {
                header = '[Page ' + String.valueOf(chunk.pageNumber) + ']';
            } else if (!String.isBlank(chunk.itemName)) {
                header = '[Source: ' + chunk.itemName + ']';
            } else {
                header = null;
            }
            String body = chunk.textContent == null ? '' : chunk.textContent;
            parts.add(header == null ? body : header + '\n' + body);
        }
        return String.join(parts, '\n\n------\n\n');
    }

    // --- External Service callouts (Maps in / Maps out) ---

    private static Map<String, Object> platformListKnowledgeBases(Integer perPage) {
        try {
            ExternalService.DigitalOceanPlatform.listKnowledgeBases_Request req = new ExternalService.DigitalOceanPlatform.listKnowledgeBases_Request();
            if (perPage != null) {
                req.perx5fpage = perPage;
            }
            ExternalService.DigitalOceanPlatform.listKnowledgeBases_Response res = new ExternalService.DigitalOceanPlatform()
                .listKnowledgeBases(req);
            assertEsOk(res.responseCode, 'listKnowledgeBases');
            return esJsonMap(res.Code200);
        } catch (ExternalService.DigitalOceanPlatform.listKnowledgeBases_ResponseException e) {
            throw esFailure('listKnowledgeBases', e.responseCode, e.defaultResponse);
        }
    }

    private static Map<String, Object> platformCreateKnowledgeBase(Map<String, Object> body) {
        try {
            ExternalService.DigitalOceanPlatform.createKnowledgeBase_Request req = new ExternalService.DigitalOceanPlatform.createKnowledgeBase_Request();
            ExternalService.DigitalOceanPlatform_createKnowledgeBase_IN_body inBody = new ExternalService.DigitalOceanPlatform_createKnowledgeBase_IN_body();
            inBody.properties = body;
            req.body = inBody;
            ExternalService.DigitalOceanPlatform.createKnowledgeBase_Response res = new ExternalService.DigitalOceanPlatform()
                .createKnowledgeBase(req);
            assertEsOk(res.responseCode, 'createKnowledgeBase');
            return esJsonMap(res.Code200);
        } catch (ExternalService.DigitalOceanPlatform.createKnowledgeBase_ResponseException e) {
            throw esFailure('createKnowledgeBase', e.responseCode, e.defaultResponse);
        }
    }

    private static Map<String, Object> platformCreateFileUploadPresignedUrls(Map<String, Object> body) {
        try {
            ExternalService.DigitalOceanPlatform.createFileUploadPresignedUrls_Request req = new ExternalService.DigitalOceanPlatform.createFileUploadPresignedUrls_Request();
            ExternalService.DigitalOceanPlatform_createFileUploadPresignedUrls_IN_body inBody = new ExternalService.DigitalOceanPlatform_createFileUploadPresignedUrls_IN_body();
            inBody.properties = body;
            req.body = inBody;
            ExternalService.DigitalOceanPlatform.createFileUploadPresignedUrls_Response res = new ExternalService.DigitalOceanPlatform()
                .createFileUploadPresignedUrls(req);
            assertEsOk(res.responseCode, 'createFileUploadPresignedUrls');
            return esJsonMap(res.Code200);
        } catch (ExternalService.DigitalOceanPlatform.createFileUploadPresignedUrls_ResponseException e) {
            throw esFailure('createFileUploadPresignedUrls', e.responseCode, e.defaultResponse);
        }
    }

    private static Map<String, Object> platformGetKnowledgeBase(String knowledgeBaseUuid) {
        try {
            ExternalService.DigitalOceanPlatform.getKnowledgeBase_Request req = new ExternalService.DigitalOceanPlatform.getKnowledgeBase_Request();
            req.uuid = knowledgeBaseUuid;
            ExternalService.DigitalOceanPlatform.getKnowledgeBase_Response res = new ExternalService.DigitalOceanPlatform()
                .getKnowledgeBase(req);
            assertEsOk(res.responseCode, 'getKnowledgeBase');
            return esJsonMap(res.Code200);
        } catch (ExternalService.DigitalOceanPlatform.getKnowledgeBase_ResponseException e) {
            throw esFailure('getKnowledgeBase', e.responseCode, e.defaultResponse);
        }
    }

    private static Map<String, Object> platformListKnowledgeBaseDataSources(String knowledgeBaseUuid) {
        try {
            ExternalService.DigitalOceanPlatform.listKnowledgeBaseDataSources_Request req = new ExternalService.DigitalOceanPlatform.listKnowledgeBaseDataSources_Request();
            req.knowledgex5fbasex5fuuid = knowledgeBaseUuid;
            ExternalService.DigitalOceanPlatform.listKnowledgeBaseDataSources_Response res = new ExternalService.DigitalOceanPlatform()
                .listKnowledgeBaseDataSources(req);
            assertEsOk(res.responseCode, 'listKnowledgeBaseDataSources');
            return esJsonMap(res.Code200);
        } catch (ExternalService.DigitalOceanPlatform.listKnowledgeBaseDataSources_ResponseException e) {
            throw esFailure('listKnowledgeBaseDataSources', e.responseCode, e.defaultResponse);
        }
    }

    private static Map<String, Object> kbRetrieveChunks(
        String knowledgeBaseUuid,
        String query,
        Integer numResults,
        Decimal alpha
    ) {
        try {
            ExternalService.DigitalOceanKBRetrieve.retrieveChunks_Request req = new ExternalService.DigitalOceanKBRetrieve.retrieveChunks_Request();
            req.knowledgex5fbasex5fuuid = knowledgeBaseUuid;
            ExternalService.DigitalOceanKBRetrieve_retrieveChunks_IN_body inBody = new ExternalService.DigitalOceanKBRetrieve_retrieveChunks_IN_body();
            inBody.query = query;
            inBody.numx5fresults = numResults;
            inBody.alpha = alpha == null ? null : Double.valueOf(String.valueOf(alpha));
            req.body = inBody;
            ExternalService.DigitalOceanKBRetrieve.retrieveChunks_Response res = new ExternalService.DigitalOceanKBRetrieve()
                .retrieveChunks(req);
            assertEsOk(res.responseCode, 'retrieveChunks');
            return esJsonMap(res.Code200);
        } catch (ExternalService.DigitalOceanKBRetrieve.retrieveChunks_ResponseException e) {
            throw esFailure('retrieveChunks', e.responseCode, e.defaultResponse);
        }
    }

    private static Map<String, Object> inferenceCreateChatCompletion(Map<String, Object> body) {
        try {
            ExternalService.DigitalOceanInference.createChatCompletion_Request req = new ExternalService.DigitalOceanInference.createChatCompletion_Request();
            ExternalService.DigitalOceanInference_createChatCompletion_IN_body inBody = new ExternalService.DigitalOceanInference_createChatCompletion_IN_body();
            inBody.properties = body;
            req.body = inBody;
            ExternalService.DigitalOceanInference.createChatCompletion_Response res = new ExternalService.DigitalOceanInference()
                .createChatCompletion(req);
            assertEsOk(res.responseCode, 'createChatCompletion');
            return esJsonMap(res.Code200);
        } catch (ExternalService.DigitalOceanInference.createChatCompletion_ResponseException e) {
            throw esFailure('createChatCompletion', e.responseCode, e.defaultResponse);
        }
    }

    private static void assertEsOk(Integer responseCode, String label) {
        if (responseCode != null && (responseCode < 200 || responseCode >= 300)) {
            throw new DigitalOceanKnowledgeBaseException(label + ' failed HTTP ' + responseCode);
        }
    }

    private static DigitalOceanKnowledgeBaseException esFailure(
        String label,
        Integer responseCode,
        String detail
    ) {
        return new DigitalOceanKnowledgeBaseException(
            label + ' failed HTTP ' + responseCode + (String.isBlank(detail) ? '' : ': ' + detail)
        );
    }

    /**
     * Normalize External Service opaque OUT_* payloads to a plain JSON map.
     * Handles the ES `properties` wrapper and myHashMap/myArrayList serialization artifacts.
     */
    private static Map<String, Object> esJsonMap(Object esPayload) {
        if (esPayload == null) {
            return new Map<String, Object>();
        }
        Object parsed = unwrapEsCollections(JSON.deserializeUntyped(JSON.serialize(esPayload)));
        if (!(parsed instanceof Map<String, Object>)) {
            throw new DigitalOceanKnowledgeBaseException(
                'External Service payload was not a JSON object: ' + String.valueOf(parsed)
            );
        }
        Map<String, Object> m = (Map<String, Object>) parsed;
        Object props = m.get('properties');
        if (props instanceof Map<String, Object>) {
            return (Map<String, Object>) props;
        }
        m.remove('properties_set');
        return m;
    }

    private static Object unwrapEsCollections(Object node) {
        if (node instanceof Map<String, Object>) {
            Map<String, Object> m = (Map<String, Object>) node;
            if (m.containsKey('myHashMap')) {
                return unwrapEsCollections(m.get('myHashMap'));
            }
            if (m.containsKey('myArrayList')) {
                return unwrapEsCollections(m.get('myArrayList'));
            }
            Map<String, Object> out = new Map<String, Object>();
            for (String key : m.keySet()) {
                if (key != null && key.endsWith('_set')) {
                    continue;
                }
                out.put(key, unwrapEsCollections(m.get(key)));
            }
            return out;
        }
        if (node instanceof List<Object>) {
            List<Object> out = new List<Object>();
            for (Object item : (List<Object>) node) {
                out.add(unwrapEsCollections(item));
            }
            return out;
        }
        return node;
    }
}
