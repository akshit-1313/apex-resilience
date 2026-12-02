/**
 * Pins the platform behaviour the request ledger relies on, so a metadata change that breaks it
 * fails here instead of in dispatch: field defaults, the unique case-sensitive idempotency key, and
 * the restricted Status__c picklist.
 *
 * Every read and write is in system mode, as the library's own are: at API 67 plain DML enforces
 * field-level security, and the ledger is internal state no caller should need field access to.
 *
 * ApexUnitTestClassShouldHaveRunAs is suppressed: these tests check field definitions and index
 * behaviour, which don't depend on the running user.
 */
@IsTest
@SuppressWarnings('PMD.ApexUnitTestClassShouldHaveRunAs')
private class IntegrationRequestLedgerTest {
  private static IntegrationRequest__c request(String idempotencyKey) {
    return new IntegrationRequest__c(
      Integration__c = 'SAP_PI_Orders',
      Handler__c = 'SomeHandler',
      IdempotencyKey__c = idempotencyKey
    );
  }

  @IsTest
  static void newRequestsStartQueuedWithDefaultCounters() {
    IntegrationRequest__c inserted = request(null);
    Database.insert(inserted, AccessLevel.SYSTEM_MODE);

    IntegrationRequest__c saved = [
      SELECT
        Name,
        Status__c,
        Attempts__c,
        MaxAttempts__c,
        SameFailureCount__c,
        Dispatches__c
      FROM IntegrationRequest__c
      WHERE Id = :inserted.Id
      WITH SYSTEM_MODE
    ];
    List<String> problems = new List<String>();
    if (saved.Status__c != 'Queued') {
      problems.add('Status__c: ' + saved.Status__c);
    }
    if (
      saved.Attempts__c != 0 ||
      saved.SameFailureCount__c != 0 ||
      saved.Dispatches__c != 0
    ) {
      problems.add('counters must start at 0');
    }
    if (saved.MaxAttempts__c != 5) {
      problems.add('MaxAttempts__c: ' + saved.MaxAttempts__c);
    }
    if (!saved.Name.startsWith('IR-')) {
      problems.add('Name: ' + saved.Name);
    }

    Assert.areEqual(
      0,
      problems.size(),
      'Wrong defaults: ' + String.join(problems, '; ')
    );
  }

  @IsTest
  static void idempotencyKeyIsUniqueAndCaseSensitive() {
    Database.insert(request('ORDER-4711'), AccessLevel.SYSTEM_MODE);
    List<Database.SaveResult> results = Database.insert(
      new List<IntegrationRequest__c>{
        request('order-4711'),
        request('ORDER-4711')
      },
      false,
      AccessLevel.SYSTEM_MODE
    );

    Assert.isTrue(
      results[0].isSuccess(),
      'Keys differing only in case are different keys'
    );
    Assert.areEqual(
      StatusCode.DUPLICATE_VALUE,
      results[1].isSuccess() ? null : results[1].getErrors()[0].getStatusCode(),
      'A repeated key must be rejected by the unique index'
    );
  }

  @IsTest
  static void statusRejectsUnknownValues() {
    IntegrationRequest__c badStatus = request(null);
    badStatus.Status__c = 'Processing';

    Database.SaveResult result = Database.insert(
      badStatus,
      false,
      AccessLevel.SYSTEM_MODE
    );

    Assert.areEqual(
      StatusCode.INVALID_OR_NULL_FOR_RESTRICTED_PICKLIST,
      result.isSuccess() ? null : result.getErrors()[0].getStatusCode(),
      'Status__c is a restricted picklist'
    );
  }
}
