// Single GET of DO KB status / last_indexing_job via Apex Named Credential.
// Re-run from CLI until isComplete (no sleep loop in Apex).
//
//   ./bin/kb-apex.sh poll
//   # or: KB_UUID=… ./bin/kb-apex.sh poll

// --- filled by ./bin/kb-apex.sh (or set KB_UUID=) ---
String knowledgeBaseUuid = '';
// ----------------------------------------------------

DigitalOceanKnowledgeBaseService.IndexingStatus st =
    DigitalOceanKnowledgeBaseService.getIndexingStatus(knowledgeBaseUuid);

System.debug('uuid=' + st.knowledgeBaseUuid);
System.debug('name=' + st.name);
System.debug('databaseStatus=' + st.databaseStatus);
System.debug('jobStatus=' + st.jobStatus);
System.debug('jobPhase=' + st.jobPhase);
System.debug('dsJobStatus=' + st.dataSourceJobStatus);
System.debug('tokens=' + st.tokens);
System.debug(
    'datasources=' + st.completedDatasources + '/' + st.totalDatasources
);
System.debug('startedAt=' + st.startedAt);
System.debug('finishedAt=' + st.finishedAt);
System.debug('isComplete=' + st.isComplete);
System.debug('isFailed=' + st.isFailed);
