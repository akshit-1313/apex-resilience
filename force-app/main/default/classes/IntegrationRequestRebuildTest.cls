/**
 * Tests for Rebuild & Replay: IntegrationRequestReplay.rebuildAndReplay, the payload revision, and
 * the IntegrationRequestRebuild Flow action. Accounts stand in for the source records.
 *
 * ApexUnitTestClassShouldHaveRunAs is suppressed: ledger access is system mode by design, and
 * IntegrationRequestSharingTest covers replay as another user.
 */
@IsTest
@SuppressWarnings('PMD.ApexUnitTestClassShouldHaveRunAs')
private class IntegrationRequestRebuildTest {
  private static final String BUILDER = 'IntegrationRequestRebuildTest.AccountBuilder';
  private static final String THROWING = 'IntegrationRequestRebuildTest.ThrowingBuilder';
  private static final String NOT_A_BUILDER = 'IntegrationRequestRebuildTest.PlainHandler';

  /** Builds "account:<Name>" for each Account that exists. */
  public class AccountBuilder implements IntegrationRequestHandler, IntegrationPayloadBuilder {
    public IntegrationFailure handle(IntegrationRequest__c request) {
      return null;
    }

    public Map<Id, String> buildPayloads(Set<Id> sourceRecordIds) {
      Map<Id, String> payloads = new Map<Id, String>();
      for (Account account : [
        SELECT Id, Name
        FROM Account
        WHERE Id IN :sourceRecordIds
        WITH SYSTEM_MODE
      ]) {
        payloads.put(account.Id, 'account:' + account.Name);
      }
      return payloads;
    }
  }

  /** A builder with a bug. */
  public class ThrowingBuilder implements IntegrationRequestHandler, IntegrationPayloadBuilder {
    public IntegrationFailure handle(IntegrationRequest__c request) {
      return null;
    }

    public Map<Id, String> buildPayloads(Set<Id> sourceRecordIds) {
      throw new IllegalArgumentException('builder bug');
    }
  }

  /** A handler that can't rebuild. */
  public class PlainHandler implements IntegrationRequestHandler {
    public IntegrationFailure handle(IntegrationRequest__c request) {
      return null;
    }
  }

  private static Id account(String name) {
    Account account = new Account(Name = name);
    insert account;
    return account.Id;
  }

