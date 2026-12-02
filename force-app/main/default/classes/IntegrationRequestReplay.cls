/**
 * @description Sends requests a person has dealt with through the ledger again: after fixing the
 * cause of a TERMINAL failure (NeedsAttention), or deciding a dead-lettered request should get
 * another chance. Callable from Flow, so an admin can add a list-view button or a record action
 * with no code.
 *
 * Only NeedsAttention and DeadLettered requests are replayed; anything else is skipped. A replayed
 * request starts over: Queued, due now, with its attempt, same-failure and dispatch counts reset.
 * Its last error and verdict stay until the next attempt replaces them, as a record of why it was
 * replayed.
 */
public inherited sharing class IntegrationRequestReplay {
  private static final Set<String> REPLAYABLE = new Set<String>{
    IntegrationDispatcher.NEEDS_ATTENTION,
    IntegrationDispatcher.DEAD_LETTERED
  };

  /**
   * @description Replays requests from Flow.
   * @param requestIds the requests' Ids
   */
  @InvocableMethod(
    label='Replay Integration Requests'
    description='Sends Needs Attention and Dead-lettered integration requests again, starting their attempts over.'
    category='apex-resilience'
  )
  public static void replayFromFlow(List<Id> requestIds) {
    replay(new Set<Id>(requestIds));
  }

  /**
   * @description Replays requests and dispatches them while enqueue capacity lasts; the sweeper
   * picks up the rest.
   * @param requestIds the requests' Ids
   * @return how many requests were replayed
   */
  public static Integer replay(Set<Id> requestIds) {
    List<IntegrationRequest__c> replayed = new List<IntegrationRequest__c>();
    Datetime now = System.now();
    for (IntegrationRequest__c request : [
      SELECT Id, Integration__c, Status__c, MaxAttempts__c
      FROM IntegrationRequest__c
      WHERE Id IN :requestIds AND Status__c IN :REPLAYABLE
      WITH SYSTEM_MODE
    ]) {
      replayed.add(
        new IntegrationRequest__c(
          Id = request.Id,
          Integration__c = request.Integration__c,
          MaxAttempts__c = request.MaxAttempts__c,
          Status__c = IntegrationDispatcher.QUEUED,
          NextAttemptAt__c = now,
          Attempts__c = 0,
          SameFailureCount__c = 0,
          FailureSignature__c = null,
          Dispatches__c = 0,
          DispatchToken__c = null,
          CompletedAt__c = null
        )
      );
    }
    Database.update(replayed, AccessLevel.SYSTEM_MODE);
    IntegrationRequests.dispatch(replayed);
    return replayed.size();
  }
}
