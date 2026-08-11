// Retrieve + answer against a DigitalOcean Knowledge Base from Apex.
//
// Prerequisites: DigitalOcean_KB + DigitalOcean_Inference Named Credentials,
// DigitalOcean_KB_Access permission set, and an indexed KB UUID.
//
// Run:
//   QUESTION='…' ./bin/kb-apex.sh query
//   # or: KB_UUID=… QUESTION='…' ./bin/kb-apex.sh query

// --- filled by ./bin/kb-apex.sh (or set KB_UUID= / QUESTION=) ---
String knowledgeBaseUuid = '';
String question = 'What is this document about?';
Integer numResults = 12;
String model = DigitalOceanKnowledgeBaseService.DEFAULT_CHAT_MODEL;
// --------------------------------------------------------------

DigitalOceanKnowledgeBaseService.AnswerResult result =
    DigitalOceanKnowledgeBaseService.answerFromKnowledgeBase(
        knowledgeBaseUuid,
        question,
        model,
        numResults
    );

System.debug('question=' + result.question);
System.debug('model=' + result.model);
System.debug(
    'chunks=' +
    (result.retrieveResult == null || result.retrieveResult.chunks == null
        ? 0
        : result.retrieveResult.chunks.size())
);
System.debug('answer=\n' + result.answer);
