/**
 * Aura-enabled facade for the KB File Chat LWC.
 * UI state is hydrated from DigitalOcean APIs (not browser memory).
 */
public with sharing class DigitalOceanKbFileChatController {
    private static final String CONFIG_DEVELOPER_NAME = 'Default';

    public class IngestResult {
        @AuraEnabled
        public String knowledgeBaseUuid;
        @AuraEnabled
        public String knowledgeBaseName;
        @AuraEnabled
        public String fileName;
        @AuraEnabled
        public Boolean contentDocumentDeleted;
    }

    public class AskResult {
        @AuraEnabled
        public String question;
        @AuraEnabled
        public String answer;
        @AuraEnabled
        public String model;
        @AuraEnabled
        public Integer chunkCount;
    }

    public class WorkspaceState {
        @AuraEnabled
        public List<DigitalOceanKnowledgeBaseService.DocumentItem> documents;
        @AuraEnabled
        public List<DigitalOceanKnowledgeBaseService.DocumentItem> readyDocuments;
        @AuraEnabled
        public List<DigitalOceanKnowledgeBaseService.DocumentItem> pendingDocuments;
        @AuraEnabled
        public String selectedDocumentId;
    }

    @AuraEnabled
    public static WorkspaceState getWorkspace(String selectedDocumentId) {
        try {
            List<DigitalOceanKnowledgeBaseService.DocumentItem> docs = DigitalOceanKnowledgeBaseService.listAppDocuments();
            // Refresh preparing items from detail endpoint (list payload can lag).
            for (DigitalOceanKnowledgeBaseService.DocumentItem doc : docs) {
                if (doc.isPreparing == true) {
                    try {
                        DigitalOceanKnowledgeBaseService.IndexingStatus status = DigitalOceanKnowledgeBaseService.getIndexingStatus(
                            doc.id
                        );
                        applyStatus(doc, status);
                    } catch (Exception e) {
                        // Keep list-derived status if detail refresh fails.
                    }
                }
            }

            WorkspaceState state = new WorkspaceState();
            state.documents = docs;
            state.readyDocuments = new List<DigitalOceanKnowledgeBaseService.DocumentItem>();
            state.pendingDocuments = new List<DigitalOceanKnowledgeBaseService.DocumentItem>();
            for (DigitalOceanKnowledgeBaseService.DocumentItem doc : docs) {
                if (doc.isReady == true) {
                    state.readyDocuments.add(doc);
                } else {
                    state.pendingDocuments.add(doc);
                }
            }
            state.selectedDocumentId = resolveSelectedId(selectedDocumentId, state.readyDocuments);
            return state;
        } catch (DigitalOceanKnowledgeBaseService.DigitalOceanKnowledgeBaseException e) {
            throw new AuraHandledException(e.getMessage());
        } catch (Exception e) {
            throw new AuraHandledException(e.getMessage());
        }
    }

    @AuraEnabled
    public static IngestResult ingestUploadedFile(Id contentDocumentId) {
        if (contentDocumentId == null) {
            throw new AuraHandledException('contentDocumentId is required.');
        }

        ContentVersion cv = [
            SELECT Title, PathOnClient, FileExtension, ContentSize
            FROM ContentVersion
            WHERE ContentDocumentId = :contentDocumentId AND IsLatest = TRUE
            LIMIT 1
        ];
        String fileName = resolveFileName(cv);
        String kbName = 'sf-kb-' + Datetime.now().format('yyyyMMdd-HHmmss');
        String projectId = resolveProjectId();

        try {
            DigitalOceanKnowledgeBaseService.CreateKbResult created = DigitalOceanKnowledgeBaseService.ingestContentDocumentToNewKnowledgeBase(
                kbName,
                projectId,
                contentDocumentId
            );

            IngestResult out = new IngestResult();
            out.knowledgeBaseUuid = created.knowledgeBaseUuid;
            out.knowledgeBaseName = created.name;
            out.fileName = fileName;
            out.contentDocumentDeleted = deleteContentDocument(contentDocumentId);
            return out;
        } catch (DigitalOceanKnowledgeBaseService.DigitalOceanKnowledgeBaseException e) {
            throw new AuraHandledException(e.getMessage());
        } catch (Exception e) {
            throw new AuraHandledException(e.getMessage());
        }
    }

    @AuraEnabled
    public static AskResult askQuestion(String knowledgeBaseUuid, String question) {
        if (String.isBlank(question)) {
            throw new AuraHandledException('question is required.');
        }
        try {
            DigitalOceanKnowledgeBaseService.AnswerResult answered = DigitalOceanKnowledgeBaseService.answerFromKnowledgeBase(
                knowledgeBaseUuid,
                question,
                null,
                null
            );
            AskResult out = new AskResult();
            out.question = answered.question;
            out.answer = answered.answer;
            out.model = answered.model;
            out.chunkCount = answered.retrieveResult == null || answered.retrieveResult.chunks == null
                ? 0
                : answered.retrieveResult.chunks.size();
            return out;
        } catch (DigitalOceanKnowledgeBaseService.DigitalOceanKnowledgeBaseException e) {
            throw new AuraHandledException(e.getMessage());
        } catch (Exception e) {
            throw new AuraHandledException(e.getMessage());
        }
    }

    private static void applyStatus(
        DigitalOceanKnowledgeBaseService.DocumentItem doc,
        DigitalOceanKnowledgeBaseService.IndexingStatus status
    ) {
        doc.isReady = status.isComplete == true;
        doc.isFailed = status.isFailed == true;
        doc.isPreparing = !doc.isReady && !doc.isFailed;
        if (doc.isReady) {
            doc.statusKey = 'ready';
            doc.statusLabel = 'Ready';
            doc.progressPercent = 100;
            doc.cssClass = 'doc-row doc-ready';
        } else if (doc.isFailed) {
            doc.statusKey = 'failed';
            doc.statusLabel = 'Failed';
            doc.progressPercent = 0;
            doc.cssClass = 'doc-row doc-failed';
        } else {
            doc.statusKey = 'preparing';
            doc.statusLabel = 'Preparing';
            if (
                status.totalDatasources != null &&
                status.totalDatasources > 0 &&
                status.completedDatasources != null
            ) {
                Decimal ratio = Decimal.valueOf(status.completedDatasources) /
                    Decimal.valueOf(status.totalDatasources);
                doc.progressPercent = Integer.valueOf(Math.min(95, Math.round(50 + ratio * 45)));
            } else {
                doc.progressPercent = doc.progressPercent == null ? 55 : doc.progressPercent;
            }
            doc.cssClass = 'doc-row doc-preparing';
        }
    }

    private static String resolveSelectedId(
        String selectedDocumentId,
        List<DigitalOceanKnowledgeBaseService.DocumentItem> readyDocuments
    ) {
        if (!String.isBlank(selectedDocumentId)) {
            for (DigitalOceanKnowledgeBaseService.DocumentItem doc : readyDocuments) {
                if (doc.id == selectedDocumentId) {
                    return selectedDocumentId;
                }
            }
        }
        return readyDocuments.isEmpty() ? null : readyDocuments[0].id;
    }

    private static String resolveProjectId() {
        DigitalOcean_Config__mdt config = DigitalOcean_Config__mdt.getInstance(CONFIG_DEVELOPER_NAME);
        String projectId = config == null ? null : config.Project_Id__c;
        if (String.isBlank(projectId)) {
            throw new AuraHandledException(
                'Set Custom Metadata DigitalOcean_Config.Default Project Id to your DigitalOcean project UUID.'
            );
        }
        return projectId;
    }

    private static String resolveFileName(ContentVersion cv) {
        String fileName = cv.Title;
        if (String.isBlank(fileName) && !String.isBlank(cv.PathOnClient)) {
            fileName = cv.PathOnClient.substringAfterLast('/');
            if (String.isBlank(fileName)) {
                fileName = cv.PathOnClient;
            }
        }
        if (String.isBlank(fileName)) {
            return 'upload.bin';
        }
        if (!String.isBlank(cv.FileExtension) && !fileName.contains('.')) {
            return fileName + '.' + cv.FileExtension;
        }
        return fileName;
    }

    private static Boolean deleteContentDocument(Id contentDocumentId) {
        List<ContentDocument> docs = [
            SELECT Id
            FROM ContentDocument
            WHERE Id = :contentDocumentId
            LIMIT 1
        ];
        if (docs.isEmpty()) {
            return true;
        }
        delete docs;
        return true;
    }
}
