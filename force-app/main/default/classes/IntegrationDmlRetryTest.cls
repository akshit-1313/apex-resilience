/**
 * Tests for IntegrationDmlRetry. A real row lock needs two concurrent transactions, which a test
 * can't produce, so an override rule makes a reproducible error (a missing required Name) count as
 * RETRYABLE, the way an admin would for any error they know to be transient.
 *
 * ApexUnitTestClassShouldHaveRunAs is suppressed: the helper's DML runs as the calling user, and
 * these tests check classification and queueing, not access.
 */
@IsTest
@SuppressWarnings('PMD.ApexUnitTestClassShouldHaveRunAs')
private class IntegrationDmlRetryTest {
  private static final String BATCH = 'Account_Sync_Batch';

  private static void treatMissingNameAsRetryable() {
    IntegrationDmlRetry.classifierForTest = new ConfiguredFailureClassifier(
      new List<FailureClassificationRule__mdt>{
        new FailureClassificationRule__mdt(
          DeveloperName = 'MissingNameIsTransient',
          MasterLabel = 'MissingNameIsTransient',
          FailureKind__c = 'DML_ERRORS',
          ErrorMessage__c = 'REQUIRED_FIELD_MISSING',
          Verdict__c = 'RETRYABLE',
          Priority__c = 1,
          Active__c = true
        )
      }
    );
  }

  @IsTest
  static void retryableRowsAreQueuedAndTheRestReturned() {
    treatMissingNameAsRetryable();
    List<Account> accounts = new List<Account>{
      new Account(Name = 'Fine'),
      new Account(),
      new Account(Name = 'Also fine')
    };

    List<IntegrationDmlRetry.RowOutcome> outcomes = IntegrationDmlRetry.insertRecords(
      BATCH,
      accounts
    );

    Assert.isTrue(
      outcomes[0].success && outcomes[2].success,
      'Good rows are inserted'
    );
    Assert.isNull(
      outcomes[0].retryRequestId,
      'Nothing to retry for a good row'
    );
    Assert.areEqual(
      FailureClass.RETRYABLE,
      outcomes[1].verdict,
      'The failed row is RETRYABLE'
    );
    Assert.isNotNull(outcomes[1].retryRequestId, 'And queued on the ledger');
    IntegrationRequest__c queued = IntegrationDispatcher.load(
      outcomes[1].retryRequestId
    );
    Assert.areEqual(
      BATCH,
      queued.Integration__c,
      'Under the batch\'s integration name'
    );
    Assert.areEqual(
      'IntegrationDmlRetry.RetryHandler',
      queued.Handler__c,
      'With the retry handler'
    );
  }

  @IsTest
  static void otherFailuresAreReturnedNotQueued() {
    List<IntegrationDmlRetry.RowOutcome> outcomes = IntegrationDmlRetry.insertRecords(
      BATCH,
      new List<Account>{ new Account() }
    );

    Assert.isFalse(outcomes[0].success, 'Failed');
    Assert.areEqual(
      FailureClass.POISON,
      outcomes[0].verdict,
      'A missing required field is POISON by default'
    );
    Assert.isNull(
      outcomes[0].retryRequestId,
      'Bad data is the caller\'s to handle'
    );
    Assert.areEqual(
      StatusCode.REQUIRED_FIELD_MISSING,
      outcomes[0].errors[0].getStatusCode(),
      'With its errors'
    );
  }

  @IsTest
  static void theRetryHandlerReappliesAnUpdate() {
    Account account = new Account(Name = 'Before');
    insert account;
    account.Name = 'After';
    IntegrationRequest__c request = retryRequest('update', account);

    IntegrationFailure failure = new IntegrationDmlRetry.RetryHandler()
      .handle(request);

    Assert.isNull(failure, 'The update succeeded on retry');
    Assert.areEqual(
      'After',
      [SELECT Name FROM Account WHERE Id = :account.Id].Name,
      'Applied'
    );
  }

  @IsTest
  static void theRetryHandlerReappliesAnInsertAndReportsFailures() {
    IntegrationFailure inserted = new IntegrationDmlRetry.RetryHandler()
      .handle(retryRequest('insert', new Account(Name = 'Retried')));
    IntegrationFailure stillBad = new IntegrationDmlRetry.RetryHandler()
      .handle(retryRequest('insert', new Account()));

    Assert.isNull(inserted, 'The insert succeeded on retry');
    Assert.areEqual(
      1,
      [SELECT COUNT() FROM Account WHERE Name = 'Retried'],
      'Inserted'
    );
    Assert.areEqual(
      IntegrationFailure.FailureKind.DML_ERRORS,
      stillBad.kind,
      'A failing retry reports its DML errors for the dispatcher to classify'
    );
  }

  @IsTest
  static void updateRecordsQueuesALockedRow() {
    treatMissingNameAsRetryable();
    Account account = new Account(Name = 'Named');
    insert account;
    account.Name = null;

    List<IntegrationDmlRetry.RowOutcome> outcomes = IntegrationDmlRetry.updateRecords(
      BATCH,
      new List<Account>{ account }
    );

    Assert.isNotNull(outcomes[0].retryRequestId, 'The failed update is queued');
  }

  @IsTest
  static void aRowTooBigForThePayloadIsReturnedUnqueued() {
    treatMissingNameAsRetryable();
    IntegrationDmlRetry.maxPayloadLength = 100;

    List<IntegrationDmlRetry.RowOutcome> outcomes = IntegrationDmlRetry.insertRecords(
      BATCH,
      new List<Account>{ new Account(Description = 'x'.repeat(200)) }
    );

    Assert.areEqual(FailureClass.RETRYABLE, outcomes[0].verdict, 'RETRYABLE');
    Assert.isNull(
      outcomes[0].retryRequestId,
      'Too big for Payload__c, so returned to the caller instead of queued'
    );
  }

  private static IntegrationRequest__c retryRequest(
    String operation,
    Account account
  ) {
    IntegrationDmlRetry.Payload payload = new IntegrationDmlRetry.Payload();
    payload.operation = operation;
    payload.sobjectType = 'Account';
    payload.record = JSON.serialize(account);
    return new IntegrationRequest__c(
      Integration__c = BATCH,
      Payload__c = JSON.serialize(payload)
    );
  }
}
