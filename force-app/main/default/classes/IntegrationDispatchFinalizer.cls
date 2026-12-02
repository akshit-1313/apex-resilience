/**
 * @description The Transaction Finalizer of IntegrationDispatchJob. It runs after the job in its
 * own transaction, whether the job succeeded or died.
 *
 * - If the job died with an uncaught exception, including a LimitException (which Apex can't
 *   catch), the job's work was rolled back, so the Finalizer records the attempt itself, as an
 *   APEX_EXCEPTION failure. This is the only place a LimitException can be seen.
 * - Then, if the request is Queued and no job owns it, it enqueues the next attempt, when that is
 *   due within 10 minutes. Later attempts, and anything it can't enqueue (the chain is too deep,
 *   or the org's limits are reached), are left to the sweeper, which is the source of truth.
 *
 * The docs warn a Finalizer can fail to run; the sweeper recovers those requests as orphans.
 */
public inherited sharing class IntegrationDispatchFinalizer implements Finalizer {
  private final Id requestId;
  private final String token;

  /**
   * @description Creates the Finalizer for one job.
   * @param requestId the job's request
   * @param token the job's dispatch token
   */
  public IntegrationDispatchFinalizer(Id requestId, String token) {
    this.requestId = requestId;
    this.token = token;
  }

  /**
   * @description Records a job that died, then enqueues the next attempt if one is due soon.
   * @param context the Finalizer context, with the job's result and exception
   */
  public void execute(FinalizerContext context) {
    handle(context.getResult(), context.getException());
  }

  // FinalizerContext can't be constructed in a test, so the logic takes its two values.
  @TestVisible
  private void handle(ParentJobResult result, Exception error) {
    IntegrationRequest__c request = IntegrationDispatcher.load(requestId);
    if (request == null) {
      return;
    }
    if (
      result == ParentJobResult.UNHANDLED_EXCEPTION &&
      IntegrationRequests.isOwnedBy(request, token)
    ) {
      new IntegrationDispatcher()
        .recordOutcome(
          request,
          IntegrationFailure.fromException(request.Integration__c, error)
        );
      request = IntegrationDispatcher.load(requestId);
    }
    if (
      request.Status__c == IntegrationDispatcher.QUEUED &&
      request.DispatchToken__c == null
    ) {
      IntegrationRequests.dispatch(new List<IntegrationRequest__c>{ request });
    }
  }
}
