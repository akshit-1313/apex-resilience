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
 * - Do DML last, once nothing else can fail. A failed attempt is recorded in the same transaction,
 *   so DML the handler did before failing is committed, not rolled back, and a retry repeats it.
 *   The dispatcher can't set a savepoint around the handler: a callout after a savepoint is not
 *   allowed. If DML must come before something that can fail, make it safe to repeat, for example
 *   an upsert on an external ID.
 * - The implementing class needs a public no-argument constructor: it is created with
 *   Type.forName(request.Handler__c).newInstance().
 * - To give the receiver an idempotency key, send Name and PayloadRevision__c together: retries keep
 *   both, and a replay with a corrected payload changes the revision.
 * - To support Rebuild & Replay, also implement IntegrationPayloadBuilder.
 */
public interface IntegrationRequestHandler {
  /**
   * @description Does the work for one attempt of a request.
   * @param request the request, with its Name, Integration__c, Payload__c, PayloadRevision__c,
   * SourceRecordId__c and Attempts__c
   * @return null on success; otherwise the failure, for the dispatcher to classify
   */
  IntegrationFailure handle(IntegrationRequest__c request);
}
