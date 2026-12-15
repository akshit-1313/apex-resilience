/**
 * Tests for submit and dispatch: IntegrationRequests, IntegrationDispatchJob and
 * IntegrationDispatchFinalizer. Jobs run at Test.stopTest(), and so do the retries their Finalizers
 * enqueue, so one test can follow a request through every attempt. How many chained jobs a test
 * runner executes varies, so these tests stay well under a chain of 5.
 *
 * ApexUnitTestClassShouldHaveRunAs is suppressed: ledger access is system mode by design, so the
 * running user's permissions don't change the behaviour under test.
 */
@IsTest
@SuppressWarnings('PMD.ApexUnitTestClassShouldHaveRunAs')
private class IntegrationRequestsTest {
  private static final String HANDLER = 'IntegrationRequestsTest.ScriptedHandler';

  /** Payload "ok" succeeds; "http:503" returns that status. */
  public class ScriptedHandler implements IntegrationRequestHandler {
    public IntegrationFailure handle(IntegrationRequest__c request) {
      if (request.Payload__c.startsWith('http:')) {
        HttpResponse response = new HttpResponse();
        response.setStatusCode(
          Integer.valueOf(request.Payload__c.substringAfter(':'))
        );
        return IntegrationFailure.fromResponse(
          request.Integration__c,
          response
        );
      }
      return null;
    }
  }

  private static IntegrationRequest__c request(String payload, String key) {
    return new IntegrationRequest__c(
      Integration__c = 'SAP_PI_Orders',
      Handler__c = HANDLER,
      Payload__c = payload,
      IdempotencyKey__c = key
    );
  }

  private static Integer ledgerSize() {
    return [SELECT COUNT() FROM IntegrationRequest__c WITH SYSTEM_MODE];
  }

  @IsTest
  static void submitRecordsTheRequestAndRunsTheAttempt() {
    Test.startTest();
    Id requestId = IntegrationRequests.submit(request('ok', null));
    Test.stopTest();

    IntegrationRequest__c saved = IntegrationDispatcher.load(requestId);
    Assert.areEqual(
      IntegrationDispatcher.SUCCEEDED,
      saved.Status__c,
      'The job ran the attempt'
    );
    Assert.areEqual(1, saved.Attempts__c, 'One attempt');
    Assert.areEqual(1, saved.Dispatches__c, 'One job enqueued');
    Assert.isNull(saved.DispatchToken__c, 'The attempt released the token');
  }

  @IsTest
  static void aRetryableFailureIsRetriedThroughTheFinalizerUntilTheCap() {
    Test.startTest();
    IntegrationRequest__c threeAttempts = request('http:503', null);
    threeAttempts.MaxAttempts__c = 3;
    Id requestId = IntegrationRequests.submit(threeAttempts);
    Test.stopTest();

    // Each Finalizer enqueued the next attempt, and tests run those chained jobs too.
    IntegrationRequest__c saved = IntegrationDispatcher.load(requestId);
    Assert.areEqual(3, saved.Attempts__c, 'Retried up to the cap of 3');
    Assert.areEqual(3, saved.Dispatches__c, 'One job per attempt');
    Assert.areEqual(
      IntegrationDispatcher.DEAD_LETTERED,
      saved.Status__c,
      'Out of attempts'
    );
  }

  @IsTest
  static void aRequestThatCannotBeEnqueuedIsLeftForTheSweeper() {
    IntegrationRequest__c request = queued(System.now(), 0);
    IntegrationRequests.simulateChainTooDeep = true;

    Integer enqueued = IntegrationRequests.dispatch(
      new List<IntegrationRequest__c>{ request }
    );

    IntegrationRequest__c saved = IntegrationDispatcher.load(request.Id);
    Assert.areEqual(0, enqueued, 'Nothing enqueued');
    Assert.isNull(
      saved.DispatchToken__c,
      'No token: the sweeper will pick it up'
    );
    Assert.areEqual(
      0,
      saved.Dispatches__c,
      'A failed enqueue is not a dispatch'
    );
  }

