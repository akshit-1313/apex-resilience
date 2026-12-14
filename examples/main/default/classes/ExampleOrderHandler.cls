/**
 * @description Example handler, not part of the package: sends an order to an ERP through the Named
 * Credential ExampleOrders. Copy it as a starting point for your own.
 *
 * Submit a won Opportunity as an order like this:
 *   IntegrationRequests.submit(new IntegrationRequest__c(
 *     Integration__c = 'Example_Orders',
 *     Handler__c = 'ExampleOrderHandler',
 *     Payload__c = ExampleOrderHandler.orderJson(opportunity),
 *     SourceRecordId__c = opportunity.Id,
 *     IdempotencyKey__c = 'ORDER-' + opportunity.Id
 *   ));
 *
 * What it shows:
 * - Report a non-2xx response as a failure: Apex doesn't throw for one.
 * - Let a CalloutException propagate: the dispatcher captures and classifies it.
 * - Send the request number and payload revision as an Idempotency-Key header, such as
 *   IR-000042-r0. It stays the same on every retry, so a receiver that honours the header processes
 *   the order once even if a retry follows a timeout after the order was actually received. A
 *   replay with a corrected payload gets a new revision, so the receiver doesn't answer the
 *   corrected order with its stored answer for the old one.
 * - Rebuild payloads from the Opportunity (IntegrationPayloadBuilder), so after someone fixes the
 *   Opportunity, Rebuild & Replay sends the corrected order without hand-editing JSON.
 * - The ExampleMaterialMissing override rule (examples/.../customMetadata) makes this
 *   integration's "Material does not exist" 500 TERMINAL instead of RETRYABLE.
 */
public with sharing class ExampleOrderHandler implements IntegrationRequestHandler, IntegrationPayloadBuilder {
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
    call.setHeader('Idempotency-Key', idempotencyKey(request));
    call.setTimeout(20000);
    call.setBody(request.Payload__c);
    HttpResponse response = new Http().send(call);
    return response.getStatusCode() < 300
      ? null
      : IntegrationFailure.fromResponse(request.Integration__c, response);
  }

  /**
   * @description Builds fresh order payloads from the Opportunities, as the person rebuilding: the
   * class is with sharing and the query runs in user mode.
   * @param sourceRecordIds the requests' Opportunities
   * @return the order JSON for each Opportunity that still exists
   */
  public Map<Id, String> buildPayloads(Set<Id> sourceRecordIds) {
    Map<Id, String> payloads = new Map<Id, String>();
    for (Opportunity opportunity : [
      SELECT Id, Name, Amount
      FROM Opportunity
      WHERE Id IN :sourceRecordIds
      WITH USER_MODE
    ]) {
      payloads.put(opportunity.Id, orderJson(opportunity));
    }
    return payloads;
  }

  /**
   * @description The order an Opportunity becomes: used both to submit and to rebuild.
   * @param opportunity the Opportunity, with its Name and Amount
   * @return the order as JSON
   */
  public static String orderJson(Opportunity opportunity) {
    return JSON.serialize(
      new Map<String, Object>{
        'orderNumber' => opportunity.Name,
        'amount' => opportunity.Amount
      }
    );
  }

  /**
   * @description The receiver's idempotency key: the request number and the payload revision.
   * @param request the request
   * @return for example IR-000042-r0
   */
  public static String idempotencyKey(IntegrationRequest__c request) {
    Integer revision = request.PayloadRevision__c == null
      ? 0
      : request.PayloadRevision__c.intValue();
    return request.Name + '-r' + revision;
  }
}
