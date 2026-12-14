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
 * Rebuild & replay first rebuilds each payload from the request's SourceRecordId__c through its
 * handler's IntegrationPayloadBuilder (ADR 012). Either way, PayloadRevision__c goes up when the
 * payload to send differs from what the latest attempt sent.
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
  @TestVisible
  private static final String NOT_REPLAYABLE = 'Skipped: only Needs Attention and Dead-lettered requests are replayed, and only by a user who can edit them.';
  @TestVisible
  private static final String NO_SOURCE = 'Skipped: SourceRecordId__c is blank or not a record Id, so there is nothing to rebuild from.';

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
    return replayWith(replayable(requestIds), new Map<Id, String>());
  }

  /**
   * @description Rebuilds each request's payload from its source record, through its handler's
   * IntegrationPayloadBuilder, then replays the requests that got a payload. A request that can't
   * be rebuilt is skipped and reported, never sent with its old payload.
   * @param requestIds the requests' Ids
   * @return why each skipped request was skipped; the requests not in it were replayed
   */
  public static Map<Id, String> rebuildAndReplay(Set<Id> requestIds) {
    Map<Id, String> skipped = new Map<Id, String>();
    List<IntegrationRequest__c> requests = replayable(requestIds);
    Set<Id> found = new Map<Id, IntegrationRequest__c>(requests).keySet();
    for (Id requestId : requestIds) {
      if (!found.contains(requestId)) {
        skipped.put(requestId, NOT_REPLAYABLE);
      }
    }
    Map<Id, String> payloads = rebuiltPayloads(requests, skipped);
    List<IntegrationRequest__c> rebuilt = new List<IntegrationRequest__c>();
    for (IntegrationRequest__c request : requests) {
      if (payloads.containsKey(request.Id)) {
        rebuilt.add(request);
      }
    }
    replayWith(rebuilt, payloads);
    return skipped;
  }

  // Groups the requests by handler, so each builder is called once with all its source records.
  private static Map<Id, String> rebuiltPayloads(
    List<IntegrationRequest__c> requests,
    Map<Id, String> skipped
  ) {
    Map<String, List<IntegrationRequest__c>> byHandler = new Map<String, List<IntegrationRequest__c>>();
    for (IntegrationRequest__c request : requests) {
      if (sourceId(request) == null) {
        skipped.put(request.Id, NO_SOURCE);
        continue;
      }
      if (!byHandler.containsKey(request.Handler__c)) {
        byHandler.put(request.Handler__c, new List<IntegrationRequest__c>());
      }
      byHandler.get(request.Handler__c).add(request);
    }
    Map<Id, String> payloads = new Map<Id, String>();
    for (String handlerName : byHandler.keySet()) {
      payloads.putAll(build(handlerName, byHandler.get(handlerName), skipped));
    }
    return payloads;
  }

  // The builder is subscriber code, so anything it throws skips its requests instead of rolling
  // back the whole rebuild. (A LimitException can't be caught, and does roll it back.)
  private static Map<Id, String> build(
    String handlerName,
    List<IntegrationRequest__c> requests,
    Map<Id, String> skipped
  ) {
    Map<Id, String> payloads = new Map<Id, String>();
    Map<Id, String> built;
    try {
      built = builderFor(handlerName).buildPayloads(sourceIds(requests));
    } catch (Exception failed) {
      for (IntegrationRequest__c request : requests) {
        skipped.put(
          request.Id,
          'Skipped: ' + failed.getTypeName() + ': ' + failed.getMessage()
        );
      }
      return payloads;
    }
    for (IntegrationRequest__c request : requests) {
      String payload = built?.get(sourceId(request));
      if (String.isBlank(payload)) {
        skipped.put(
          request.Id,
          'Skipped: no payload was built from source record ' +
            request.SourceRecordId__c +
            '; it may have been deleted.'
        );
      } else {
        payloads.put(request.Id, payload);
      }
    }
    return payloads;
  }

  private static IntegrationPayloadBuilder builderFor(String handlerName) {
    Object handler = IntegrationDispatcher.newHandler(handlerName);
    if (handler instanceof IntegrationPayloadBuilder) {
      return (IntegrationPayloadBuilder) handler;
    }
    throw new ReplayException(
      'Handler ' +
        handlerName +
        ' does not implement IntegrationPayloadBuilder, so it cannot rebuild payloads.'
    );
  }

  private static Set<Id> sourceIds(List<IntegrationRequest__c> requests) {
    Set<Id> ids = new Set<Id>();
    for (IntegrationRequest__c request : requests) {
      ids.add(sourceId(request));
    }
    return ids;
  }

  // Null when SourceRecordId__c is blank or not a record Id: submit() rejects a bad value, but
  // the field can be edited afterwards.
  private static Id sourceId(IntegrationRequest__c request) {
    if (String.isBlank(request.SourceRecordId__c)) {
      return null;
    }
    try {
      return Id.valueOf(request.SourceRecordId__c);
    } catch (StringException notAnId) {
      return null;
    }
  }

  private static List<IntegrationRequest__c> replayable(Set<Id> requestIds) {
    return [
      SELECT
        Id,
        Integration__c,
        Handler__c,
        Payload__c,
        PayloadRevision__c,
        SourceRecordId__c,
        MaxAttempts__c,
        Replays__c
      FROM IntegrationRequest__c
      WHERE Id IN :requestIds AND Status__c IN :REPLAYABLE
      WITH SYSTEM_MODE
    ];
  }

  // A rebuilt request gets its new payload. Either way the payload revision goes up when the
  // payload to send differs from what the latest attempt sent (see revisionFor).
  private static Integer replayWith(
    List<IntegrationRequest__c> requests,
    Map<Id, String> newPayloads
  ) {
    Map<Id, String> lastSent = lastSentPayloads(requests);
    List<IntegrationRequest__c> replayed = new List<IntegrationRequest__c>();
    Datetime now = System.now();
    for (IntegrationRequest__c request : requests) {
      IntegrationRequest__c restarted = new IntegrationRequest__c(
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
      );
      String payload = request.Payload__c;
      if (newPayloads.containsKey(request.Id)) {
        payload = newPayloads.get(request.Id);
        restarted.Payload__c = payload;
      }
      restarted.PayloadRevision__c = revisionFor(request, payload, lastSent);
      replayed.add(restarted);
    }
    Database.update(replayed, AccessLevel.SYSTEM_MODE);
    IntegrationRequests.dispatchLeavingHeadroom(replayed);
    return replayed.size();
  }

  // The payload each request's latest attempt ran with. A request from before 0.2.0 has no
  // attempt rows, so it has no entry.
  private static Map<Id, String> lastSentPayloads(
    List<IntegrationRequest__c> requests
  ) {
    Map<Id, String> lastSent = new Map<Id, String>();
    for (IntegrationAttempt__c attempt : [
      SELECT Request__c, Payload__c
      FROM IntegrationAttempt__c
      WHERE Request__c IN :requests AND IsLatest__c = TRUE
      WITH SYSTEM_MODE
    ]) {
      lastSent.put(attempt.Request__c, attempt.Payload__c);
    }
    return lastSent;
  }

  /**
   * @description The payload revision a replayed request is sent with: one more when the payload
   * isn't exactly what the latest attempt sent, so a handler that sends Name and revision as the
   * receiver's idempotency key gets a new key for a new body, and the same key for the same body.
   * With no attempt history the payload can't be shown to be the same, so it counts as new.
   * Compared with equals(): Apex's == on strings ignores case, and a payload's case matters.
   * @param request the request as it was before the replay
   * @param payload the payload it will be sent with
   * @param lastSent the payload each request's latest attempt ran with
   * @return the revision
   */
  @TestVisible
  private static Integer revisionFor(
    IntegrationRequest__c request,
    String payload,
    Map<Id, String> lastSent
  ) {
    Integer revision = count(request.PayloadRevision__c);
    if (!lastSent.containsKey(request.Id)) {
      return revision + 1;
    }
    String sent = lastSent.get(request.Id);
    Boolean same = payload == null ? sent == null : payload.equals(sent);
    return same ? revision : revision + 1;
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
