/**
 * Tests for IntegrationRequestReplay.
 *
 * ApexUnitTestClassShouldHaveRunAs is suppressed: ledger access is system mode by design.
 */
@IsTest
@SuppressWarnings('PMD.ApexUnitTestClassShouldHaveRunAs')
private class IntegrationRequestReplayTest {
  private static final String HANDLER = 'IntegrationRequestReplayTest.SucceedingHandler';

  /** Always succeeds: the cause has been fixed. */
  public class SucceedingHandler implements IntegrationRequestHandler {
    public IntegrationFailure handle(IntegrationRequest__c request) {
      return null;
    }
  }

  private static IntegrationRequest__c failed(String status) {
    IntegrationRequest__c request = new IntegrationRequest__c(
      Integration__c = 'SAP_PI_Orders',
      Handler__c = HANDLER,
      Payload__c = 'order',
      Status__c = status,
      Attempts__c = 5,
      MaxAttempts__c = 5,
      Replays__c = 0,
      Dispatches__c = 9
    );
    Database.insert(request, AccessLevel.SYSTEM_MODE);
    Database.insert(
      new IntegrationAttempt__c(
        Request__c = request.Id,
        Round__c = 0,
        AttemptNumber__c = 5,
        Outcome__c = status == 'Succeeded' ? 'Succeeded' : 'DeadLettered',
        Verdict__c = status == 'Succeeded' ? null : 'POISON',
        Signature__c = 'abc',
        Error__c = 'Material does not exist'
      ),
      AccessLevel.SYSTEM_MODE
    );
    return request;
  }

  @IsTest
  static void replaysOnlyRequestsAPersonMustDealWith() {
    Map<String, IntegrationRequest__c> requests = new Map<String, IntegrationRequest__c>{
      'NeedsAttention' => failed('NeedsAttention'),
      'DeadLettered' => failed('DeadLettered'),
      'Succeeded' => failed('Succeeded'),
      'Queued' => failed('Queued')
    };
    Set<Id> ids = new Set<Id>();
    for (IntegrationRequest__c request : requests.values()) {
      ids.add(request.Id);
    }

    Integer replayed = IntegrationRequestReplay.replay(ids);

    Assert.areEqual(
      2,
      replayed,
      'Only NeedsAttention and DeadLettered are replayed'
    );
    IntegrationRequest__c restarted = IntegrationDispatcher.load(
      requests.get('DeadLettered').Id
    );
    Assert.areEqual(
      IntegrationDispatcher.QUEUED,
      restarted.Status__c,
      'Queued again'
    );
    Assert.areEqual(0, restarted.Attempts__c, 'Attempts start over');
    Assert.areEqual(
      1,
      restarted.Replays__c,
      'A new round: earlier failures no longer count towards a run'
    );
    List<IntegrationAttempt__c> history = [
      SELECT Error__c, IsLatest__c
      FROM IntegrationAttempt__c
      WHERE Request__c = :restarted.Id
      WITH SYSTEM_MODE
    ];
    Assert.areEqual(
      'Material does not exist false',
      history[0].Error__c + ' ' + history[0].IsLatest__c,
      'The failed attempt stays as history, no longer the latest'
    );
    Assert.areEqual(
      1,
      restarted.Dispatches__c,
      'Dispatched once since the replay'
    );
    Assert.areEqual(
      'Succeeded',
      IntegrationDispatcher.load(requests.get('Succeeded').Id).Status__c,
      'A succeeded request is left alone'
    );
  }

  @IsTest
  static void aReplayedRequestRunsAgain() {
    IntegrationRequest__c request = failed('NeedsAttention');

    Test.startTest();
    IntegrationRequestReplay.replayFromFlow(new List<Id>{ request.Id });
    Test.stopTest();

    IntegrationRequest__c saved = IntegrationDispatcher.load(request.Id);
    Assert.areEqual(
      IntegrationDispatcher.SUCCEEDED,
      saved.Status__c,
      'The fixed request succeeded'
    );
    Assert.areEqual(1, saved.Attempts__c, 'One attempt after the replay');
  }

  @IsTest
  static void replayFromFlowFailsWhenNothingCouldBeReplayed() {
    IntegrationRequest__c succeeded = failed('Succeeded');
    String message;

    IntegrationRequestReplay.replayFromFlow(new List<Id>());
    try {
      IntegrationRequestReplay.replayFromFlow(new List<Id>{ succeeded.Id });
    } catch (IntegrationRequestReplay.ReplayException expected) {
      message = expected.getMessage();
    }

    Assert.isTrue(
      message != null && message.startsWith('None of the 1 requests'),
      'The person who clicked replay is told nothing was replayed: ' + message
    );
  }
}
