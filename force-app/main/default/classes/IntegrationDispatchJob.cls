/**
 * @description The Queueable that runs one attempt of one IntegrationRequest__c. It allows
 * callouts, attaches an IntegrationDispatchFinalizer first, and does nothing unless it still owns
 * the request's dispatch token: when two jobs hold the same request, only the most recently
 * enqueued one runs, and no row lock is needed.
 *
 * One request per job, so a LimitException kills one attempt of one request, and the Finalizer
 * knows exactly which request to record it on.
 */
public inherited sharing class IntegrationDispatchJob implements Queueable, Database.AllowsCallouts {
  private final Id requestId;
  private final String token;

  /**
   * @description Creates a job for one attempt.
   * @param requestId the request
   * @param token the dispatch token written to the request when this job was enqueued
   */
  public IntegrationDispatchJob(Id requestId, String token) {
    this.requestId = requestId;
    this.token = token;
  }

  /**
   * @description Runs the attempt if the request is still Queued and this job still owns it.
   * @param context the Queueable context
   */
  public void execute(QueueableContext context) {
    System.attachFinalizer(new IntegrationDispatchFinalizer(requestId, token));
    IntegrationRequest__c request = IntegrationDispatcher.load(requestId);
    if (IntegrationRequests.isOwnedBy(request, token)) {
      new IntegrationDispatcher().attempt(request);
    }
  }
}
