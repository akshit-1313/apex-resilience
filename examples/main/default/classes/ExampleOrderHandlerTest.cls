/**
 * Tests for the example handler, end to end: submit, the Queueable, the Finalizer's retry and the
 * example override rule, with callouts mocked.
 *
 * ApexUnitTestClassShouldHaveRunAs is suppressed: the example does no data access of its own.
 */
@IsTest
@SuppressWarnings('PMD.ApexUnitTestClassShouldHaveRunAs')
private class ExampleOrderHandlerTest {
  /** Answers with the given responses in order, and records the Idempotency-Key of each call. */
  private class ScriptedErp implements HttpCalloutMock {
    private final List<Integer> statusCodes;
    private final String body;
    private final List<String> idempotencyKeys = new List<String>();

    ScriptedErp(List<Integer> statusCodes, String body) {
      this.statusCodes = statusCodes;
      this.body = body;
    }

    public HttpResponse respond(HttpRequest call) {
      idempotencyKeys.add(call.getHeader('Idempotency-Key'));
      HttpResponse response = new HttpResponse();
      Integer index = Math.min(idempotencyKeys.size(), statusCodes.size()) - 1;
      response.setStatusCode(statusCodes[index]);
      response.setBody(body);
      return response;
    }
  }

  private static Id submitOrder() {
    return IntegrationRequests.submit(
      new IntegrationRequest__c(
        Integration__c = 'Example_Orders',
        Handler__c = 'ExampleOrderHandler',
        Payload__c = '{"orderNumber":"4711"}',
        IdempotencyKey__c = 'ORDER-4711'
      )
    );
  }

  @IsTest
  static void aBusyErpIsRetriedWithTheSameIdempotencyKey() {
    ScriptedErp erp = new ScriptedErp(new List<Integer>{ 503, 201 }, '');
    Test.setMock(HttpCalloutMock.class, erp);

    Test.startTest();
    Id requestId = submitOrder();
    Test.stopTest();

    IntegrationRequest__c saved = [
      SELECT Name, Status__c, Attempts__c
      FROM IntegrationRequest__c
      WHERE Id = :requestId
      WITH SYSTEM_MODE
    ];
    Assert.areEqual('Succeeded', saved.Status__c, 'The retry succeeded');
    Assert.areEqual(2, saved.Attempts__c, 'A 503, then a 201');
    Assert.areEqual(
      new List<String>{ saved.Name, saved.Name },
      erp.idempotencyKeys,
      'Both calls carried the request number as the Idempotency-Key'
    );
  }

  @IsTest
  static void theExampleRuleMakesAMissingMaterialTerminal() {
    Test.setMock(
      HttpCalloutMock.class,
      new ScriptedErp(
        new List<Integer>{ 500 },
        '{"error":"Material does not exist: M-100"}'
      )
    );

    Test.startTest();
    Id requestId = submitOrder();
    Test.stopTest();

    IntegrationRequest__c saved = [
      SELECT
        Status__c,
        Attempts__c,
        (SELECT Verdict__c FROM Attempts__r WHERE IsLatest__c = TRUE)
      FROM IntegrationRequest__c
      WHERE Id = :requestId
      WITH SYSTEM_MODE
    ];
    Assert.areEqual(
      'NeedsAttention TERMINAL',
      saved.Status__c + ' ' + saved.Attempts__r[0].Verdict__c,
      'Without the rule a 500 is RETRYABLE; the rule makes it TERMINAL'
    );
    Assert.areEqual(1, saved.Attempts__c, 'Not retried');
  }
}
