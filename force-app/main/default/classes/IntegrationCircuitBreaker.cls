/**
 * @description A per-integration circuit breaker. After a run of RETRYABLE endpoint failures it
 * opens, and attempts for that integration wait for the cooldown instead of hammering an endpoint
 * that is down. State lives on an IntegrationCircuit__c record: static variables reset every
 * transaction and can't hold it.
 *
 * - Closed: attempts run. N consecutive RETRYABLE failures (IntegrationPolicy__mdt, default 5) open
 *   it for the cooldown (default 5 minutes).
 * - Open: attempts are deferred to the end of the cooldown without using an attempt.
 * - After the cooldown the next attempts are trials: a success closes the circuit, a RETRYABLE
 *   failure reopens it. Deferred requests are spread with jitter over the following cooldown, so
 *   they don't all arrive at the recovering endpoint at once.
 *
 * Only RETRYABLE failures of HTTP responses and callouts count: TERMINAL and POISON are about one
 * message, not the endpoint's health, and a LimitException is about this org. The record is read
 * before the callout (no DML) and updated after it under FOR UPDATE. The update is best effort:
 * if another job holds the row, this attempt's vote is skipped; the request's own outcome never
 * depends on it.
 */
public inherited sharing class IntegrationCircuitBreaker {
  /** @description State of a circuit that lets attempts run. */
  public static final String CLOSED = 'Closed';
  /** @description State of a circuit that defers attempts until OpenUntil__c. */
  public static final String OPEN = 'Open';

  private static final Set<IntegrationFailure.FailureKind> ENDPOINT_FAILURES = new Set<IntegrationFailure.FailureKind>{
    IntegrationFailure.FailureKind.HTTP_RESPONSE,
    IntegrationFailure.FailureKind.CALLOUT_EXCEPTION
  };

  /**
   * @description Whether the integration's circuit is open right now.
   * @param integration the integration's name
   * @return the time attempts may run again, or null if they may run now
   */
  public Datetime blockedUntil(String integration) {
    if (!enabledFor(integration)) {
      return null;
    }
    IntegrationCircuit__c circuit = find(integration, false);
    Boolean open =
      circuit != null &&
      circuit.State__c == OPEN &&
      circuit.OpenUntil__c > System.now();
    return open ? circuit.OpenUntil__c : null;
  }

  /**
   * @description Counts one attempt's outcome on the integration's circuit. Call it after the
   * attempt, never before a callout.
   * @param integration the integration's name
   * @param failure null for a success; otherwise the attempt's failure
   * @param verdict the attempt's verdict name, such as RETRYABLE; ignored for a success
   */
  public void record(
    String integration,
    IntegrationFailure failure,
    String verdict
  ) {
    Boolean success = failure == null;
    Boolean counts =
      success ||
      (verdict == FailureClass.RETRYABLE.name() &&
      ENDPOINT_FAILURES.contains(failure.kind));
    if (
      !counts ||
      !enabledFor(integration) ||
      success && healthy(integration)
    ) {
      return;
    }
    IntegrationCircuit__c circuit;
    try {
      circuit = find(integration, true);
    } catch (QueryException rowLocked) {
      // Another job is updating this circuit; skip this vote rather than wait or fail.
      return;
    }
    if (!success) {
      countFailure(circuit, integration);
    } else if (circuit != null) {
      // Null only if the record was deleted since healthy() looked.
      close(circuit);
    }
  }

  /**
   * @description A random time within the cooldown after a circuit reopens, so deferred requests
   * don't all retry at the same moment.
   * @param integration the integration's name
   * @param openUntil when the circuit lets attempts through
   * @return openUntil plus a random whole number of minutes in [0, cooldown]
   */
  public Datetime deferUntil(String integration, Datetime openUntil) {
    Integer cooldown = IntegrationPolicies.circuitCooldownMinutes(integration);
    return openUntil.addMinutes(
      Math.abs(Math.mod(Crypto.getRandomInteger(), cooldown + 1))
    );
  }

  private static Boolean enabledFor(String integration) {
    return String.isNotBlank(integration) &&
      IntegrationPolicies.circuitThreshold(integration) > 0;
  }

  // A real lock timeout can't be produced in a single-threaded test, so tests simulate one here.
  @TestVisible
  private static Boolean simulateLockedCircuit = false;

  private static IntegrationCircuit__c find(String integration, Boolean lock) {
    if (lock && simulateLockedCircuit) {
      throw new QueryException('Record Currently Unavailable');
    }
    List<IntegrationCircuit__c> circuits = lock
      ? [
          SELECT
            Id,
            Integration__c,
            State__c,
            ConsecutiveFailures__c,
            OpenUntil__c
          FROM IntegrationCircuit__c
          WHERE Integration__c = :integration
          WITH SYSTEM_MODE
          LIMIT 1
          FOR UPDATE
        ]
      : [
          SELECT
            Id,
            Integration__c,
            State__c,
            ConsecutiveFailures__c,
            OpenUntil__c
          FROM IntegrationCircuit__c
          WHERE Integration__c = :integration
          WITH SYSTEM_MODE
          LIMIT 1
        ];
    return circuits.isEmpty() ? null : circuits[0];
  }

  // Checked without a lock: most attempts succeed against a healthy integration, and they must not
  // queue behind each other on the circuit row just to change nothing.
  private static Boolean healthy(String integration) {
    IntegrationCircuit__c circuit = find(integration, false);
    return circuit == null ||
      circuit.State__c == CLOSED &&
      circuit.ConsecutiveFailures__c == 0;
  }

  private static void close(IntegrationCircuit__c circuit) {
    circuit.State__c = CLOSED;
    circuit.ConsecutiveFailures__c = 0;
    circuit.OpenUntil__c = null;
    Database.update(circuit, false, AccessLevel.SYSTEM_MODE);
  }

  // Two jobs may both create the first record for an integration; the unique Integration__c makes
  // the second insert fail quietly (allOrNone false), which costs one vote, nothing more.
  private static void countFailure(
    IntegrationCircuit__c circuit,
    String integration
  ) {
    if (circuit == null) {
      circuit = new IntegrationCircuit__c(
        Name = integration.left(80),
        Integration__c = integration,
        State__c = CLOSED,
        ConsecutiveFailures__c = 0
      );
    }
    Decimal failures = circuit.ConsecutiveFailures__c;
    circuit.ConsecutiveFailures__c = (failures == null ? 0 : failures) + 1;
    if (
      circuit.ConsecutiveFailures__c >=
      IntegrationPolicies.circuitThreshold(integration)
    ) {
      circuit.State__c = OPEN;
      circuit.OpenedAt__c = System.now();
      circuit.OpenUntil__c = System.now()
        .addMinutes(IntegrationPolicies.circuitCooldownMinutes(integration));
    }
    Database.upsert(
      circuit,
      IntegrationCircuit__c.Integration__c,
      false,
      AccessLevel.SYSTEM_MODE
    );
  }
}
