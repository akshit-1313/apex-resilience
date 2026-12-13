/**
 * Tests of the ledger under record sharing. IntegrationRequest__c is Private, and system mode skips
 * object and field checks but not sharing, so these run as a Standard Platform User who doesn't own
 * the request: the library's bookkeeping must still find it, and replay must not.
 */
@IsTest
private class IntegrationRequestSharingTest {
  private static final String HANDLER = 'IntegrationRequestSharingTest.SucceedingHandler';

  /** Always succeeds. */
  public class SucceedingHandler implements IntegrationRequestHandler {
    public IntegrationFailure handle(IntegrationRequest__c request) {
      return null;
    }
  }

  // Recorded by the running admin, so a new platform user doesn't own it and can't see it.
  private static IntegrationRequest__c othersRequest(
    String status,
    String key
  ) {
    IntegrationRequest__c request = new IntegrationRequest__c(
      Integration__c = 'SAP_PI_Orders',
      Handler__c = HANDLER,
      Payload__c = 'ok',
      IdempotencyKey__c = key,
      Status__c = status,
      NextAttemptAt__c = System.now().addMinutes(-1),
      Attempts__c = 0,
      MaxAttempts__c = 5,
      Dispatches__c = 0
    );
    Database.insert(request, AccessLevel.SYSTEM_MODE);
    return request;
  }

  private static User platformUser(Boolean withPermissionSet) {
    User user = new User(
      Alias = 'arshare',
      Email = 'ar-sharing@example.com',
      EmailEncodingKey = 'UTF-8',
      LastName = 'Sharing',
      LanguageLocaleKey = 'en_US',
      LocaleSidKey = 'en_US',
      ProfileId = [
        SELECT Id
        FROM Profile
        WHERE Name = 'Standard Platform User'
        WITH SYSTEM_MODE
        LIMIT 1
      ]
      .Id,
      TimeZoneSidKey = 'GMT',
      Username = 'ar-sharing-' +
        EncodingUtil.convertToHex(Crypto.generateAesKey(128)) +
        '@example.com'
    );
    // runAs gives setup DML (User, PermissionSetAssignment) its own context, so it can follow the
    // test's ledger DML without a MIXED_DML_OPERATION error.
    System.runAs(new User(Id = UserInfo.getUserId())) {
      Database.insert(user, AccessLevel.SYSTEM_MODE);
      if (withPermissionSet) {
        Database.insert(
          new PermissionSetAssignment(
            AssigneeId = user.Id,
            PermissionSetId = [
              SELECT Id
              FROM PermissionSet
              WHERE Name = 'IntegrationRequestAdmin'
              WITH SYSTEM_MODE
            ]
            .Id
          ),
          AccessLevel.SYSTEM_MODE
        );
      }
    }
    return user;
  }

  private static IntegrationRequest__c reload(Id requestId) {
    return [
      SELECT Status__c, Attempts__c
      FROM IntegrationRequest__c
      WHERE Id = :requestId
      WITH SYSTEM_MODE
    ];
  }

  @IsTest
  static void aKeyHeldByARequestTheUserCantSeeReturnsThatRequest() {
    IntegrationRequest__c existing = othersRequest('Succeeded', 'ORDER-1');
    Id returned;

    System.runAs(platformUser(false)) {
      returned = IntegrationRequests.submit(
        new IntegrationRequest__c(
          Integration__c = 'SAP_PI_Orders',
          Handler__c = HANDLER,
          IdempotencyKey__c = 'ORDER-1'
        )
      );
    }

    Assert.areEqual(
      existing.Id,
      returned,
      'The key belongs to another user\'s request, so its Id is returned'
    );
    Assert.areEqual(
      1,
      [SELECT COUNT() FROM IntegrationRequest__c WITH SYSTEM_MODE],
      'Nothing new is recorded'
    );
  }

  // In ar-dev (13 Dec 2026) an inherited-sharing batch started as a job already ran without
  // sharing, so this passes even without the explicit keywords. It pins the behaviour the library
  // needs, whatever the platform does with inherited sharing in asynchronous code.
  @IsTest
  static void theSweeperDispatchesEveryUsersRequests() {
    IntegrationRequest__c due = othersRequest('Queued', null);

    System.runAs(platformUser(false)) {
      Test.startTest();
      Database.executeBatch(new IntegrationSweeper(), 1);
      Test.stopTest();
    }

    IntegrationRequest__c saved = reload(due.Id);
    Assert.areEqual(
      'Succeeded 1',
      saved.Status__c + ' ' + saved.Attempts__c,
      'A sweeper scheduled by any user dispatches the request, and its job records the attempt'
    );
  }

  @IsTest
  static void replayNeedsAccessToTheRequest() {
    IntegrationRequest__c parked = othersRequest('NeedsAttention', null);
    List<Id> ids = new List<Id>{ parked.Id };
    String noAccessMessage;
    Integer replayedWithAccess;

    System.runAs(platformUser(false)) {
      try {
        IntegrationRequestReplay.replayFromFlow(ids);
      } catch (IntegrationRequestReplay.ReplayException expected) {
        noAccessMessage = expected.getMessage();
      }
    }
    System.runAs(platformUser(true)) {
      Test.startTest();
      replayedWithAccess = IntegrationRequestReplay.replay(new Set<Id>(ids));
      Test.stopTest();
    }

    Assert.isTrue(
      noAccessMessage != null &&
      noAccessMessage.contains('IntegrationRequestAdmin'),
      'Without access the replay fails and says why: ' + noAccessMessage
    );
    Assert.areEqual(
      1,
      replayedWithAccess,
      'With the permission set the request is replayed'
    );
  }
}
