/**
 * Aura-enabled facade for the App Platform KB Chat LWC.
 *
 * Apex callouts use External Service stubs generated from the App Platform OpenAPI.
 * Agent turns stream from the browser with a short-lived browserToken (not via Apex).
 */
public with sharing class DigitalOceanAppPlatformKbChatController {
    public class DocumentItem {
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
        public Boolean isReady;
    }

    public class WorkspaceState {
        @AuraEnabled
        public List<DocumentItem> readyDocuments;
        @AuraEnabled
        public String selectedDocumentId;
    }

    public class AgentSession {
        @AuraEnabled
        public String sessionId;
        @AuraEnabled
        public String browserToken;
        @AuraEnabled
        public String publicBaseUrl;
        @AuraEnabled
        public String knowledgeBaseUuid;
    }

    @AuraEnabled
    public static WorkspaceState getWorkspace(String selectedDocumentId) {
        try {
            ExternalService.DigitalOceanAppPlatformKbChat.listDocuments_Response res = new ExternalService.DigitalOceanAppPlatformKbChat()
                .listDocuments();
            assertOk(res.responseCode, 'listDocuments');

            List<DocumentItem> ready = new List<DocumentItem>();
            List<ExternalService.DigitalOceanAppPlatformKbChat_DocumentItem> docs = res.Code200 == null
                ? null
                : res.Code200.documents;
            if (docs != null) {
                for (ExternalService.DigitalOceanAppPlatformKbChat_DocumentItem row : docs) {
                    DocumentItem item = new DocumentItem();
                    item.id = row.id;
                    item.title = row.title;
                    item.knowledgeBaseName = row.knowledgeBaseName;
                    item.createdAt = row.createdAt;
                    item.createdAtLabel = row.createdAtLabel;
                    item.statusKey = row.statusKey;
                    item.statusLabel = row.statusLabel;
                    item.isReady = row.isReady == true;
                    ready.add(item);
                }
            }

            WorkspaceState state = new WorkspaceState();
            state.readyDocuments = ready;
            state.selectedDocumentId = resolveSelectedId(selectedDocumentId, ready);
            return state;
        } catch (ExternalService.DigitalOceanAppPlatformKbChat.listDocuments_ResponseException e) {
            throw esFailure('listDocuments', e.responseCode, e.defaultResponse);
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            throw new AuraHandledException(e.getMessage());
        }
    }

    /**
     * Create an App Platform agent session for streaming chat from the LWC.
     */
    @AuraEnabled
    public static AgentSession createAgentSession(String knowledgeBaseUuid) {
        if (String.isBlank(knowledgeBaseUuid)) {
            throw new AuraHandledException('knowledgeBaseUuid is required.');
        }
        try {
            ExternalService.DigitalOceanAppPlatformKbChat_CreateSessionRequest body = new ExternalService.DigitalOceanAppPlatformKbChat_CreateSessionRequest();
            body.knowledgeBaseUuid = knowledgeBaseUuid;

            ExternalService.DigitalOceanAppPlatformKbChat.createSession_Request req = new ExternalService.DigitalOceanAppPlatformKbChat.createSession_Request();
            req.body = body;

            ExternalService.DigitalOceanAppPlatformKbChat.createSession_Response res = new ExternalService.DigitalOceanAppPlatformKbChat()
                .createSession(req);
            assertOk(res.responseCode, 'createSession');

            ExternalService.DigitalOceanAppPlatformKbChat_CreateSessionResponse payload = res.Code200;
            if (payload == null || String.isBlank(payload.sessionId) || String.isBlank(payload.browserToken)) {
                throw new AuraHandledException('App Platform session response missing sessionId/browserToken.');
            }

            AgentSession out = new AgentSession();
            out.sessionId = payload.sessionId;
            out.browserToken = payload.browserToken;
            out.publicBaseUrl = payload.publicBaseUrl;
            out.knowledgeBaseUuid = payload.knowledgeBaseUuid;
            return out;
        } catch (ExternalService.DigitalOceanAppPlatformKbChat.createSession_ResponseException e) {
            throw esFailure('createSession', e.responseCode, e.defaultResponse);
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            throw new AuraHandledException(e.getMessage());
        }
    }

    private static void assertOk(Integer responseCode, String label) {
        if (responseCode != null && (responseCode < 200 || responseCode >= 300)) {
            throw new AuraHandledException(label + ' failed HTTP ' + responseCode);
        }
    }

    private static AuraHandledException esFailure(String label, Integer responseCode, String detail) {
        return new AuraHandledException(
            label + ' failed HTTP ' + responseCode + (String.isBlank(detail) ? '' : ': ' + detail)
        );
    }

    private static String resolveSelectedId(String selectedDocumentId, List<DocumentItem> readyDocuments) {
        if (!String.isBlank(selectedDocumentId)) {
            for (DocumentItem doc : readyDocuments) {
                if (doc.id == selectedDocumentId) {
                    return selectedDocumentId;
                }
            }
        }
        return readyDocuments.isEmpty() ? null : readyDocuments[0].id;
    }
}