  // A NeedsAttention request whose latest attempt sent its payload.
  private static IntegrationRequest__c parked(
    String handler,
    String sourceRecordId,
    String payload
  ) {
    IntegrationRequest__c request = new IntegrationRequest__c(
      Integration__c = 'SAP_PI_Orders',
      Handler__c = handler,
      Payload__c = payload,
      SourceRecordId__c = sourceRecordId,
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
        Payload__c = payload,
        PayloadRevision__c = 0
      ),
      AccessLevel.SYSTEM_MODE
    );
    return request;
  }

  private static IntegrationRequest__c reload(Id requestId) {
    return [
      SELECT Status__c, Payload__c, PayloadRevision__c, Replays__c
      FROM IntegrationRequest__c
      WHERE Id = :requestId
      WITH SYSTEM_MODE
    ];
  }

  @IsTest
  static void aRebuiltPayloadIsSentWithANewRevision() {
    IntegrationRequest__c request = parked(
      BUILDER,
      account('Acme Fixed'),
      'account:Acme Broken'
    );

    Map<Id, String> skipped = IntegrationRequestReplay.rebuildAndReplay(
      new Set<Id>{ request.Id }
    );

    IntegrationRequest__c saved = reload(request.Id);
    Assert.isTrue(skipped.isEmpty(), 'Nothing skipped: ' + skipped);
    Assert.areEqual(
      'Queued account:Acme Fixed 1 1',
      String.join(
        new List<Object>{
          saved.Status__c,
          saved.Payload__c,
          saved.PayloadRevision__c,
          saved.Replays__c
        },
        ' '
      ),
      'Replayed with the payload rebuilt from the source, as revision 1'
    );
  }

  @IsTest
  static void anUnchangedRebuildKeepsTheRevision() {
    IntegrationRequest__c request = parked(
      BUILDER,
      account('Acme'),
      'account:Acme'
    );

    IntegrationRequestReplay.rebuildAndReplay(new Set<Id>{ request.Id });

    Assert.areEqual(
      0,
      reload(request.Id).PayloadRevision__c,
      'The same body keeps its revision, so the receiver may treat it as a duplicate'
    );
  }

  @IsTest
  static void theRevisionGoesUpOnlyForADifferentPayload() {
    IntegrationRequest__c request = new IntegrationRequest__c(
      PayloadRevision__c = 3
    );
    request.Id =
      IntegrationRequest__c.SObjectType.getDescribe(
          SObjectDescribeOptions.DEFERRED
        )
        .getKeyPrefix() + '000000000001';
    // Each row: the payload to send, what the latest attempt sent ("<none>": no attempt rows).
    Map<List<String>, Integer> expected = new Map<List<String>, Integer>{
      new List<String>{ 'a', 'a' } => 3,
      new List<String>{ 'b', 'a' } => 4,
      new List<String>{ 'A', 'a' } => 4,
      new List<String>{ null, null } => 3,
      new List<String>{ 'a', null } => 4,
      new List<String>{ 'a', '<none>' } => 4
    };
    List<String> mismatches = new List<String>();

    for (List<String> row : expected.keySet()) {
      Map<Id, String> lastSent = new Map<Id, String>();
      if (row[1] != '<none>') {
        lastSent.put(request.Id, row[1]);
      }
      Integer revision = IntegrationRequestReplay.revisionFor(
        request,
        row[0],
        lastSent
      );
      if (revision != expected.get(row)) {
        mismatches.add(
          row + ': expected ' + expected.get(row) + ', got ' + revision
        );
      }
    }

    Assert.areEqual(
      0,
      mismatches.size(),
      'A case-only change counts, and no history counts as new: ' +
      String.join(mismatches, '; ')
    );
  }

  @IsTest
  static void aRequestThatCannotBeRebuiltIsSkippedWithItsReason() {
    Id deleted = account('Gone');
    Map<String, IntegrationRequest__c> requests = new Map<String, IntegrationRequest__c>{
      'good' => parked(BUILDER, account('Acme'), 'old'),
      'no source' => parked(BUILDER, null, 'old'),
      'not an Id' => parked(BUILDER, 'ORDER-4711', 'old'),
      'deleted source' => parked(BUILDER, deleted, 'old'),
      'not a builder' => parked(NOT_A_BUILDER, account('Plain'), 'old'),
      'builder throws' => parked(THROWING, account('Bug'), 'old')
    };
    delete new Account(Id = deleted);
    IntegrationRequest__c succeeded = parked(BUILDER, account('Done'), 'old');
    succeeded.Status__c = 'Succeeded';
    Database.update(succeeded, AccessLevel.SYSTEM_MODE);
    requests.put('not replayable', succeeded);
    Map<String, String> expectedReason = new Map<String, String>{
      'no source' => IntegrationRequestReplay.NO_SOURCE,
      'not an Id' => IntegrationRequestReplay.NO_SOURCE,
      'deleted source' => 'may have been deleted',
      'not a builder' => 'does not implement IntegrationPayloadBuilder',
      'builder throws' => 'System.IllegalArgumentException: builder bug',
      'not replayable' => IntegrationRequestReplay.NOT_REPLAYABLE
    };
    Set<Id> ids = new Set<Id>();
    for (IntegrationRequest__c request : requests.values()) {
      ids.add(request.Id);
    }

    Map<Id, String> skipped = IntegrationRequestReplay.rebuildAndReplay(ids);

    List<String> problems = new List<String>();
    for (String label : expectedReason.keySet()) {
      Id requestId = requests.get(label).Id;
      String reason = skipped.get(requestId);
      if (reason == null || !reason.contains(expectedReason.get(label))) {
        problems.add(label + ': ' + reason);
      }
      if (reload(requestId).Payload__c != 'old') {
        problems.add(label + ': its payload changed');
      }
    }
    if (skipped.containsKey(requests.get('good').Id)) {
      problems.add('good: skipped');
    }
    Assert.areEqual(
      0,
      problems.size(),
      'Each skipped request keeps its payload and says why: ' +
      String.join(problems, '; ')
    );
    Assert.areEqual(
      'Queued account:Acme',
      reload(requests.get('good').Id).Status__c +
        ' ' +
        reload(requests.get('good').Id).Payload__c,
      'The request that could be rebuilt was replayed anyway'
    );
  }

  @IsTest
  static void theFlowActionReportsEachRequest() {
    IntegrationRequest__c good = parked(BUILDER, account('Acme'), 'old');
    IntegrationRequest__c noSource = parked(BUILDER, null, 'old');

    List<IntegrationRequestRebuild.Result> results = IntegrationRequestRebuild.rebuildFromFlow(
      new List<Id>{ good.Id, null, noSource.Id }
    );

    List<String> messages = new List<String>();
    for (IntegrationRequestRebuild.Result result : results) {
      messages.add(result.message);
    }
    Assert.areEqual(
      new List<String>{
        IntegrationRequestRebuild.REBUILT,
        IntegrationRequestRebuild.NO_REQUEST,
        IntegrationRequestReplay.NO_SOURCE
      },
      messages,
      'One message per request, in order'
    );
    Assert.areEqual(
      IntegrationRequestRebuild.NO_REQUEST,
      IntegrationRequestRebuild.rebuildFromFlow(new List<Id>{ null })[0]
        .message,
      'With no request at all, nothing is rebuilt'
    );
  }

  @IsTest
  static void anAttemptRecordsTheRevisionItSent() {
    IntegrationRequest__c request = parked(BUILDER, null, 'payload');
    request.PayloadRevision__c = 2;
    request.Status__c = 'Queued';
    Database.update(request, AccessLevel.SYSTEM_MODE);

    new IntegrationDispatcher().attempt(IntegrationDispatcher.load(request.Id));

    IntegrationAttempt__c attempt = [
      SELECT PayloadRevision__c, Outcome__c
      FROM IntegrationAttempt__c
      WHERE Request__c = :request.Id AND IsLatest__c = TRUE
      WITH SYSTEM_MODE
    ];
    Assert.areEqual(
      'Succeeded 2',
      attempt.Outcome__c + ' ' + attempt.PayloadRevision__c,
      'The attempt row says which revision was sent'
    );
  }
}
