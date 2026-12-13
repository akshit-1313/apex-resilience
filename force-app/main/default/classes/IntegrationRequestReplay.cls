/**
 * @description Sends requests a person has dealt with through the ledger again: after fixing the
 * cause of a TERMINAL failure (NeedsAttention), or deciding a dead-lettered request should get
 * another chance. Callable from Flow, so an admin can add a list-view button or a record action
 * with no code.
 *
 * Only NeedsAttention and DeadLettered requests are replayed; anything else is skipped. A replayed
 * request starts over: Queued, due now, with its attempt and dispatch counts reset. Replays__c goes
 * up by one, which starts a new round of attempts: the earlier attempts stay as history, and the
 * old failure happening again counts as the first of its kind (ADR 011).
 *
 * Replay is a person acting on records, so unlike the library's bookkeeping it respects record
 * sharing: IntegrationRequest__c is Private, and a user replays only requests they can see and
 * edit. The IntegrationRequestAdmin permission set (View All, Modify All) lets them replay any.
 */
public inherited sharing class IntegrationRequestReplay {
  private static final Set<String> REPLAYABLE = new Set<String>{
    IntegrationDispatcher.NEEDS_ATTENTION,
    IntegrationDispatcher.DEAD_LETTERED
  };

  /**
   * @description Replays requests from Flow. Fails when none of them could be replayed, so the
   * person who clicked the button sees why instead of nothing happening.
   * @param requestIds the requests' Ids
   * @throws ReplayException if requests were given and none could be replayed
   */
  @InvocableMethod(
    label='Replay Integration Requests'
    description='Sends Needs Attention and Dead-lettered integration requests again, starting their attempts over.'
    category='apex-resilience'
  )
  public static void replayFromFlow(List<Id> requestIds) {
    Set<Id> ids = new Set<Id>(requestIds);
    ids.remove(null);
    if (!ids.isEmpty() && replay(ids) == 0) {
      throw new ReplayException(
        'None of the ' +
          ids.size() +
          ' requests could be replayed. Only Needs Attention and Dead-lettered requests are' +
          ' replayed, and only by a user who can edit them: the IntegrationRequestAdmin' +
          ' permission set gives access to every request.'
      );
    }
  }

  /**
   * @description Replays requests and dispatches them, leaving half the free enqueue slots for the
   * caller (IntegrationRequests.dispatchLeavingHeadroom); the sweeper picks up the rest.
   * @param requestIds the requests' Ids
   * @return how many requests were replayed
   */
  public static Integer replay(Set<Id> requestIds) {
    List<IntegrationRequest__c> replayed = new List<IntegrationRequest__c>();
    Datetime now = System.now();
    for (IntegrationRequest__c request : [
      SELECT Id, Integration__c, Status__c, MaxAttempts__c, Replays__c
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
          Replays__c = count(request.Replays__c) + 1,
          Dispatches__c = 0,
          DispatchToken__c = null,
          CompletedAt__c = null
        )
      );
    }
    Database.update(replayed, AccessLevel.SYSTEM_MODE);
    IntegrationRequests.dispatchLeavingHeadroom(replayed);
    return replayed.size();
  }

  private static Integer count(Decimal value) {
    return value == null ? 0 : value.intValue();
  }

  /**
   * @description Thrown by replayFromFlow when none of the requests could be replayed.
   */
  public class ReplayException extends Exception {
  }
}
