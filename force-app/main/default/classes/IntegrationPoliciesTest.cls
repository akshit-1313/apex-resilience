/**
 * Tests for IntegrationPolicies. Custom Metadata can't be inserted in a test, so policies are built
 * in memory and set through the test-visible list.
 *
 * ApexUnitTestClassShouldHaveRunAs is suppressed: policies are configuration, read the same for any
 * user.
 */
@IsTest
@SuppressWarnings('PMD.ApexUnitTestClassShouldHaveRunAs')
private class IntegrationPoliciesTest {
  private static IntegrationPolicy__mdt policy(
    String developerName,
    String integration
  ) {
    return new IntegrationPolicy__mdt(
      DeveloperName = developerName,
      MasterLabel = developerName,
      Integration__c = integration
    );
  }

  @IsTest
  static void aPolicyOverridesTheDefaults() {
    IntegrationPolicy__mdt sap = policy('Sap', 'SAP_PI_Orders');
    sap.MaxAttempts__c = 8;
    sap.MaxConcurrent__c = 3;
    sap.CircuitFailureThreshold__c = 0;
    sap.CircuitCooldownMinutes__c = 15;
    IntegrationPolicies.testPolicies = new List<IntegrationPolicy__mdt>{ sap };

    Assert.areEqual(
      8,
      IntegrationPolicies.maxAttempts('sap_pi_orders'),
      'Matched ignoring case'
    );
    Assert.areEqual(
      3,
      IntegrationPolicies.maxConcurrent('SAP_PI_Orders'),
      'Bulkhead'
    );
    Assert.areEqual(
      0,
      IntegrationPolicies.circuitThreshold('SAP_PI_Orders'),
      'Breaker off'
    );
    Assert.areEqual(
      15,
      IntegrationPolicies.circuitCooldownMinutes('SAP_PI_Orders'),
      'Cooldown'
    );
  }

  @IsTest
  static void noPolicyOrBlankFieldsUseTheDefaults() {
    IntegrationPolicies.testPolicies = new List<IntegrationPolicy__mdt>{
      policy('Blank', 'Dynamics_Accounts')
    };
    List<String> integrations = new List<String>{
      'Dynamics_Accounts',
      'Unknown',
      null
    };
    List<String> problems = new List<String>();

    for (String integration : integrations) {
      if (
        IntegrationPolicies.maxAttempts(integration) != 5 ||
        IntegrationPolicies.maxConcurrent(integration) != null ||
        IntegrationPolicies.circuitThreshold(integration) != 5 ||
        IntegrationPolicies.circuitCooldownMinutes(integration) != 5
      ) {
        problems.add(integration + ': not the defaults');
      }
    }

    Assert.areEqual(0, problems.size(), String.join(problems, '; '));
  }

  @IsTest
  static void theFirstPolicyByDeveloperNameWins() {
    IntegrationPolicy__mdt later = policy('B_Sap', 'SAP_PI_Orders');
    later.MaxAttempts__c = 2;
    IntegrationPolicy__mdt first = policy('A_Sap', 'SAP_PI_Orders');
    first.MaxAttempts__c = 9;
    IntegrationPolicies.testPolicies = new List<IntegrationPolicy__mdt>{
      later,
      first
    };

    Assert.areEqual(
      9,
      IntegrationPolicies.maxAttempts('SAP_PI_Orders'),
      'A_Sap before B_Sap'
    );
  }

  @IsTest
  static void submitUsesThePolicyAttemptCap() {
    IntegrationPolicy__mdt sap = policy('Sap', 'SAP_PI_Orders');
    sap.MaxAttempts__c = 2;
    IntegrationPolicies.testPolicies = new List<IntegrationPolicy__mdt>{ sap };

    Id requestId = IntegrationRequests.submit(
      new IntegrationRequest__c(
        Integration__c = 'SAP_PI_Orders',
        Handler__c = 'IntegrationDispatcherTest.ScriptedHandler',
        Payload__c = 'ok'
      )
    );

    Assert.areEqual(
      2,
      IntegrationDispatcher.load(requestId).MaxAttempts__c,
      'A request without a cap takes its integration policy\'s'
    );
  }

  @IsTest
  static void deployedPoliciesLoadWithoutSoql() {
    Integer queriesBefore = Limits.getQueries();

    IntegrationPolicies.maxAttempts('Anything');

    Assert.areEqual(
      queriesBefore,
      Limits.getQueries(),
      'getAll() reads Custom Metadata without a SOQL query'
    );
  }
}
