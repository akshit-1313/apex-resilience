/**
 * Tests for IntegrationCircuitBreaker and how the dispatcher uses it. Thresholds come from in-memory
 * policies, because Custom Metadata can't be inserted in a test.
 *
 * ApexUnitTestClassShouldHaveRunAs is suppressed: circuit state is read and written in system mode
 * by design.
 */
@IsTest
@SuppressWarnings('PMD.ApexUnitTestClassShouldHaveRunAs')
private class IntegrationCircuitBreakerTest {
  private static final String SAP = 'SAP_PI_Orders';

  private static void policy(Integer threshold, Integer cooldownMinutes) {
    IntegrationPolicies.testPolicies = new List<IntegrationPolicy__mdt>{
      new IntegrationPolicy__mdt(
        DeveloperName = 'Sap',
        MasterLabel = 'Sap',
        Integration__c = SAP,
        CircuitFailureThreshold__c = threshold,
        CircuitCooldownMinutes__c = cooldownMinutes
      )
    };
  }

  private static IntegrationFailure http(Integer statusCode) {
    HttpResponse response = new HttpResponse();
    response.setStatusCode(statusCode);
    return IntegrationFailure.fromResponse(SAP, response);
  }

  private static IntegrationCircuit__c circuit() {
    List<IntegrationCircuit__c> circuits = [
      SELECT State__c, ConsecutiveFailures__c, OpenUntil__c
      FROM IntegrationCircuit__c
      WHERE Integration__c = :SAP
      WITH SYSTEM_MODE
    ];
    return circuits.isEmpty() ? null : circuits[0];
  }

  @IsTest
  static void opensAfterTheThresholdOfRetryableFailures() {
    policy(3, 10);
    IntegrationCircuitBreaker breaker = new IntegrationCircuitBreaker();

    breaker.record(SAP, http(503), 'RETRYABLE');
    breaker.record(SAP, http(503), 'RETRYABLE');
    Datetime afterTwo = breaker.blockedUntil(SAP);
    breaker.record(SAP, http(503), 'RETRYABLE');
    Datetime afterThree = breaker.blockedUntil(SAP);

    Assert.isNull(afterTwo, 'Two failures are under the threshold of 3');
    Assert.isNotNull(afterThree, 'The third failure opens the circuit');
    Assert.isTrue(
      afterThree > System.now().addMinutes(9) &&
        afterThree <= System.now().addMinutes(10),
      'Open for the 10-minute cooldown, got ' + afterThree
    );
  }

  @IsTest
  static void onlyRetryableEndpointFailuresCount() {
    policy(1, 5);
    IntegrationCircuitBreaker breaker = new IntegrationCircuitBreaker();

    breaker.record(SAP, http(404), 'TERMINAL');
    breaker.record(SAP, http(400), 'POISON');
    breaker.record(
      SAP,
      IntegrationFailure.fromExceptionDetails(
        SAP,
        'System.LimitException',
        'CPU'
      ),
      'RETRYABLE'
    );

    Assert.isNull(
      circuit(),
      'A message problem or a limit in this org says nothing about the endpoint'
    );
  }

  @IsTest
  static void aSuccessClosesTheCircuit() {
    policy(1, 5);
    IntegrationCircuitBreaker breaker = new IntegrationCircuitBreaker();
    breaker.record(SAP, http(503), 'RETRYABLE');

    breaker.record(SAP, null, null);

    IntegrationCircuit__c closed = circuit();
    Assert.areEqual(
      IntegrationCircuitBreaker.CLOSED,
      closed.State__c,
      'Closed again'
    );
    Assert.areEqual(0, closed.ConsecutiveFailures__c, 'Failures reset');
    Assert.isNull(breaker.blockedUntil(SAP), 'Attempts run');
  }

  @IsTest
  static void aLockedCircuitSkipsTheVote() {
    policy(1, 5);
    IntegrationCircuitBreaker.simulateLockedCircuit = true;

    new IntegrationCircuitBreaker().record(SAP, http(503), 'RETRYABLE');

    Assert.isNull(
      circuit(),
      'When another job holds the circuit row, this vote is skipped instead of failing'
    );
  }

  @IsTest
  static void aHealthyIntegrationNeedsNoCircuitRecord() {
    policy(5, 5);

    new IntegrationCircuitBreaker().record(SAP, null, null);

    Assert.isNull(circuit(), 'A success with no circuit writes nothing');
  }

