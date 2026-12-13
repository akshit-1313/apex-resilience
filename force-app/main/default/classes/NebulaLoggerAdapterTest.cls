/**
 * Tests for NebulaLoggerAdapter. Nebula Logger isn't installed in this project's orgs, so a fake
 * Callable records the calls the adapter makes, using Nebula's documented action names and keys.
 *
 * ApexUnitTestClassShouldHaveRunAs is suppressed: logging doesn't depend on the running user.
 */
@IsTest
@SuppressWarnings('PMD.ApexUnitTestClassShouldHaveRunAs')
private class NebulaLoggerAdapterTest {
  private class FakeNebula implements Callable {
    final List<String> actions = new List<String>();
    final List<Map<String, Object>> entries = new List<Map<String, Object>>();
    Boolean fail = false;

    public Object call(String action, Map<String, Object> args) {
      if (fail) {
        throw new IllegalArgumentException('Nebula is broken');
      }
      actions.add(action);
      if (action == 'newEntry') {
        entries.add(args);
      }
      return new Map<String, Object>{ 'isSuccess' => true };
    }
  }

  private static IntegrationRequest__c request() {
    IntegrationRequest__c request = new IntegrationRequest__c(
      Integration__c = 'SAP_PI_Orders',
      Handler__c = 'IntegrationDispatcherTest.ScriptedHandler',
      Payload__c = 'http:503'
    );
    Database.insert(request, AccessLevel.SYSTEM_MODE);
    return IntegrationDispatcher.load(request.Id);
  }

  private static IntegrationFailure http(Integer statusCode) {
    HttpResponse response = new HttpResponse();
    response.setStatusCode(statusCode);
    response.setBody('Service Unavailable');
    return IntegrationFailure.fromResponse('SAP_PI_Orders', response);
  }

  @IsTest
  static void aRetryIsLoggedAtWarnAndAParkedRequestAtError() {
    FakeNebula nebula = new FakeNebula();
    NebulaLoggerAdapter.loggerForTest = nebula;
    IntegrationRequest__c request = request();

    NebulaLoggerAdapter.logFailedAttempt(
      request,
      new IntegrationAttempt__c(
        Outcome__c = 'Queued',
        Verdict__c = 'RETRYABLE',
        AttemptNumber__c = 1
      ),
      http(503)
    );
    NebulaLoggerAdapter.logFailedAttempt(
      request,
      new IntegrationAttempt__c(
        Outcome__c = 'NeedsAttention',
        Verdict__c = 'TERMINAL',
        AttemptNumber__c = 2
      ),
      http(404)
    );

    Assert.areEqual(
      new List<String>{ 'newEntry', 'saveLog', 'newEntry', 'saveLog' },
      nebula.actions,
      'Each failure is one entry, saved'
    );
    Assert.areEqual(
      'WARN',
      nebula.entries[0].get('loggingLevel'),
      'Will be retried'
    );
    Assert.areEqual(
      'ERROR',
      nebula.entries[1].get('loggingLevel'),
      'Needs a person'
    );
    Assert.areEqual(
      request.Id,
      nebula.entries[0].get('recordId'),
      'Linked to the request'
    );
    Assert.isTrue(
      ((String) nebula.entries[0].get('message')).contains('SAP_PI_Orders'),
      'The message names the integration'
    );
    Assert.areEqual(
      new List<String>{ 'apex-resilience', 'SAP_PI_Orders' },
      nebula.entries[0].get('tags'),
      'Tagged for filtering'
    );
  }

  @IsTest
  static void successesAreNotLogged() {
    FakeNebula nebula = new FakeNebula();
    NebulaLoggerAdapter.loggerForTest = nebula;

    NebulaLoggerAdapter.logFailedAttempt(
      request(),
      new IntegrationAttempt__c(Outcome__c = 'Succeeded'),
      null
    );

    Assert.areEqual(0, nebula.actions.size(), 'Nothing logged for a success');
  }

  @IsTest
  static void aBrokenLoggerNeverBreaksDispatch() {
    FakeNebula nebula = new FakeNebula();
    nebula.fail = true;
    NebulaLoggerAdapter.loggerForTest = nebula;

    IntegrationRequest__c outcome = new IntegrationDispatcher(
        new ConfiguredFailureClassifier(
          new List<FailureClassificationRule__mdt>()
        )
      )
      .attempt(request());

    Assert.areEqual(
      'Queued',
      outcome.Status__c,
      'The attempt was recorded anyway'
    );
  }

  @IsTest
  static void theDispatcherLogsFailedAttempts() {
    FakeNebula nebula = new FakeNebula();
    NebulaLoggerAdapter.loggerForTest = nebula;

    new IntegrationDispatcher(
        new ConfiguredFailureClassifier(
          new List<FailureClassificationRule__mdt>()
        )
      )
      .attempt(request());

    Assert.areEqual(1, nebula.entries.size(), 'The 503 was logged');
  }

  @IsTest
  static void withoutNebulaNothingHappens() {
    Assert.isFalse(
      NebulaLoggerAdapter.isAvailable(),
      'Nebula Logger is not installed in this project\'s orgs'
    );
    NebulaLoggerAdapter.logFailedAttempt(
      request(),
      new IntegrationAttempt__c(Outcome__c = 'Queued'),
      http(503)
    );
    Assert.isFalse(
      NebulaLoggerAdapter.isAvailable(),
      'Still no logger, and no error'
    );
  }
}
