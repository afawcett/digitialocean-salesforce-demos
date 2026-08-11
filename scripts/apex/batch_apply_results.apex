// Download completed batch output, update Product2 fields, insert Tasks,
// and mark Customer_Feedback__c.Processed__c = true.
//
//   ./bin/batch-apex.sh apply
//   # or: sf apex run --file scripts/apex/batch_apply_results.apex

DigitalOceanBatchService.ApplyResult result = DigitalOceanBatchService.applyResults();
System.debug('batchId=' + result.batchId);
System.debug('productsUpdated=' + result.productsUpdated);
System.debug('tasksCreated=' + result.tasksCreated);
System.debug('feedbackMarkedProcessed=' + result.feedbackMarkedProcessed);
