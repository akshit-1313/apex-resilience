/**
 * @description The entry point for sending work through apex-resilience: submit() records each
 * request on the IntegrationRequest__c ledger and dispatches it, and dispatch() enqueues the next
 * attempt of requests that are due.
 *
 * Example:
 *   IntegrationRequests.submit(new IntegrationRequest__c(
 *     Integration__c = 'SAP_PI_Orders',
 *     Handler__c = 'SapOrderHandler',
 *     Payload__c = JSON.serialize(order),
 *     IdempotencyKey__c = 'ORDER-' + order.Id
 *   ));
 *
 * Constraints that shape it:
 * - Enqueue capacity: 50 Queueables per synchronous transaction, 1 per asynchronous one, and going
 *   over throws a LimitException nobody can catch. submit() uses at most half the free slots (25
 *   of 50; none of 1), leaving the rest for the caller's own code. Requests it doesn't enqueue stay
 *   Queued for the sweeper instead of failing the caller.
 * - AsyncOptions.MinimumQueueableDelayInMinutes is at most 10, so an attempt due later is left to
 *   the sweeper.
 * - submit() does DML, so the caller can't make a callout after it in the same transaction.
 * - All ledger access is system mode: callers need no field access to the ledger.
 * - System mode skips object and field checks but not record sharing, and IntegrationRequest__c is
 *   Private. Lookups and updates of other users' requests (idempotency keys, bulkhead counts,
 *   dispatch tokens) go through the inner class Ledger, which ignores sharing.
 */
