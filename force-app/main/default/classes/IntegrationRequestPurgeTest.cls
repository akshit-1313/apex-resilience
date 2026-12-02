/**
 * Tests for IntegrationRequestPurge.
 *
 * ApexUnitTestClassShouldHaveRunAs is suppressed: ledger access is system mode by design.
 */
@IsTest
@SuppressWarnings('PMD.ApexUnitTestClassShouldHaveRunAs')
private class IntegrationRequestPurgeTest {
  private static IntegrationRequest__c request(
    String status,
    Integer completedDaysAgo
  ) {
    IntegrationRequest__c request = new IntegrationRequest__c(
      Integration__c = 'SAP_PI_Orders',
      Handler__c = 'AnyHandler',
      Status__c = status,
      CompletedAt__c = completedDaysAgo == null
        ? null
        : System.now().addDays(-completedDaysAgo)
    );
    Database.insert(request, AccessLevel.SYSTEM_MODE);
    return request;
  }

  @IsTest
  static void deletesOnlyOldSucceededRequests() {
    Map<String, IntegrationRequest__c> requests = new Map<String, IntegrationRequest__c>{
      'succeeded 31 days ago' => request('Succeeded', 31),
      'succeeded 29 days ago' => request('Succeeded', 29),
      'dead-lettered, old' => request('DeadLettered', 90),
      'needs attention, old' => request('NeedsAttention', 90),
      'queued' => request('Queued', null)
    };

    Test.startTest();
    Database.executeBatch(new IntegrationRequestPurge());
    Test.stopTest();

    Set<Id> remaining = new Map<Id, IntegrationRequest__c>(
        [SELECT Id FROM IntegrationRequest__c WITH SYSTEM_MODE]
      )
      .keySet();
    List<String> wrong = new List<String>();
    for (String label : requests.keySet()) {
      Boolean shouldBeDeleted = label == 'succeeded 31 days ago';
      if (remaining.contains(requests.get(label).Id) == shouldBeDeleted) {
        wrong.add(label + (shouldBeDeleted ? ': kept' : ': deleted'));
      }
    }
    Assert.areEqual(
      0,
      wrong.size(),
      'Wrong purge: ' + String.join(wrong, '; ')
    );
    // emptyRecycleBin hard-deletes asynchronously, so an ALL ROWS query may still see the row: not
    // something a test can assert reliably.
  }

  @IsTest
  static void retentionIsConfigurableButAtLeastOneDay() {
    IntegrationRequest__c twoDaysOld = request('Succeeded', 2);

    Test.startTest();
    Database.executeBatch(new IntegrationRequestPurge(1));
    Test.stopTest();

    Assert.areEqual(
      0,
      [
        SELECT COUNT()
        FROM IntegrationRequest__c
        WHERE Id = :twoDaysOld.Id
        WITH SYSTEM_MODE
      ],
      'A 1-day retention purges a 2-day-old request'
    );
    List<Integer> invalid = new List<Integer>{ null, 0, -5 };
    for (Integer days : invalid) {
      try {
        new IntegrationRequestPurge(days);
        Assert.fail('Retention ' + days + ' should be rejected');
      } catch (IllegalArgumentException expected) {
        Assert.isTrue(
          expected.getMessage().contains('at least 1 day'),
          'The message says why: ' + expected.getMessage()
        );
      }
    }
  }

  @IsTest
  static void schedulesDailyAndRunsFromTheSchedule() {
    Test.startTest();
    new IntegrationRequestPurge().execute((SchedulableContext) null);
    Test.stopTest();
    // Scheduled after stopTest: a job scheduled inside a test fires at stopTest.
    Id jobId = IntegrationRequestPurge.schedule();

    Assert.areEqual(
      '0 0 2 * * ?',
      [SELECT CronExpression FROM CronTrigger WHERE Id = :jobId].CronExpression,
      'Daily at 02:00'
    );
    Assert.areEqual(
      1,
      [
        SELECT COUNT()
        FROM AsyncApexJob
        WHERE
          JobType = 'BatchApex'
          AND ApexClass.Name = 'IntegrationRequestPurge'
      ],
      'The schedule starts a purge batch'
    );
  }
}
