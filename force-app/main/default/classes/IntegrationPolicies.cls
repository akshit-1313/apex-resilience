/**
 * @description Per-integration settings from IntegrationPolicy__mdt: the attempt cap, the bulkhead
 * (most requests enqueued at once) and the circuit breaker. An integration without a policy, or a
 * policy field left blank, uses the defaults below.
 *
 * Policies load with getAll(): no SOQL, and safe here because no policy field is a Long Text Area
 * (getAll() cuts those to 255 characters, which is why the override rules use SOQL instead). They
 * are cached in a static map: statics last one transaction, which is exactly how long a cached
 * configuration should live. Integration names match without regard to case; if two policies name
 * the same integration, the first by DeveloperName wins.
 */
public inherited sharing class IntegrationPolicies {
  /** @description Consecutive RETRYABLE failures that open a circuit when no policy says. */
  public static final Integer DEFAULT_CIRCUIT_THRESHOLD = 5;
  /** @description Minutes an open circuit waits when no policy says. */
  public static final Integer DEFAULT_CIRCUIT_COOLDOWN_MINUTES = 5;

  // Tests can't insert Custom Metadata, so they set their policies here.
  @TestVisible
  private static List<IntegrationPolicy__mdt> testPolicies;
  private static Map<String, IntegrationPolicy__mdt> policiesByIntegration;

  /**
   * @description The attempt cap for a request that doesn't set one.
   * @param integration the integration's name
   * @return the policy's MaxAttempts__c, or IntegrationDispatcher.DEFAULT_MAX_ATTEMPTS
   */
  public static Integer maxAttempts(String integration) {
    return valueOr(
      policyFor(integration)?.MaxAttempts__c,
      IntegrationDispatcher.DEFAULT_MAX_ATTEMPTS
    );
  }

  /**
   * @description The bulkhead: the most requests of an integration enqueued at once.
   * @param integration the integration's name
   * @return the policy's MaxConcurrent__c, or null for no cap
   */
  public static Integer maxConcurrent(String integration) {
    return valueOr(policyFor(integration)?.MaxConcurrent__c, null);
  }

  /**
   * @description Consecutive RETRYABLE failures that open the integration's circuit.
   * @param integration the integration's name
   * @return the policy's threshold, or 5; 0 means the circuit breaker is off
   */
  public static Integer circuitThreshold(String integration) {
    return valueOr(
      policyFor(integration)?.CircuitFailureThreshold__c,
      DEFAULT_CIRCUIT_THRESHOLD
    );
  }

  /**
   * @description Minutes an open circuit waits before letting an attempt through.
   * @param integration the integration's name
   * @return the policy's cooldown, or 5
   */
  public static Integer circuitCooldownMinutes(String integration) {
    return valueOr(
      policyFor(integration)?.CircuitCooldownMinutes__c,
      DEFAULT_CIRCUIT_COOLDOWN_MINUTES
    );
  }

  private static IntegrationPolicy__mdt policyFor(String integration) {
    if (String.isBlank(integration)) {
      return null;
    }
    if (policiesByIntegration == null) {
      policiesByIntegration = load();
    }
    return policiesByIntegration.get(integration.toLowerCase());
  }

  private static Map<String, IntegrationPolicy__mdt> load() {
    Map<String, IntegrationPolicy__mdt> policiesByName = new Map<String, IntegrationPolicy__mdt>();
    for (
      IntegrationPolicy__mdt policy : testPolicies != null
        ? testPolicies
        : IntegrationPolicy__mdt.getAll().values()
    ) {
      policiesByName.put(policy.DeveloperName, policy);
    }
    List<String> names = new List<String>(policiesByName.keySet());
    names.sort();
    Map<String, IntegrationPolicy__mdt> byIntegration = new Map<String, IntegrationPolicy__mdt>();
    for (String name : names) {
      IntegrationPolicy__mdt policy = policiesByName.get(name);
      String key = policy.Integration__c?.toLowerCase();
      if (key != null && !byIntegration.containsKey(key)) {
        byIntegration.put(key, policy);
      }
    }
    return byIntegration;
  }

  private static Integer valueOr(Decimal value, Integer fallback) {
    return value == null ? fallback : value.intValue();
  }
}
