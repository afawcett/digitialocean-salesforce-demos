// Invoke DigitalOcean Functions hello via External Service.
//
//   ./bin/functions-apex.sh hello
//   # or: sf apex run --file scripts/apex/hello.apex --target-org sf-do-sample

ExternalService.DigitalOceanFunctions svc = new ExternalService.DigitalOceanFunctions();
String who = 'Salesforce';

// GET /hello?name=...
ExternalService.DigitalOceanFunctions.hello_Request getReq =
    new ExternalService.DigitalOceanFunctions.hello_Request();
getReq.name = who;

try {
    ExternalService.DigitalOceanFunctions.hello_Response getRes = svc.hello(getReq);
    System.debug('GET responseCode=' + getRes.responseCode);
    if (getRes.Code200 != null) {
        System.debug('GET message=' + getRes.Code200.message);
        System.debug('GET name=' + getRes.Code200.name);
        System.debug('GET source=' + getRes.Code200.source);
    }
} catch (ExternalService.DigitalOceanFunctions.hello_ResponseException e) {
    System.debug('GET FAILED responseCode=' + e.responseCode);
    System.debug('GET FAILED defaultResponse=' + e.defaultResponse);
    System.debug('GET FAILED message=' + e.getMessage());
}

// POST /hello  { "name": "..." }
ExternalService.DigitalOceanFunctions.helloPost_Request postReq =
    new ExternalService.DigitalOceanFunctions.helloPost_Request();
postReq.body = new ExternalService.DigitalOceanFunctions_HelloRequest();
postReq.body.name = who;

try {
    ExternalService.DigitalOceanFunctions.helloPost_Response postRes =
        svc.helloPost(postReq);
    System.debug('POST responseCode=' + postRes.responseCode);
    if (postRes.Code200 != null) {
        System.debug('POST message=' + postRes.Code200.message);
    }
} catch (ExternalService.DigitalOceanFunctions.helloPost_ResponseException e) {
    System.debug('POST FAILED responseCode=' + e.responseCode);
    System.debug('POST FAILED defaultResponse=' + e.defaultResponse);
    System.debug('POST FAILED message=' + e.getMessage());
}
