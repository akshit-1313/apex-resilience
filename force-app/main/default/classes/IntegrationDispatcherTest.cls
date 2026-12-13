/**
 * Tests for IntegrationDispatcher. One scripted handler reads its payload to decide what to do, so
 * each table row is just a payload and the status and verdict it must end in. Rules are passed in
 * empty, so an org's own overrides can't change the expected verdicts.
 *
 * ApexUnitTestClassShouldHaveRunAs is suppressed: the dispatcher works in system mode by design,
 * so the running user's permissions don't change its behaviour.
 */
@IsTest
@SuppressWarnings('PMD.ApexUnitTestClassShouldHaveRunAs')
private class IntegrationDispatcherTest {
  private static final String HANDLER = 'IntegrationDispatcherTest.ScriptedHandler';

  /**
   * Payload script: "ok" succeeds; "http:503:body" returns that response; "callout:message" throws
   * a CalloutException; "dml" inserts an Account with no Name; "npe" dereferences null.
   */
  public class ScriptedHandler implements IntegrationRequestHandler {
    public IntegrationFailure handle(IntegrationRequest__c request) {
      String script = request.Payload__c;
      if (script.startsWith('http:')) {
        HttpResponse response = new HttpResponse();
        response.setStatusCode(Integer.valueOf(script.split(':')[1]));
        response.setBody(script.substringAfter(':').substringAfter(':'));
        return IntegrationFailure.fromResponse(
          request.Integration__c,
          response
        );
      }
      if (script.startsWith('callout:')) {
        throw new CalloutException(script.substringAfter(':'));
      }
      if (script == 'dml') {
        insert new Account();
      }
      if (script == 'npe') {
        String nothing;
        nothing.length();
      }
      return null;
    }
  }

  private static IntegrationDispatcher dispatcher() {
    return new IntegrationDispatcher(
      new ConfiguredFailureClassifier(
        new List<FailureClassificationRule__mdt>()
      )
    );
  }

  private static IntegrationRequest__c newRequest(
    String handler,
    String payload,
    Integer maxAttempts
  ) {
    IntegrationRequest__c request = new IntegrationRequest__c(
      Integration__c = 'SAP_PI_Orders',
      Handler__c = handler,
      Payload__c = payload,
      MaxAttempts__c = maxAttempts,
      DispatchToken__c = 'token'
    );
    Database.insert(request, AccessLevel.SYSTEM_MODE);
    return IntegrationDispatcher.load(request.Id);
  }

  @IsTest
  static void successIsRecorded() {
    IntegrationRequest__c request = newRequest(HANDLER, 'ok', 5);

    dispatcher().attempt(request);

    IntegrationRequest__c saved = IntegrationDispatcher.load(request.Id);
    Assert.areEqual(IntegrationDispatcher.SUCCEEDED, saved.Status__c, 'Status');
    Assert.areEqual(1, saved.Attempts__c, 'One attempt made');
    Assert.isNull(
      saved.DispatchToken__c,
      'The attempt releases the dispatch token'
    );
    Assert.isNull(saved.NextAttemptAt__c, 'Nothing more is due');
    IntegrationAttempt__c attempt = latestAttempt(request.Id);
    Assert.areEqual(
      'Succeeded 0 1 ok',
      String.join(
        new List<Object>{
          attempt.Outcome__c,
          attempt.Round__c,
          attempt.AttemptNumber__c,
          attempt.Payload__c
        },
        ' '
      ),
      'The attempt row: outcome, round, number and the payload it ran with'
    );
    Assert.isNull(attempt.Verdict__c, 'A success has no verdict');
  }

  @IsTest
  static void eachOutcomeEndsInTheRightStatus() {
    // Each value: expected status, then expected verdict.
    Map<String, List<String>> expected = new Map<String, List<String>>{
      'http:503:Service Unavailable' => new List<String>{
        'Queued',
        'RETRYABLE'
      },
      'http:404:Not Found' => new List<String>{ 'NeedsAttention', 'TERMINAL' },
      'http:400:Bad Request' => new List<String>{ 'DeadLettered', 'POISON' },
      'http:200:{"success":false}' => new List<String>{
        'NeedsAttention',
        'TERMINAL'
      },
      'callout:Read timed out' => new List<String>{ 'Queued', 'RETRYABLE' },
      'callout:Unauthorized endpoint' => new List<String>{
        'NeedsAttention',
        'TERMINAL'
      },
      'dml' => new List<String>{ 'DeadLettered', 'POISON' },
      'npe' => new List<String>{ 'NeedsAttention', 'TERMINAL' }
    };
    List<String> mismatches = new List<String>();

    for (String script : expected.keySet()) {
      IntegrationRequest__c request = newRequest(HANDLER, script, 5);
      IntegrationRequest__c outcome = dispatcher().attempt(request);
      IntegrationAttempt__c attempt = latestAttempt(request.Id);
      // The attempt's outcome is the status the request moved to.
      String actual =
        outcome.Status__c +
        ' ' +
        attempt.Verdict__c +
        ' ' +
        attempt.Outcome__c;
      String wanted =
        String.join(expected.get(script), ' ') +
        ' ' +
        expected.get(script)[0];
      if (actual != wanted) {
        mismatches.add(script + ': expected ' + wanted + ', got ' + actual);
      }
    }

    Assert.areEqual(
      0,
      mismatches.size(),
      'Wrong outcomes: ' + String.join(mismatches, '; ')
    );
  }

