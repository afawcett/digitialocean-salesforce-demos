// Invoke DigitalOcean Functions accountCount via External Service.
// Function authenticates to this org with JWT Bearer (External Client App)
// and returns SELECT COUNT() FROM Account (fetch REST, no AppLink).
//
//   ./bin/functions-apex.sh accounts
//   # or: sf apex run --file scripts/apex/account_count.apex --target-org sf-do-sample

ExternalService.DigitalOceanFunctions svc = new ExternalService.DigitalOceanFunctions();

try {
    ExternalService.DigitalOceanFunctions.accountCount_Response res = svc.accountCount();
    System.debug('responseCode=' + res.responseCode);
    System.debug('objectName=' + (res.Code200 == null ? null : res.Code200.objectName));
    System.debug('count=' + (res.Code200 == null ? null : res.Code200.count));
    System.debug('source=' + (res.Code200 == null ? null : res.Code200.source));
} catch (ExternalService.DigitalOceanFunctions.accountCount_ResponseException e) {
    System.debug('FAILED responseCode=' + e.responseCode);
    System.debug('FAILED defaultResponse=' + e.defaultResponse);
    System.debug('FAILED message=' + e.getMessage());
}