  @IsTest
  static void anIdempotencyKeyIsRecordedOnce() {
    Id first = IntegrationRequests.submit(request('ok', 'ORDER-1'));
    List<Id> again = IntegrationRequests.submit(
      new List<IntegrationRequest__c>{
        request('ok', 'ORDER-1'),
        request('ok', 'ORDER-2'),
        request('ok', 'ORDER-2'),
        request('ok', 'order-2')
      }
    );

    Id onlyKnownKeys = IntegrationRequests.submit(request('ok', 'ORDER-1'));

    Assert.areEqual(
      first,
      again[0],
      'A key used earlier returns the earlier request'
    );
    Assert.areEqual(
      first,
      onlyKnownKeys,
      'A call with only known keys records nothing new'
    );
    Assert.areEqual(
      again[1],
      again[2],
      'A key repeated in one call is recorded once'
    );
    Assert.areNotEqual(again[1], again[3], 'Keys are case-sensitive');
    Assert.areEqual(3, ledgerSize(), 'ORDER-1, ORDER-2 and order-2');
  }

  @IsTest
  static void aKeyTakenByAConcurrentSubmitReturnsThatRequest() {
    Id winner = IntegrationRequests.submit(request('ok', 'ORDER-9'));
    IntegrationRequests.simulateConcurrentSubmit = true;

    Id loser = IntegrationRequests.submit(request('ok', 'ORDER-9'));

    Assert.areEqual(
      winner,
      loser,
      'The unique index rejects the second insert and the first request is returned'
    );
    Assert.areEqual(1, ledgerSize(), 'Still one request');
  }

  @IsTest
  static void invalidSubmissionsAreRejectedAndNothingIsRecorded() {
    IntegrationRequest__c noIntegration = request('ok', null);
    noIntegration.Integration__c = null;
    IntegrationRequest__c badHandler = request('ok', null);
    badHandler.Handler__c = 'NoSuchHandlerClass';
    IntegrationRequest__c noHandler = request('ok', null);
    noHandler.Handler__c = ' ';
    IntegrationRequest__c tooLong = request('x'.repeat(131073), null);
    IntegrationRequest__c badSource = request('ok', null);
    badSource.SourceRecordId__c = 'ORDER-4711';
    Map<String, List<IntegrationRequest__c>> cases = new Map<String, List<IntegrationRequest__c>>{
      'Nothing to submit' => new List<IntegrationRequest__c>(),
      'Integration__c' => new List<IntegrationRequest__c>{
        request('ok', null),
        noIntegration
      },
      'NoSuchHandlerClass' => new List<IntegrationRequest__c>{ badHandler },
      'needs a Handler__c' => new List<IntegrationRequest__c>{ noHandler },
      'must be a record Id' => new List<IntegrationRequest__c>{ badSource },
      'Could not record' => new List<IntegrationRequest__c>{
        request('ok', null),
        tooLong
      }
    };
    List<String> problems = new List<String>();

    for (String expectedText : cases.keySet()) {
      try {
        IntegrationRequests.submit(cases.get(expectedText));
        problems.add(expectedText + ': no exception');
      } catch (IllegalArgumentException expected) {
        if (!expected.getMessage().contains(expectedText)) {
          problems.add(expectedText + ': ' + expected.getMessage());
        }
      }
    }

    Assert.areEqual(
      0,
      problems.size(),
      'Wrong rejections: ' + String.join(problems, '; ')
    );
    Assert.areEqual(0, ledgerSize(), 'A rejected submission records nothing');
  }

  @IsTest
  static void dispatchEnqueuesOnlyWhatIsDueSoon() {
    IntegrationRequest__c dueNow = queued(System.now(), 0);
    IntegrationRequest__c dueSoon = queued(System.now().addMinutes(5), 0);
    IntegrationRequest__c dueLater = queued(System.now().addMinutes(30), 0);

    Integer enqueued = IntegrationRequests.dispatch(
      new List<IntegrationRequest__c>{ dueNow, dueSoon, dueLater }
    );

    Assert.areEqual(
      2,
      enqueued,
      'Due now and due in 5 minutes; 30 minutes is the sweeper\'s'
    );
    Assert.isNull(
      IntegrationDispatcher.load(dueLater.Id).DispatchToken__c,
      'An attempt due later is not enqueued'
    );
  }