  @IsTest
  static void retryIsScheduledWithinTheBackoffCeiling() {
    // No cap stored on the request: the default of 5 applies.
    IntegrationRequest__c request = newRequest(HANDLER, 'http:503:busy', null);
    Datetime before = System.now();

    IntegrationRequest__c outcome = dispatcher().attempt(request);

    Assert.isTrue(
      outcome.NextAttemptAt__c >= before.addSeconds(-1) &&
        outcome.NextAttemptAt__c <= System.now().addMinutes(1),
      'After 1 attempt the ceiling is 1 minute, got ' + outcome.NextAttemptAt__c
    );
    IntegrationAttempt__c attempt = latestAttempt(request.Id);
    Assert.areEqual(503, attempt.StatusCode__c, 'Status code recorded');
    Assert.areEqual('busy', attempt.Error__c, 'Failure text recorded');
    Assert.isNotNull(attempt.Signature__c, 'Signature recorded');
  }

  @IsTest
  static void identicalFailuresUntilTheCapArePoison() {
    IntegrationRequest__c identical = newRequest(
      HANDLER,
      'http:503:busy at 10:01',
      3
    );
    IntegrationRequest__c varying = newRequest(HANDLER, 'http:503:busy', 3);
    List<String> varyingBodies = new List<String>{
      'http:503:busy',
      'http:503:overloaded',
      'http:503:maintenance'
    };
    IntegrationRequest__c lastIdentical;
    IntegrationRequest__c lastVarying;

    for (Integer attempt = 0; attempt < 3; attempt++) {
      // Only the numbers change, so the signature stays the same.
      identical.Payload__c = 'http:503:busy at 10:0' + attempt;
      lastIdentical = dispatcher().attempt(identical);
      identical = reload(identical);

      varying.Payload__c = varyingBodies[attempt];
      lastVarying = dispatcher().attempt(varying);
      varying = reload(varying);
    }

    Assert.areEqual(
      'DeadLettered POISON',
      lastIdentical.Status__c + ' ' + latestAttempt(identical.Id).Verdict__c,
      'Failing identically on every attempt is POISON'
    );
    Assert.areEqual(
      'DeadLettered RETRYABLE',
      lastVarying.Status__c + ' ' + latestAttempt(varying.Id).Verdict__c,
      'Out of attempts but failing differently stays RETRYABLE'
    );
    Assert.areEqual(
      3,
      [
        SELECT COUNT()
        FROM IntegrationAttempt__c
        WHERE Request__c = :identical.Id
        WITH SYSTEM_MODE
      ],
      'One attempt row per attempt'
    );
  }

  @IsTest
  static void limitExceptionIsRetriedOnceThenPoisoned() {
    IntegrationRequest__c request = newRequest(HANDLER, 'ok', 5);
    // The shape a Finalizer really receives: the limit wrapped in an AsyncException.
    IntegrationFailure limitHit = IntegrationFailure.fromException(
      'SAP_PI_Orders',
      new AsyncException('System.LimitException: Apex CPU time limit exceeded')
    );

    IntegrationRequest__c first = dispatcher().recordOutcome(request, limitHit);
    String firstVerdict = latestAttempt(request.Id).Verdict__c;
    IntegrationRequest__c second = dispatcher()
      .recordOutcome(reload(request), limitHit);

    Assert.areEqual(
      'Queued RETRYABLE',
      first.Status__c + ' ' + firstVerdict,
      'The first LimitException is retried'
    );
    Assert.areEqual(
      'DeadLettered POISON',
      second.Status__c + ' ' + latestAttempt(request.Id).Verdict__c,
      'The same LimitException again is dead-lettered'
    );
  }

