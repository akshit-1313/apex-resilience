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
      new List<String>{ saved.Name + '-r0', saved.Name + '-r0' },
      erp.idempotencyKeys,
      'Both calls carried the same key: request number and payload revision'
    );
    Assert.areEqual(
      saved.Name + '-r0',
      ExampleOrderHandler.idempotencyKey(
        (IntegrationRequest__c) JSON.deserialize(
          JSON.serialize(new Map<String, String>{ 'Name' => saved.Name }),
          IntegrationRequest__c.class
        )
      ),
      'A request with no revision, such as one from before 0.3.0, counts as revision 0'
    );
  }

  @IsTest
  static void aFixedOpportunityIsRebuiltAndSentWithANewKey() {
    Opportunity opportunity = new Opportunity(
      Name = '4711',
      StageName = 'Closed Won',
      CloseDate = Date.today(),
      Amount = 100
    );
    insert opportunity;
    // The order failed as NeedsAttention with the amount it had then; someone has since fixed it.
    IntegrationRequest__c request = new IntegrationRequest__c(
      Integration__c = 'Example_Orders',
      Handler__c = 'ExampleOrderHandler',
      Payload__c = '{"orderNumber":"4711","amount":null}',
      SourceRecordId__c = opportunity.Id,
      Status__c = 'NeedsAttention',
      Attempts__c = 1,
      MaxAttempts__c = 5,
      Replays__c = 0,
      PayloadRevision__c = 0
    );
    Database.insert(request, AccessLevel.SYSTEM_MODE);
    Database.insert(
      new IntegrationAttempt__c(
        Request__c = request.Id,
        Round__c = 0,
        AttemptNumber__c = 1,
        Outcome__c = 'NeedsAttention',
        Verdict__c = 'TERMINAL',
        Payload__c = request.Payload__c,
        PayloadRevision__c = 0
      ),
      AccessLevel.SYSTEM_MODE
    );
    ScriptedErp erp = new ScriptedErp(new List<Integer>{ 201 }, '');
    Test.setMock(HttpCalloutMock.class, erp);

    Test.startTest();
    Map<Id, String> skipped = IntegrationRequestReplay.rebuildAndReplay(
      new Set<Id>{ request.Id }
    );
    Test.stopTest();

    IntegrationRequest__c saved = [
      SELECT Name, Status__c, Payload__c, PayloadRevision__c
      FROM IntegrationRequest__c
      WHERE Id = :request.Id
      WITH SYSTEM_MODE
    ];
    Opportunity fixed = [
      SELECT Name, Amount
      FROM Opportunity
      WHERE Id = :opportunity.Id
      WITH SYSTEM_MODE
    ];
    Assert.isTrue(skipped.isEmpty(), 'Nothing skipped: ' + skipped);
    Assert.areEqual(
      'Succeeded ' + ExampleOrderHandler.orderJson(fixed),
      saved.Status__c + ' ' + saved.Payload__c,
      'Sent the order rebuilt from the fixed Opportunity'
    );
    Assert.areEqual(
      new List<String>{ saved.Name + '-r1' },
      erp.idempotencyKeys,
      'A corrected order gets a new key, so the ERP does not answer it with the old result'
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