public inherited sharing class IntegrationRequests {
  @TestVisible
  private static final Integer MAX_QUEUEABLE_DELAY_MINUTES = 10;
  // A request enqueued this many times its attempt cap without finishing is in a dispatch loop.
  private static final Integer DISPATCHES_PER_ATTEMPT = 2;

  /**
   * @description Records one request and dispatches it.
   * @param request the request; Integration__c and Handler__c are required
   * @return the request's Id, or the existing request's Id if its IdempotencyKey__c was already used
   * @throws IllegalArgumentException if the request is invalid
   */
  public static Id submit(IntegrationRequest__c request) {
    return submit(new List<IntegrationRequest__c>{ request })[0];
  }

  /**
   * @description Records requests and dispatches them. A request whose IdempotencyKey__c was
   * already used, now or earlier, is not recorded again: its Id is the existing request's.
   * @param requests the requests; Integration__c and Handler__c are required on each
   * @return the Ids, in the same order as the requests
   * @throws IllegalArgumentException if any request is invalid; nothing is recorded then
   */
  public static List<Id> submit(List<IntegrationRequest__c> requests) {
    validate(requests);
    Map<String, Id> idsByKey = simulateConcurrentSubmit
      ? new Map<String, Id>()
      : existingIds(keysOf(requests));
    List<IntegrationRequest__c> toInsert = new List<IntegrationRequest__c>();
    Set<String> keysInThisCall = new Set<String>();
    for (IntegrationRequest__c request : requests) {
      String key = request.IdempotencyKey__c;
      if (
        key != null && (idsByKey.containsKey(key) || !keysInThisCall.add(key))
      ) {
        continue;
      }
      applyDefaults(request);
      toInsert.add(request);
    }
    insertNew(toInsert, idsByKey);
    for (IntegrationRequest__c inserted : toInsert) {
      // So a key repeated within this call maps to the request recorded for its first use.
      if (inserted.IdempotencyKey__c != null) {
        idsByKey.put(inserted.IdempotencyKey__c, inserted.Id);
      }
    }
    dispatchLeavingHeadroom(toInsert);

    List<Id> ids = new List<Id>();
    for (IntegrationRequest__c request : requests) {
      String key = request.IdempotencyKey__c;
      ids.add(
        key != null && idsByKey.containsKey(key)
          ? idsByKey.get(key)
          : request.Id
      );
    }
    return ids;
  }

  /**
   * @description Enqueues the next attempt of each request that is due within 10 minutes, while
   * enqueue capacity lasts and the integration's bulkhead (IntegrationPolicy__mdt.MaxConcurrent__c)
   * has room. Each enqueue writes a fresh dispatch token, so only that job may run
   * the attempt. A request already enqueued twice its attempt cap is dead-lettered instead.
   *
   * Uses every free enqueue slot, so it is for the library's own transactions: the Finalizer and
   * the sweeper. Code that runs in someone else's transaction uses dispatchLeavingHeadroom.
   * @param requests Queued requests, loaded with IntegrationDispatcher.load or the sweeper's query
   * @return how many jobs were enqueued
   */
  public static Integer dispatch(List<IntegrationRequest__c> requests) {
    return dispatch(requests, freeQueueableSlots());
  }

  /**
   * @description Like dispatch(), but uses at most half the free enqueue slots, rounded down: 25
   * of 50 in a synchronous transaction, and none of the 1 in an asynchronous one. Going over the
   * Queueable limit throws a LimitException, which can't be caught and rolls back the whole
   * transaction, so the library must not take the slots the caller's own code may still need.
   * submit() and replay use it; requests it doesn't enqueue wait for the sweeper.
   * @param requests Queued requests
   * @return how many jobs were enqueued
   */
  public static Integer dispatchLeavingHeadroom(
    List<IntegrationRequest__c> requests
  ) {
    return dispatch(requests, slotsToTake(freeQueueableSlots()));
  }

  // Half, rounded down, so an asynchronous caller's only slot is never taken.
  @TestVisible
  private static Integer slotsToTake(Integer freeSlots) {
    return freeSlots / 2;
  }

  private static Integer dispatch(
    List<IntegrationRequest__c> requests,
    Integer maxJobs
  ) {
    Integer jobs = 0;
    List<IntegrationRequest__c> updates = new List<IntegrationRequest__c>();
    List<IntegrationAttempt__c> loopAttempts = new List<IntegrationAttempt__c>();
    Datetime now = System.now();
    Map<String, Integer> inFlight = inFlightByIntegration(requests, now);
    for (IntegrationRequest__c request : requests) {
      if (dispatchLoopDetected(request)) {
        IntegrationRequest__c deadLettered = deadLetterLoop(request);
        updates.add(deadLettered);
        loopAttempts.add(loopAttempt(request, deadLettered));
        continue;
      }
      Integer delay = minutesUntil(request.NextAttemptAt__c, now);
      if (
        delay > MAX_QUEUEABLE_DELAY_MINUTES ||
        jobs >= maxJobs ||
        bulkheadFull(request.Integration__c, inFlight)
      ) {
        continue;
      }
      String token = newToken();
      if (enqueue(new IntegrationDispatchJob(request.Id, token), delay)) {
        jobs++;
        countInFlight(request.Integration__c, inFlight);
        updates.add(
          new IntegrationRequest__c(
            Id = request.Id,
            DispatchToken__c = token,
            Dispatches__c = count(request.Dispatches__c) + 1
          )
        );
      }
    }
    Ledger ledger = new Ledger();
    ledger.updateAll(updates);
    ledger.insertAll(loopAttempts);
    return updates.size();
  }

  // Bulkheads: requests of an integration with IntegrationPolicy__mdt.MaxConcurrent__c that are
  // enqueued now (Queued, with a token, and not orphaned). Orphans don't count: their jobs died, and
  // counting them could fill every slot forever. Keys are lower case, as integration names match.
  private static Map<String, Integer> inFlightByIntegration(
    List<IntegrationRequest__c> requests,
    Datetime now
  ) {
    Set<String> capped = new Set<String>();
    for (IntegrationRequest__c request : requests) {
      if (IntegrationPolicies.maxConcurrent(request.Integration__c) != null) {
        capped.add(request.Integration__c.toLowerCase());
      }
    }
    Map<String, Integer> inFlight = new Map<String, Integer>();
    if (capped.isEmpty()) {
      return inFlight;
    }
    Datetime orphanCutoff = now.addMinutes(-IntegrationSweeper.ORPHAN_MINUTES);
    for (
      AggregateResult row : new Ledger().jobsInFlight(capped, orphanCutoff)
    ) {
      String key = ((String) row.get('integration')).toLowerCase();
      Integer jobs = (Integer) row.get('jobs');
      inFlight.put(
        key,
        (inFlight.containsKey(key) ? inFlight.get(key) : 0) + jobs
      );
    }
    return inFlight;
  }

  private static Boolean bulkheadFull(
    String integration,
    Map<String, Integer> inFlight
  ) {
    Integer cap = IntegrationPolicies.maxConcurrent(integration);
    if (cap == null) {
      return false;
    }
    Integer current = inFlight.get(integration.toLowerCase());
    return current != null && current >= cap;
  }

  private static void countInFlight(
    String integration,
    Map<String, Integer> inFlight
  ) {
    if (IntegrationPolicies.maxConcurrent(integration) == null) {
      return;
    }
    String key = integration.toLowerCase();
    inFlight.put(key, (inFlight.containsKey(key) ? inFlight.get(key) : 0) + 1);
  }

  /**
   * @description Whether a job holding this token may run the request's next attempt.
   * @param request the request as loaded now, or null if it was deleted
   * @param token the job's dispatch token
   * @return true if the request is Queued and its token is this one
   */
  public static Boolean isOwnedBy(IntegrationRequest__c request, String token) {
    return request != null &&
      request.Status__c == IntegrationDispatcher.QUEUED &&
      token != null &&
      token.equals(request.DispatchToken__c);
  }

  private static void requireRecordIdOrBlank(String sourceRecordId) {
    if (String.isBlank(sourceRecordId)) {
      return;
    }
    try {
      Id.valueOf(sourceRecordId);
    } catch (StringException notAnId) {
      throw new IllegalArgumentException(
        'SourceRecordId__c must be a record Id, not "' + sourceRecordId + '".'
      );
    }
  }

  private static void validate(List<IntegrationRequest__c> requests) {
    if (requests == null || requests.isEmpty()) {
      throw new IllegalArgumentException('Nothing to submit.');
    }
    for (IntegrationRequest__c request : requests) {
      if (request == null || String.isBlank(request.Integration__c)) {
        throw new IllegalArgumentException(
          'Every request needs an Integration__c.'
        );
      }
      if (String.isBlank(request.Handler__c)) {
        throw new IllegalArgumentException('Every request needs a Handler__c.');
      }
      requireRecordIdOrBlank(request.SourceRecordId__c);
      try {
        IntegrationDispatcher.newHandler(request.Handler__c);
      } catch (IntegrationDispatcher.HandlerException badHandler) {
        throw new IllegalArgumentException(badHandler.getMessage());
      }
    }
  }

  private static Set<String> keysOf(List<IntegrationRequest__c> requests) {
    Set<String> keys = new Set<String>();
    for (IntegrationRequest__c request : requests) {
      if (request.IdempotencyKey__c != null) {
        keys.add(request.IdempotencyKey__c);
      }
    }
    return keys;
  }

  // Tests set this to simulate a concurrent submit: the lookup misses a key the insert then hits.
  @TestVisible
  private static Boolean simulateConcurrentSubmit = false;

  private static Map<String, Id> existingIds(Set<String> keys) {
    Map<String, Id> idsByKey = new Map<String, Id>();
    if (keys.isEmpty()) {
      return idsByKey;
    }
    for (IntegrationRequest__c existing : new Ledger().withKeys(keys)) {
      // The SOQL IN filter ignores case, but the key is case-sensitive, so compare exactly.
      if (keys.contains(existing.IdempotencyKey__c)) {
        idsByKey.put(existing.IdempotencyKey__c, existing.Id);
      }
    }
    return idsByKey;
  }

  private static void applyDefaults(IntegrationRequest__c request) {
    request.Status__c = IntegrationDispatcher.QUEUED;
    request.Attempts__c = 0;
    request.Replays__c = 0;
    request.PayloadRevision__c = 0;
    request.Dispatches__c = 0;
    request.DispatchToken__c = null;
    if (request.MaxAttempts__c == null) {
      request.MaxAttempts__c = IntegrationPolicies.maxAttempts(
        request.Integration__c
      );
    }
    if (request.NextAttemptAt__c == null) {
      request.NextAttemptAt__c = System.now();
    }
  }

  // A concurrent submit can use the same key between the lookup and the insert; the unique index
  // then rejects ours with DUPLICATE_VALUE, and the winner's Id is looked up instead. Any other
  // error rolls everything back, so a caller never sees half a submission.
  private static void insertNew(
    List<IntegrationRequest__c> toInsert,
    Map<String, Id> idsByKey
  ) {
    if (toInsert.isEmpty()) {
      return;
    }
    Savepoint beforeInsert = Database.setSavepoint();
    List<Database.SaveResult> results = Database.insert(
      toInsert,
      false,
      AccessLevel.SYSTEM_MODE
    );
    Set<String> racedKeys = new Set<String>();
    List<String> errors = new List<String>();
    for (Integer i = 0; i < results.size(); i++) {
      if (results[i].isSuccess()) {
        continue;
      }
      Database.Error error = results[i].getErrors()[0];
      if (
        error.getStatusCode() == StatusCode.DUPLICATE_VALUE &&
        toInsert[i].IdempotencyKey__c != null
      ) {
        racedKeys.add(toInsert[i].IdempotencyKey__c);
      } else {
        errors.add(error.getStatusCode() + ': ' + error.getMessage());
      }
    }
    if (!errors.isEmpty()) {
      Database.rollback(beforeInsert);
      throw new IllegalArgumentException(
        'Could not record the requests: ' + String.join(errors, '; ')
      );
    }
    idsByKey.putAll(existingIds(racedKeys));
    for (Integer i = toInsert.size() - 1; i >= 0; i--) {
      if (!results[i].isSuccess()) {
        toInsert.remove(i);
      }
    }
  }

  private static Boolean dispatchLoopDetected(IntegrationRequest__c request) {
    Integer maxAttempts = request.MaxAttempts__c == null
      ? IntegrationDispatcher.DEFAULT_MAX_ATTEMPTS
      : request.MaxAttempts__c.intValue();
    return count(request.Dispatches__c) >= maxAttempts * DISPATCHES_PER_ATTEMPT;
  }

  // Giving up is recorded as one more attempt, so the reason appears in the attempt history and
  // the latest attempt says why the request is dead-lettered.
  private static IntegrationRequest__c deadLetterLoop(
    IntegrationRequest__c request
  ) {
    return new IntegrationRequest__c(
      Id = request.Id,
      Status__c = IntegrationDispatcher.DEAD_LETTERED,
      Attempts__c = count(request.Attempts__c) + 1,
      NextAttemptAt__c = null,
      DispatchToken__c = null
    );
  }

  // POISON: the request killed its job, or the job's Finalizer, the same way every time, which is
  // the repeated-identical-failure rule (ADR 009). A verdict also keeps it in reports by verdict.
  private static IntegrationAttempt__c loopAttempt(
    IntegrationRequest__c request,
    IntegrationRequest__c deadLettered
  ) {
    return new IntegrationAttempt__c(
      Request__c = request.Id,
      Round__c = count(request.Replays__c),
      AttemptNumber__c = deadLettered.Attempts__c,
      Outcome__c = IntegrationDispatcher.DEAD_LETTERED,
      Verdict__c = FailureClass.POISON.name(),
      Error__c = 'Dispatched ' +
        count(request.Dispatches__c) +
        ' times without an attempt completing: the job or its Finalizer keeps dying.'
    );
  }

  private static Integer minutesUntil(Datetime due, Datetime now) {
    if (due == null || due <= now) {
      return 0;
    }
    Decimal minutes = (due.getTime() - now.getTime()) / 60000.0;
    return minutes.round(System.RoundingMode.CEILING).intValue();
  }

  private static Integer freeQueueableSlots() {
    return Limits.getLimitQueueableJobs() - Limits.getQueueableJobs();
  }

  // Tests set this to make the next enqueues fail as a too-deep chain does: how many chained jobs a
  // test runner executes varies, so the real limit can't be reached reliably in a test.
  @TestVisible
  private static Boolean simulateChainTooDeep = false;

  // Enqueue fails when the chain is too deep (5 in Developer-edition and scratch orgs). The request
  // then waits for the sweeper.
  private static Boolean enqueue(IntegrationDispatchJob job, Integer delay) {
    AsyncOptions options = new AsyncOptions();
    if (delay > 0) {
      options.MinimumQueueableDelayInMinutes = delay;
    }
    try {
      if (simulateChainTooDeep) {
        throw new AsyncException('Maximum stack depth has been reached.');
      }
      System.enqueueJob(job, options);
      return true;
    } catch (AsyncException cannotEnqueue) {
      return false;
    }
  }

  private static String newToken() {
    return EncodingUtil.convertToHex(Crypto.generateAesKey(128));
  }

  private static Integer count(Decimal value) {
    return value == null ? 0 : value.intValue();
  }

  // The library's bookkeeping on other users' requests ignores record sharing: a key must find the
  // request that holds it, a bulkhead must count every user's jobs, and a dispatch must update a
  // request whoever owns it. An inner class doesn't inherit its outer class's sharing, so only
  // these statements run without sharing; the outer class, and the handlers it creates, don't.
  private without sharing class Ledger {
    List<IntegrationRequest__c> withKeys(Set<String> keys) {
      return [
        SELECT Id, IdempotencyKey__c
        FROM IntegrationRequest__c
        WHERE IdempotencyKey__c IN :keys
        WITH SYSTEM_MODE
      ];
    }

    List<AggregateResult> jobsInFlight(
      Set<String> integrations,
      Datetime orphanCutoff
    ) {
      return [
        SELECT Integration__c integration, COUNT(Id) jobs
        FROM IntegrationRequest__c
        WHERE
          Status__c = :IntegrationDispatcher.QUEUED
          AND DispatchToken__c != NULL
          AND NextAttemptAt__c > :orphanCutoff
          AND Integration__c IN :integrations
        WITH SYSTEM_MODE
        GROUP BY Integration__c
      ];
    }

    void updateAll(List<IntegrationRequest__c> requests) {
      Database.update(requests, AccessLevel.SYSTEM_MODE);
    }

    void insertAll(List<IntegrationAttempt__c> attempts) {
      Database.insert(attempts, AccessLevel.SYSTEM_MODE);
    }
  }
}