  @IsTest
  static void missingOrInvalidHandlerNeedsAttention() {
    Map<String, String> handlers = new Map<String, String>{
      'no such class' => 'NoSuchHandlerClass',
      'not a handler' => 'IntegrationBackoff'
    };
    List<String> problems = new List<String>();

    for (String label : handlers.keySet()) {
      IntegrationRequest__c outcome = dispatcher()
        .attempt(newRequest(handlers.get(label), 'ok', 5));
      String error = latestAttempt(outcome.Id).Error__c;
      if (
        outcome.Status__c != IntegrationDispatcher.NEEDS_ATTENTION ||
        !error.contains('HandlerException')
      ) {
        problems.add(label + ': ' + outcome.Status__c + ', ' + error);
      }
    }

    // Handler__c is required on the object, so a blank name is checked directly.
    try {
      IntegrationDispatcher.newHandler('');
      problems.add('blank: no exception');
    } catch (IntegrationDispatcher.HandlerException expected) {
      if (!expected.getMessage().contains('not found')) {
        problems.add('blank: ' + expected.getMessage());
      }
    }

    Assert.areEqual(
      0,
      problems.size(),
      'A bad handler is a code problem for a person: ' +
      String.join(problems, '; ')
    );
  }

  @IsTest
  static void theSameFailureRunCountsBackToADifferentOutcome() {
    // Each row: the earlier signatures, newest first, and the run including this failure, "a".
    Map<String, Integer> expected = new Map<String, Integer>{
      '' => 1,
      'a' => 2,
      'a,a' => 3,
      'b,a' => 1,
      'a,b,a' => 2,
      'null,a' => 1
    };
    List<String> mismatches = new List<String>();

    for (String row : expected.keySet()) {
      List<String> earlier = new List<String>();
      for (String signature : row.split(',')) {
        if (signature != '') {
          earlier.add(signature == 'null' ? null : signature);
        }
      }
      Integer run = IntegrationDispatcher.sameFailureRun('a', earlier);
      if (run != expected.get(row)) {
        mismatches.add(
          '[' + row + ']: expected ' + expected.get(row) + ', got ' + run
        );
      }
    }

    Assert.areEqual(
      0,
      mismatches.size(),
      'A success (null) or a different failure ends the run: ' +
      String.join(mismatches, '; ')
    );
  }

  @IsTest
  static void anEarlierRoundDoesNotCountTowardsTheRun() {
    IntegrationRequest__c request = newRequest(HANDLER, 'http:503:busy', 2);
    IntegrationFailure busy = IntegrationFailure.fromResponse(
      'SAP_PI_Orders',
      response(503, 'busy')
    );
    // Round 0 failed twice the same way, then the request was replayed.
    Database.insert(
      new List<IntegrationAttempt__c>{
        attemptRow(request.Id, 0, 1, busy.signature()),
        attemptRow(request.Id, 0, 2, busy.signature())
      },
      AccessLevel.SYSTEM_MODE
    );
    Database.update(
      new IntegrationRequest__c(Id = request.Id, Replays__c = 1),
      AccessLevel.SYSTEM_MODE
    );

    IntegrationRequest__c outcome = dispatcher()
      .recordOutcome(reload(request), busy);

    IntegrationAttempt__c attempt = latestAttempt(request.Id);
    Assert.areEqual(
      'Queued RETRYABLE 1 1',
      String.join(
        new List<Object>{
          outcome.Status__c,
          attempt.Verdict__c,
          attempt.Round__c,
          attempt.AttemptNumber__c
        },
        ' '
      ),
      'After a replay the same failure is the first of its round: retried, not POISON'
    );
  }

  @IsTest
  static void loadReturnsNullForADeletedRequest() {
    IntegrationRequest__c request = newRequest(HANDLER, 'ok', 5);
    Database.delete(request, AccessLevel.SYSTEM_MODE);

    Assert.isNull(
      IntegrationDispatcher.load(request.Id),
      'A deleted request loads as null'
    );
  }

  @IsTest
  static void defaultConstructorUsesTheConfiguredRules() {
    Assert.isNotNull(
      new IntegrationDispatcher(),
      'The default dispatcher loads the org rules'
    );
  }

  private static IntegrationAttempt__c latestAttempt(Id requestId) {
    return [
      SELECT
        Outcome__c,
        Verdict__c,
        StatusCode__c,
        Error__c,
        Signature__c,
        Round__c,
        AttemptNumber__c,
        Payload__c
      FROM IntegrationAttempt__c
      WHERE Request__c = :requestId AND IsLatest__c = TRUE
      WITH SYSTEM_MODE
    ];
  }

  private static IntegrationAttempt__c attemptRow(
    Id requestId,
    Integer round,
    Integer attemptNumber,
    String signature
  ) {
    return new IntegrationAttempt__c(
      Request__c = requestId,
      Round__c = round,
      AttemptNumber__c = attemptNumber,
      Signature__c = signature,
      Outcome__c = 'Queued',
      Verdict__c = 'RETRYABLE'
    );
  }

  private static HttpResponse response(Integer statusCode, String body) {
    HttpResponse response = new HttpResponse();
    response.setStatusCode(statusCode);
    response.setBody(body);
    return response;
  }

  private static IntegrationRequest__c reload(IntegrationRequest__c request) {
    IntegrationRequest__c fresh = IntegrationDispatcher.load(request.Id);
    fresh.Payload__c = request.Payload__c;
    return fresh;
  }
}
