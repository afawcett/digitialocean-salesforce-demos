// Ingest an existing Salesforce File (ContentDocument) into a new DigitalOcean KB.
// Prefer the Ask Documents LWC for the happy path; this script is the CLI alternative.
//
// Prerequisites:
//   1. Deploy force-app + configure DigitalOcean credentials
//   2. Upload a PDF: ./bin/kb-apex.sh upload /path/to/your.pdf
//
// Run:
//   ./bin/kb-apex.sh ingest

// --- edit these if needed ---
Id contentDocumentId = null;
String projectId = null; // null → DigitalOcean_Config.Default.Project_Id__c
String kbName = 'sf-do-sample-kb';
// ---------------------------

if (projectId == null) {
    DigitalOcean_Config__mdt cfg = DigitalOcean_Config__mdt.getInstance('Default');
    if (cfg == null || String.isBlank(cfg.Project_Id__c)) {
        throw new CalloutException(
            'Set projectId in this script, or DigitalOcean_Config.Default.Project_Id__c'
        );
    }
    projectId = cfg.Project_Id__c;
}

if (contentDocumentId == null) {
    List<ContentDocument> docs = [
        SELECT Id, Title, ContentSize
        FROM ContentDocument
        WHERE Title LIKE 'sample%'
        ORDER BY CreatedDate DESC
        LIMIT 1
    ];
    if (docs.isEmpty()) {
        throw new CalloutException(
            'Upload a PDF first: ./bin/kb-apex.sh upload /path/to/your.pdf'
        );
    }
    contentDocumentId = docs[0].Id;
    System.debug(
        'Using ContentDocument ' +
        contentDocumentId +
        ' title=' +
        docs[0].Title +
        ' size=' +
        docs[0].ContentSize
    );
}

DigitalOceanKnowledgeBaseService.CreateKbResult created =
    DigitalOceanKnowledgeBaseService.ingestContentDocumentToNewKnowledgeBase(
        kbName,
        projectId,
        contentDocumentId
    );

System.debug('KB uuid=' + created.knowledgeBaseUuid);
System.debug('KB name=' + created.name);
System.debug('KB region=' + created.region);
System.debug('KB databaseId=' + created.databaseId);
System.debug('Next: ./bin/kb-apex.sh poll  (uuid saved to .kb.json by the CLI wrapper)');
