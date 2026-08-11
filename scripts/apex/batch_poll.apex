// Poll the latest (or stamped) DigitalOcean batch job once.
// Re-run until status=completed, then run batch_apply_results.apex.
//
//   ./bin/batch-apex.sh poll
//   # or: sf apex run --file scripts/apex/batch_poll.apex

DigitalOceanBatchService.PollResult result = DigitalOceanBatchService.pollBatch();
System.debug('batchId=' + result.batchId);
System.debug('status=' + result.status);
System.debug(
    'counts completed=' +
    result.completed +
    ' failed=' +
    result.failed +
    ' total=' +
    result.total
);
System.debug('resultAvailable=' + result.resultAvailable);
if (result.status == 'completed') {
    System.debug('Ready: ./bin/batch-apex.sh apply');
} else if (result.status == 'failed') {
    System.debug('FAILED: ' + result.errorMessage);
} else {
    System.debug('Still running — re-run this script later (batch SLA up to 24h).');
}