  @IsTest
  static void dispatchStopsAtTheEnqueueLimit() {
    List<IntegrationRequest__c> requests = new List<IntegrationRequest__c>();
    for (Integer i = 0; i < Limits.getLimitQueueableJobs() + 1; i++) {
      requests.add(request('ok', null));
    }
    Database.insert(requests, AccessLevel.SYSTEM_MODE);

    Integer enqueued = IntegrationRequests.dispatch(requests);

    Assert.areEqual(
      Limits.getLimitQueueableJobs(),
      enqueued,
      'One over the limit is left Queued for the sweeper'
    );
  }

  @IsTest
  static void submitLeavesHalfTheFreeEnqueueSlotsForTheCaller() {
    List<IntegrationRequest__c> requests = new List<IntegrationRequest__c>();
    for (Integer i = 0; i < Limits.getLimitQueueableJobs(); i++) {
      requests.add(request('ok', null));
    }

    IntegrationRequests.submit(requests);

    Assert.areEqual(
      Limits.getLimitQueueableJobs() / 2,
      Limits.getQueueableJobs(),
      'submit() enqueues at most half the free slots; the rest wait for the sweeper'
    );
  }

  // An asynchronous caller can't be tested end to end: in a test, any enqueue from a Queueable
  // fails with "Maximum stack depth", so the share is tested directly.
  @IsTest
  static void theLibrarysShareRoundsDownToLeaveAnAsynchronousCallerItsSlot() {
    Assert.areEqual(
      '25 24 0 0',
      IntegrationRequests.slotsToTake(50) +
        ' ' +
        IntegrationRequests.slotsToTake(49) +
        ' ' +
        IntegrationRequests.slotsToTake(1) +
        ' ' +
        IntegrationRequests.slotsToTake(0),
      'Half the free slots, rounded down: one free slot is left to the caller'
    );
  }

  @IsTest
  static void aDispatchLoopIsDeadLettered() {
    IntegrationRequest__c looping = queued(System.now(), 10);

    IntegrationRequests.dispatch(new List<IntegrationRequest__c>{ looping });

    IntegrationRequest__c saved = IntegrationDispatcher.load(looping.Id);
    Assert.areEqual(
      IntegrationDispatcher.DEAD_LETTERED,
      saved.Status__c,
      'Dead-lettered'
    );
    IntegrationAttempt__c reason = [
      SELECT Error__c, Verdict__c, Outcome__c, AttemptNumber__c
      FROM IntegrationAttempt__c
      WHERE Request__c = :looping.Id AND IsLatest__c = TRUE
      WITH SYSTEM_MODE
    ];
    Assert.isTrue(
      reason.Error__c.contains('Dispatched 10 times'),
      'The reason is recorded on the latest attempt'
    );
    Assert.areEqual(
      'POISON DeadLettered 1',
      reason.Verdict__c +
        ' ' +
        reason.Outcome__c +
        ' ' +
        reason.AttemptNumber__c,
      'Recorded as POISON, so reports by verdict include it'
    );
  }

  @IsTest
  static void aJobWithoutTheTokenDoesNothing() {
    IntegrationRequest__c request = queued(System.now(), 0);
    request.DispatchToken__c = 'current';
    Database.update(request, AccessLevel.SYSTEM_MODE);

    Test.startTest();
    System.enqueueJob(new IntegrationDispatchJob(request.Id, 'stale'));
    Test.stopTest();

    IntegrationRequest__c saved = IntegrationDispatcher.load(request.Id);
    Assert.areEqual(0, saved.Attempts__c, 'A stale job makes no attempt');
    Assert.areEqual(
      'current',
      saved.DispatchToken__c,
      'Nor touches the owner\'s token'
    );
  }

  @IsTest
  static void theFinalizerRecordsAJobThatDied() {
    IntegrationRequest__c request = queued(System.now(), 1);
    request.DispatchToken__c = 'mine';
    Database.update(request, AccessLevel.SYSTEM_MODE);

    new IntegrationDispatchFinalizer(request.Id, 'mine')
      .handle(ParentJobResult.UNHANDLED_EXCEPTION, new NullPointerException());

    IntegrationRequest__c saved = IntegrationDispatcher.load(request.Id);
    Assert.areEqual(
      IntegrationDispatcher.NEEDS_ATTENTION,
      saved.Status__c,
      'Recorded as TERMINAL'
    );
    Assert.areEqual(1, saved.Attempts__c, 'The attempt counts');
  }

