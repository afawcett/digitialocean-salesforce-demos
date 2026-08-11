// Submit a DigitalOcean Batch Inference job for unprocessed Customer_Feedback__c.
// Requires Named Credential DigitalOcean_Inference (Token principal populated).
//
//   ./bin/batch-apex.sh submit
//   # or: sf apex run --file scripts/apex/batch_submit.apex

DigitalOceanBatchService.SubmitResult result = DigitalOceanBatchService.submitFeedbackBatch();
System.debug('fileId=' + result.fileId);
System.debug('batchId=' + result.batchId);
System.debug('requestId=' + result.requestId);
System.debug('status=' + result.status);
System.debug('products=' + result.productCount + ' feedbackRows=' + result.feedbackCount);
System.debug('Next: ./bin/batch-apex.sh poll');
