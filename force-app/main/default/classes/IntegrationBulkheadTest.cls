/**
 * Tests for bulkheads: IntegrationRequests.dispatch respecting IntegrationPolicy__mdt.MaxConcurrent__c.
 * Policies are set in memory, because Custom Metadata can't be inserted in a test.
 *
 * ApexUnitTestClassShouldHaveRunAs is suppressed: ledger access is system mode by design.
 */
@IsTest
@SuppressWarnings('PMD.ApexUnitTestClassShouldHaveRunAs')
private class IntegrationBulkheadTest {
  private static final String SAP = 'SAP_PI_Orders';

  private static void capSapAt(Integer maxConcurrent) {
    IntegrationPolicies.testPolicies = new List<IntegrationPolicy__mdt>{
      new IntegrationPolicy__mdt(
        DeveloperName = 'Sap',
        MasterLabel = 'Sap',
        Integration__c = SAP,
        MaxConcurrent__c = maxConcurrent
      )
    };
  }

  private static List<IntegrationRequest__c> requests(
    String integration,
    Integer howMany,
    String token,
    Integer dueMinutesAgo
  ) {
    List<IntegrationRequest__c> requests = new List<IntegrationRequest__c>();
    for (Integer i = 0; i < howMany; i++) {
      requests.add(
        new IntegrationRequest__c(
          Integration__c = integration,
          Handler__c = 'AnyHandler',
          DispatchToken__c = token,
          NextAttemptAt__c = System.now().addMinutes(-dueMinutesAgo)
        )
      );
    }
    Database.insert(requests, AccessLevel.SYSTEM_MODE);
    return requests;
  }

  @IsTest
  static void aFullBulkheadEnqueuesNothing() {
    capSapAt(2);
    requests(SAP, 2, 'running', 1);

    Integer enqueued = IntegrationRequests.dispatch(requests(SAP, 3, null, 1));

    Assert.areEqual(0, enqueued, 'Two in flight already fill a cap of 2');
  }

  @IsTest
  static void theCapHoldsWithinOneDispatch() {
    capSapAt(2);
    requests(SAP, 1, 'running', 1);

    Integer enqueued = IntegrationRequests.dispatch(requests(SAP, 3, null, 1));

    Assert.areEqual(1, enqueued, 'One in flight leaves room for one more');
  }

  @IsTest
  static void orphansDoNotTakeASlot() {
    capSapAt(2);
    requests(SAP, 2, 'dead job', IntegrationSweeper.ORPHAN_MINUTES + 5);

    Integer enqueued = IntegrationRequests.dispatch(requests(SAP, 3, null, 1));

    Assert.areEqual(
      2,
      enqueued,
      'Jobs that died must not hold the slots forever'
    );
  }

  @IsTest
  static void integrationsWithoutACapAreUnaffected() {
    capSapAt(1);
    requests('Dynamics_Accounts', 3, 'running', 1);

    Integer enqueued = IntegrationRequests.dispatch(
      requests('Dynamics_Accounts', 3, null, 1)
    );

    Assert.areEqual(3, enqueued, 'No policy cap for this integration');
  }

  @IsTest
  static void theCapIgnoresCaseInIntegrationNames() {
    capSapAt(1);
    requests('sap_pi_orders', 1, 'running', 1);

    Integer enqueued = IntegrationRequests.dispatch(requests(SAP, 1, null, 1));

    Assert.areEqual(
      0,
      enqueued,
      'sap_pi_orders and SAP_PI_Orders share one bulkhead'
    );
  }
}