  @IsTest
  static void theFinalizerRetriesAJobThatHitALimit() {
    IntegrationRequest__c request = queued(System.now(), 1);
    request.DispatchToken__c = 'mine';
    Database.update(request, AccessLevel.SYSTEM_MODE);

    // A Finalizer receives a LimitException wrapped in an AsyncException.
    new IntegrationDispatchFinalizer(request.Id, 'mine')
      .handle(
        ParentJobResult.UNHANDLED_EXCEPTION,
        new AsyncException(
          'System.LimitException: Apex CPU time limit exceeded'
        )
      );

    IntegrationAttempt__c attempt = [
      SELECT Outcome__c, Verdict__c
      FROM IntegrationAttempt__c
      WHERE Request__c = :request.Id AND IsLatest__c = TRUE
      WITH SYSTEM_MODE
    ];
    Assert.areEqual(
      'Queued RETRYABLE',
      attempt.Outcome__c + ' ' + attempt.Verdict__c,
      'A limit is retried once, not parked for a person'
    );
  }

  @IsTest
  static void theFinalizerEnqueuesAQueuedRequestNoJobOwns() {
    IntegrationRequest__c waiting = queued(System.now(), 1);
    IntegrationRequest__c ownedElsewhere = queued(System.now(), 1);
    ownedElsewhere.DispatchToken__c = 'other';
    Database.update(ownedElsewhere, AccessLevel.SYSTEM_MODE);
    IntegrationRequest__c deleted = queued(System.now(), 1);
    Database.delete(deleted, AccessLevel.SYSTEM_MODE);

    new IntegrationDispatchFinalizer(waiting.Id, null)
      .handle(ParentJobResult.SUCCESS, null);
    new IntegrationDispatchFinalizer(ownedElsewhere.Id, 'mine')
      .handle(ParentJobResult.UNHANDLED_EXCEPTION, new NullPointerException());
    new IntegrationDispatchFinalizer(deleted.Id, null)
      .handle(ParentJobResult.SUCCESS, null);

    Assert.isNotNull(
      IntegrationDispatcher.load(waiting.Id).DispatchToken__c,
      'A Queued request nobody owns is enqueued'
    );
    IntegrationRequest__c other = IntegrationDispatcher.load(ownedElsewhere.Id);
    Assert.areEqual(
      0,
      other.Attempts__c,
      'Another job\'s request is not recorded on'
    );
    Assert.areEqual('other', other.DispatchToken__c, 'Nor re-enqueued');
  }

  @IsTest
  static void ownershipNeedsAQueuedRequestAndTheSameToken() {
    IntegrationRequest__c owned = new IntegrationRequest__c(
      Status__c = IntegrationDispatcher.QUEUED,
      DispatchToken__c = 'abc'
    );
    IntegrationRequest__c finished = new IntegrationRequest__c(
      Status__c = IntegrationDispatcher.SUCCEEDED,
      DispatchToken__c = 'abc'
    );

    Assert.isTrue(
      IntegrationRequests.isOwnedBy(owned, 'abc'),
      'Queued and same token'
    );
    Assert.isFalse(
      IntegrationRequests.isOwnedBy(owned, 'ABC'),
      'Tokens compare exactly'
    );
    Assert.isFalse(
      IntegrationRequests.isOwnedBy(owned, null),
      'No token owns nothing'
    );
    Assert.isFalse(
      IntegrationRequests.isOwnedBy(finished, 'abc'),
      'Only Queued requests'
    );
    Assert.isFalse(
      IntegrationRequests.isOwnedBy(null, 'abc'),
      'A deleted request'
    );
  }

  private static IntegrationRequest__c queued(
    Datetime due,
    Integer dispatches
  ) {
    IntegrationRequest__c request = request('ok', null);
    request.NextAttemptAt__c = due;
    request.Dispatches__c = dispatches;
    Database.insert(request, AccessLevel.SYSTEM_MODE);
    return IntegrationDispatcher.load(request.Id);
  }
}