  @IsTest
  static void theCooldownEndingLetsTrialsThrough() {
    policy(1, 5);
    IntegrationCircuitBreaker breaker = new IntegrationCircuitBreaker();
    breaker.record(SAP, http(503), 'RETRYABLE');
    IntegrationCircuit__c open = circuit();
    open.OpenUntil__c = System.now().addMinutes(-1);
    Database.update(open, AccessLevel.SYSTEM_MODE);

    Assert.isNull(
      breaker.blockedUntil(SAP),
      'After the cooldown the next attempts are trials'
    );
  }

  @IsTest
  static void aThresholdOfZeroOrNoIntegrationTurnsItOff() {
    policy(0, 5);
    IntegrationCircuitBreaker breaker = new IntegrationCircuitBreaker();

    breaker.record(SAP, http(503), 'RETRYABLE');
    breaker.record(null, http(503), 'RETRYABLE');

    Assert.isNull(circuit(), 'Nothing recorded');
    Assert.isNull(breaker.blockedUntil(SAP), 'Never blocks');
    Assert.isNull(
      breaker.blockedUntil(null),
      'Never blocks a blank integration'
    );
  }

  @IsTest
  static void deferralsSpreadOverTheCooldown() {
    policy(1, 5);
    Datetime openUntil = System.now().addMinutes(5);
    IntegrationCircuitBreaker breaker = new IntegrationCircuitBreaker();

    for (Integer draw = 0; draw < 50; draw++) {
      Datetime deferred = breaker.deferUntil(SAP, openUntil);
      Assert.isTrue(
        deferred >= openUntil && deferred <= openUntil.addMinutes(5),
        'Within [openUntil, openUntil + cooldown], got ' + deferred
      );
    }
  }

  @IsTest
  static void theDispatcherDefersWhileOpenWithoutUsingAnAttempt() {
    policy(1, 5);
    IntegrationCircuitBreaker breaker = new IntegrationCircuitBreaker();
    breaker.record(SAP, http(503), 'RETRYABLE');
    IntegrationRequest__c request = new IntegrationRequest__c(
      Integration__c = SAP,
      Handler__c = 'IntegrationDispatcherTest.ScriptedHandler',
      Payload__c = 'http:503',
      Attempts__c = 1,
      Dispatches__c = 3,
      DispatchToken__c = 'token'
    );
    Database.insert(request, AccessLevel.SYSTEM_MODE);
    IntegrationDispatcher dispatcher = new IntegrationDispatcher(
      new ConfiguredFailureClassifier(
        new List<FailureClassificationRule__mdt>()
      ),
      breaker
    );

    dispatcher.attempt(IntegrationDispatcher.load(request.Id));

    IntegrationRequest__c saved = IntegrationDispatcher.load(request.Id);
    Assert.areEqual(1, saved.Attempts__c, 'No attempt made or counted');
    Assert.areEqual(
      2,
      saved.Dispatches__c,
      'The dispatch that made no attempt is given back'
    );
    Assert.areEqual(
      IntegrationDispatcher.QUEUED,
      saved.Status__c,
      'Still Queued'
    );
    Assert.isNull(saved.DispatchToken__c, 'Released for the next dispatch');
    Assert.isTrue(
      saved.NextAttemptAt__c >= circuit().OpenUntil__c,
      'Waits at least until the circuit lets attempts through'
    );
  }

  @IsTest
  static void theDispatcherCountsItsOutcomes() {
    policy(2, 5);
    IntegrationDispatcher dispatcher = new IntegrationDispatcher(
      new ConfiguredFailureClassifier(
        new List<FailureClassificationRule__mdt>()
      ),
      new IntegrationCircuitBreaker()
    );

    for (Integer i = 0; i < 2; i++) {
      IntegrationRequest__c request = new IntegrationRequest__c(
        Integration__c = SAP,
        Handler__c = 'IntegrationDispatcherTest.ScriptedHandler',
        Payload__c = 'http:503'
      );
      Database.insert(request, AccessLevel.SYSTEM_MODE);
      dispatcher.attempt(IntegrationDispatcher.load(request.Id));
    }

    Assert.areEqual(
      IntegrationCircuitBreaker.OPEN,
      circuit().State__c,
      'Two 503s from two requests open the integration\'s circuit'
    );
  }
}
