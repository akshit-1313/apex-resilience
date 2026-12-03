/**
 * @description Example handler, not part of the package: sends an order to an ERP through the Named
 * Credential ExampleOrders. Copy it as a starting point for your own.
 *
 * Submit an order like this:
 *   IntegrationRequests.submit(new IntegrationRequest__c(
 *     Integration__c = 'Example_Orders',
 *     Handler__c = 'ExampleOrderHandler',
 *     Payload__c = JSON.serialize(order),
 *     IdempotencyKey__c = 'ORDER-' + order.Id
 *   ));
 *
 * What it shows:
 * - Report a non-2xx response as a failure: Apex doesn't throw for one.
 * - Let a CalloutException propagate: the dispatcher captures and classifies it.
 * - Send the request number as an Idempotency-Key header. It stays the same on every retry, so a
 *   receiver that honours the header processes the order once even if a retry follows a timeout
 *   after the order was actually received.
 * - The ExampleMaterialMissing override rule (examples/.../customMetadata) makes this
 *   integration's "Material does not exist" 500 TERMINAL instead of RETRYABLE.
 */
public with sharing class ExampleOrderHandler implements IntegrationRequestHandler {
  /**
   * @description Posts the order and reports a non-2xx response as a failure.
   * @param request the request; Payload__c is the order as JSON
   * @return null when the ERP accepted the order; otherwise the failure
   */
  public IntegrationFailure handle(IntegrationRequest__c request) {
    HttpRequest call = new HttpRequest();
    call.setEndpoint('callout:ExampleOrders/orders');
    call.setMethod('POST');
    call.setHeader('Content-Type', 'application/json');
    call.setHeader('Idempotency-Key', request.Name);
    call.setTimeout(20000);
    call.setBody(request.Payload__c);
    HttpResponse response = new Http().send(call);
    return response.getStatusCode() < 300
      ? null
      : IntegrationFailure.fromResponse(request.Integration__c, response);
  }
}
