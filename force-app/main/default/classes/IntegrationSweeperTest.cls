/**
 * Tests for IntegrationSweeper: which requests it selects, that a sweep gets them attempted, and
 * scheduling.
 *
 * ApexUnitTestClassShouldHaveRunAs is suppressed: ledger access is system mode by design.
 */
@IsTest
@SuppressWarnings('PMD.ApexUnitTestClassShouldHaveRunAs')
private class IntegrationSweeperTest {
  private static final String HANDLER = 'IntegrationSweeperTest.SucceedingHandler';

  /** Always succeeds. */
  public class SucceedingHandler implements IntegrationRequestHandler {
    public IntegrationFailure handle(IntegrationRequest__c request) {
      return null;
    }
  }

  private static IntegrationRequest__c request(
    String status,
    Integer dueInMinutes,
    String token
  ) {
    IntegrationRequest__c request = new IntegrationRequest__c(
      Integration__c = 'SAP_PI_Orders',
      Handler__c = HANDLER,
      Payload__c = 'ok',
      Status__c = status,
      NextAttemptAt__c = dueInMinutes == null
        ? null
        : System.now().addMinutes(dueInMinutes),
      DispatchToken__c = token
    );
    Database.insert(request, AccessLevel.SYSTEM_MODE);
    return request;
  }

  @IsTest
  static void selectsDueUnownedRequestsAndOrphans() {
    Map<String, IntegrationRequest__c> requests = new Map<String, IntegrationRequest__c>{
      'due, no job' => request('Queued', -1, null),
      'no due time' => request('Queued', null, null),
      'orphan: due 20 minutes ago, job never finished' => request(
        'Queued',
        -20,
        'old'
      ),
      'owned: due 5 minutes ago, job waiting' => request('Queued', -5, 'live'),
      'not due yet' => request('Queued', 30, null),
      'succeeded' => request('Succeeded', -60, null),
      'needs attention' => request('NeedsAttention', -60, null)
    };
    Set<String> shouldBeSelected = new Set<String>{
      'due, no job',
      'no due time',
      'orphan: due 20 minutes ago, job never finished'
    };

    Set<Id> selected = new Set<Id>();
    Database.QueryLocatorIterator rows = new IntegrationSweeper()
      .start(null)
      .iterator();
    while (rows.hasNext()) {
      selected.add(rows.next().Id);
    }

    List<String> wrong = new List<String>();
    for (String label : requests.keySet()) {
      Boolean expected = shouldBeSelected.contains(label);
      if (selected.contains(requests.get(label).Id) != expected) {
        wrong.add(label + (expected ? ': missed' : ': selected wrongly'));
      }
    }
    Assert.areEqual(
      0,
      wrong.size(),
      'Wrong selection: ' + String.join(wrong, '; ')
    );
  }

  @IsTest
  static void aSweepGetsAnOrphanAttempted() {
    IntegrationRequest__c orphan = request('Queued', -20, 'old');

    Test.startTest();
    Database.executeBatch(new IntegrationSweeper(), 1);
    Test.stopTest();

    IntegrationRequest__c saved = IntegrationDispatcher.load(orphan.Id);
    Assert.areEqual(
      IntegrationDispatcher.SUCCEEDED,
      saved.Status__c,
      'The orphan ran'
    );
    Assert.areEqual(1, saved.Dispatches__c, 'Dispatched once by the sweep');
  }

  @IsTest
  static void theScheduleStartsASweep() {
    Test.startTest();
    new IntegrationSweeper().execute((SchedulableContext) null);
    Test.stopTest();

    Assert.areEqual(
      1,
      [
        SELECT COUNT()
        FROM AsyncApexJob
        WHERE JobType = 'BatchApex' AND ApexClass.Name = 'IntegrationSweeper'
      ],
      'One sweep batch ran'
    );
  }

  @IsTest
  static void schedulesEveryFifteenMinutesAndUnschedules() {
    List<Id> jobIds = IntegrationSweeper.schedule();

    List<CronTrigger> triggers = [
      SELECT CronExpression, CronJobDetail.Name
      FROM CronTrigger
      WHERE Id IN :jobIds
    ];
    Set<String> expressions = new Set<String>();
    for (CronTrigger scheduled : triggers) {
      expressions.add(scheduled.CronExpression);
    }
    Assert.areEqual(
      new Set<String>{
        '0 0 * * * ?',
        '0 15 * * * ?',
        '0 30 * * * ?',
        '0 45 * * * ?'
      },
      expressions,
      'Four hourly entries, 15 minutes apart'
    );
    Assert.areEqual(
      jobIds,
      IntegrationSweeper.schedule(),
      'Scheduling again keeps the same four jobs instead of failing'
    );
    Assert.areEqual(4, IntegrationSweeper.unschedule(), 'All four removed');
    Assert.areEqual(
      0,
      [SELECT COUNT() FROM CronTrigger WHERE Id IN :jobIds],
      'Nothing left scheduled'
    );
  }
}
