/**
 * @description The work behind one IntegrationRequest__c, written by the subscriber: send the
 * payload to SAP, insert the records, and so on. The dispatcher calls it once per attempt.
 *
 * Contract:
 * - Return null when the work succeeded.
 * - Return a failure when it didn't, for example IntegrationFailure.fromResponse(...) for an HTTP
 *   error status. Non-2xx responses don't throw in Apex, so the handler must report them.
 * - Throwing is fine: a CalloutException, a DmlException or any other exception is captured and
 *   classified like a returned failure.
 * - Do any callout before any DML: Apex forbids a callout after DML in the same transaction. The
 *   dispatcher does no DML before calling the handler for the same reason.
 * - The implementing class needs a public no-argument constructor: it is created with
 *   Type.forName(request.Handler__c).newInstance().
 */
public interface IntegrationRequestHandler {
  /**
   * @description Does the work for one attempt of a request.
   * @param request the request, with its Integration__c, Payload__c, Attempts__c and Name
   * @return null on success; otherwise the failure, for the dispatcher to classify
   */
  IntegrationFailure handle(IntegrationRequest__c request);
}
