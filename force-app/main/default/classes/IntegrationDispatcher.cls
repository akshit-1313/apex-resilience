/**
 * @description Runs one attempt of an IntegrationRequest__c and records what happened on the
 * ledger. The Queueable, its Finalizer, and tests all go through here.
 *
 * An attempt: create the handler from Handler__c, call it, capture any exception it throws, then
 * classify the failure (overrides first, through ConfiguredFailureClassifier), update the request
 * and add an IntegrationAttempt__c row. No DML happens before the handler, so the handler may call
 * out.
 *
 * The request holds what scheduling needs (status, counts, when the next attempt is due); each
 * attempt row holds what happened: the payload, outcome, verdict and failure (ADR 011). Whether a
 * failure repeats is read from the round's earlier attempts.
 *
 * Outcomes:
 * - Success: Succeeded.
 * - RETRYABLE with attempts left: Queued again, NextAttemptAt__c = now + IntegrationBackoff.
 * - RETRYABLE with no attempts left: DeadLettered. The verdict recorded is POISON if every attempt
 *   failed with the same signature (it failed identically every time), otherwise RETRYABLE.
 * - A LimitException that repeats on the next attempt: DeadLettered as POISON. A limit is usually
 *   deterministic for the same message, so it is retried once.
 * - TERMINAL: NeedsAttention, for a person to fix the cause and replay.
 * - An open circuit (IntegrationCircuitBreaker): no attempt; the request waits for the cooldown.
 * - POISON: DeadLettered.
 *
 * All reads and writes are in system mode: the ledger is the library's own state, and at API 67
 * plain DML enforces field-level security, which no caller should need for a job to record an
 * attempt. They also ignore record sharing (the inner class Ledger), because a job may run as a
 * user who doesn't own the request; the handler's sharing is unchanged.
 */
public inherited sharing class IntegrationDispatcher {
  /** @description Status of a request waiting for its first attempt or a retry. */
  public static final String QUEUED = 'Queued';
  /** @description Status of a request whose work succeeded. */
  public static final String SUCCEEDED = 'Succeeded';
  /** @description Status of a TERMINAL request: a person fixes the cause, then replays it. */
  public static final String NEEDS_ATTENTION = 'NeedsAttention';
  /** @description Status of a POISON request, or a RETRYABLE one with no attempts left. */
  public static final String DEAD_LETTERED = 'DeadLettered';

  /** @description The attempt cap for a request that doesn't set MaxAttempts__c. */
  public static final Integer DEFAULT_MAX_ATTEMPTS = 5;
  private static final Integer ERROR_LENGTH = 32768;
  private static final String LIMIT_EXCEPTION = 'System.LimitException';

  private final FailureClassifier classifier;
  private final IntegrationCircuitBreaker breaker;

  /**
   * @description Creates a dispatcher that classifies with ConfiguredFailureClassifier, so the
   * org's FailureClassificationRule__mdt overrides apply. Runs one SOQL query.
   */
  public IntegrationDispatcher() {
    this(new ConfiguredFailureClassifier(), new IntegrationCircuitBreaker());
  }

  @TestVisible
  private IntegrationDispatcher(FailureClassifier classifier) {
    this(classifier, null);
  }

  // A null breaker turns the circuit breaker off, so tests of outcomes aren't affected by it.
  @TestVisible
  private IntegrationDispatcher(
    FailureClassifier classifier,
    IntegrationCircuitBreaker breaker
  ) {
    this.classifier = classifier;
    this.breaker = breaker;
  }

  /**
   * @description Loads a request with every field dispatch needs.
   * @param requestId the request's Id
   * @return the request, or null if it no longer exists
   */
  public static IntegrationRequest__c load(Id requestId) {
    return new Ledger().load(requestId);
  }

  // Ledger reads and writes ignore record sharing: a job may run as a user who doesn't own the
  // request, such as whoever scheduled the sweeper. An inner class doesn't inherit its outer class's
  // sharing, so the handler, called from the outer class, runs with the same sharing as before.
  private without sharing class Ledger {
    IntegrationRequest__c load(Id requestId) {
      List<IntegrationRequest__c> requests = [
        SELECT
          Id,
          Name,
          Integration__c,
          Handler__c,
          Payload__c,
          PayloadRevision__c,
          SourceRecordId__c,
          Status__c,
          Attempts__c,
          MaxAttempts__c,
          NextAttemptAt__c,
          Replays__c,
          DispatchToken__c,
          Dispatches__c
        FROM IntegrationRequest__c
        WHERE Id = :requestId
        WITH SYSTEM_MODE
      ];
      return requests.isEmpty() ? null : requests[0];
    }

    void save(IntegrationRequest__c request) {
      Database.update(request, AccessLevel.SYSTEM_MODE);
    }

    void record(IntegrationAttempt__c attempt) {
      Database.insert(attempt, AccessLevel.SYSTEM_MODE);
    }

    // The signatures of the round's earlier attempts, newest first. Successes have none.
    List<String> earlierSignatures(IntegrationRequest__c request) {
      Integer earlier = count(request.Attempts__c);
      Integer round = count(request.Replays__c);
      List<String> signatures = new List<String>();
      if (earlier == 0) {
        return signatures;
      }
      for (IntegrationAttempt__c attempt : [
        SELECT Signature__c
        FROM IntegrationAttempt__c
        WHERE Request__c = :request.Id AND Round__c = :round
        WITH SYSTEM_MODE
        ORDER BY AttemptNumber__c DESC
        LIMIT :earlier
      ]) {
        signatures.add(attempt.Signature__c);
      }
      return signatures;
    }
  }

  /**
   * @description Runs one attempt: the handler, then the outcome.
   * @param request a request loaded with load()
   * @return the fields written to the request, including Status__c and NextAttemptAt__c
   */
  public IntegrationRequest__c attempt(IntegrationRequest__c request) {
    Datetime openUntil = breaker == null
      ? null
      : breaker.blockedUntil(request.Integration__c);
    if (openUntil != null) {
      return deferForOpenCircuit(request, openUntil);
    }
    return recordOutcome(request, runHandler(request));
  }

  // The circuit is open: no attempt is made or counted. The dispatch that brought the request here
  // made no attempt either, so it is given back and a long outage can't trip the dispatch-loop cap.
  private IntegrationRequest__c deferForOpenCircuit(
    IntegrationRequest__c request,
    Datetime openUntil
  ) {
    IntegrationRequest__c deferred = new IntegrationRequest__c(
      Id = request.Id,
      Status__c = QUEUED,
      NextAttemptAt__c = breaker.deferUntil(request.Integration__c, openUntil),
      DispatchToken__c = null,
      Dispatches__c = Math.max(0, count(request.Dispatches__c) - 1)
    );
    new Ledger().save(deferred);
    return deferred;
  }

  /**
   * @description Calls the request's handler and captures any exception it throws.
   * @param request the request
   * @return null on success; otherwise the failure
   */
  public IntegrationFailure runHandler(IntegrationRequest__c request) {
    try {
      return newHandler(request.Handler__c).handle(request);
    } catch (CalloutException error) {
      return IntegrationFailure.fromCalloutException(
        request.Integration__c,
        error
      );
    } catch (DmlException error) {
      return IntegrationFailure.fromDmlException(request.Integration__c, error);
    } catch (Exception error) {
      // Anything else, including a missing or invalid handler: a code problem.
      return IntegrationFailure.fromException(request.Integration__c, error);
    }
  }

  /**
   * @description Records the outcome of one attempt: updates the request and adds an
   * IntegrationAttempt__c row. Also used by the Finalizer when the job died, with the exception it
   * observed.
   * @param request the request as it was before the attempt
   * @param failure null if the attempt succeeded; otherwise the failure
   * @return the fields written to the request, including Status__c and NextAttemptAt__c
   */
  public IntegrationRequest__c recordOutcome(
    IntegrationRequest__c request,
    IntegrationFailure failure
  ) {
    Datetime now = System.now();
    IntegrationRequest__c outcome = new IntegrationRequest__c(
      Id = request.Id,
      Attempts__c = count(request.Attempts__c) + 1,
      LastAttemptAt__c = now,
      DispatchToken__c = null
    );
    IntegrationAttempt__c attempt = new IntegrationAttempt__c(
      Request__c = request.Id,
      Round__c = count(request.Replays__c),
      AttemptNumber__c = outcome.Attempts__c,
      Payload__c = request.Payload__c,
      PayloadRevision__c = count(request.PayloadRevision__c)
    );
    if (failure == null) {
      outcome.Status__c = SUCCEEDED;
      outcome.CompletedAt__c = now;
      outcome.NextAttemptAt__c = null;
    } else {
      applyFailure(request, outcome, attempt, failure);
    }
    attempt.Outcome__c = outcome.Status__c;
    Ledger ledger = new Ledger();
    ledger.save(outcome);
    ledger.record(attempt);
    if (breaker != null) {
      breaker.record(request.Integration__c, failure, attempt.Verdict__c);
    }
    NebulaLoggerAdapter.logFailedAttempt(request, attempt, failure);
    return outcome;
  }

  private void applyFailure(
    IntegrationRequest__c request,
    IntegrationRequest__c outcome,
    IntegrationAttempt__c attempt,
    IntegrationFailure failure
  ) {
    String signature = failure.signature();
    Integer sameFailures = sameFailureRun(
      signature,
      new Ledger().earlierSignatures(request)
    );
    attempt.Signature__c = signature;
    attempt.StatusCode__c = failure.statusCode;
    attempt.Error__c = failure.text().left(ERROR_LENGTH);

    Integer attempts = outcome.Attempts__c.intValue();
    Integer maxAttempts = request.MaxAttempts__c == null
      ? DEFAULT_MAX_ATTEMPTS
      : request.MaxAttempts__c.intValue();
    FailureClass verdict = finalVerdict(
      classify(failure, attempt),
      failure,
      sameFailures,
      attempts,
      maxAttempts
    );
    attempt.Verdict__c = verdict.name();

    if (verdict == FailureClass.RETRYABLE && attempts < maxAttempts) {
      outcome.Status__c = QUEUED;
      outcome.NextAttemptAt__c = System.now()
        .addMinutes(IntegrationBackoff.delayMinutes(attempts));
    } else {
      outcome.Status__c = verdict == FailureClass.TERMINAL
        ? NEEDS_ATTENTION
        : DEAD_LETTERED;
      outcome.NextAttemptAt__c = null;
    }
  }

  // A classifier throws IllegalArgumentException for something that isn't a failure, such as a
  // handler returning a 2xx response: a code problem, so TERMINAL, with the reason recorded.
  private FailureClass classify(
    IntegrationFailure failure,
    IntegrationAttempt__c attempt
  ) {
    try {
      return classifier.classify(failure);
    } catch (IllegalArgumentException notAFailure) {
      attempt.Error__c = (notAFailure.getMessage() +
        '\n' +
        attempt.Error__c)
        .left(ERROR_LENGTH);
      return FailureClass.TERMINAL;
    }
  }

  /**
   * @description How many attempts in a row, this one included, failed with this signature: 1
   * plus the earlier attempts of the round, newest first, that share it. A success or a different
   * failure ends the run. Replay starts a new round, so the run starts again after a replay.
   * @param signature this failure's signature
   * @param earlierSignatures the round's earlier attempts' signatures, newest first
   * @return the length of the run
   */
  @TestVisible
  private static Integer sameFailureRun(
    String signature,
    List<String> earlierSignatures
  ) {
    Integer run = 1;
    for (String earlier : earlierSignatures) {
      if (!signature.equals(earlier)) {
        break;
      }
      run++;
    }
    return run;
  }

  // Upgrades RETRYABLE to POISON for a LimitException that repeated, and for a request whose
  // attempts are used up and that failed identically on every one of them.
  private static FailureClass finalVerdict(
    FailureClass verdict,
    IntegrationFailure failure,
    Integer sameFailures,
    Integer attempts,
    Integer maxAttempts
  ) {
    if (verdict != FailureClass.RETRYABLE) {
      return verdict;
    }
    Boolean repeatedLimit =
      LIMIT_EXCEPTION.equals(failure.exceptionType) && sameFailures >= 2;
    // One attempt proves nothing about repetition, hence attempts > 1.
    Boolean identicalEveryTime =
      attempts > 1 &&
      attempts >= maxAttempts &&
      sameFailures >= attempts;
    return repeatedLimit || identicalEveryTime ? FailureClass.POISON : verdict;
  }

  /**
   * @description Creates the handler a request names.
   * @param className the Apex class in Handler__c
   * @return a new instance of that class
   * @throws HandlerException if no such class exists, or it doesn't implement
   * IntegrationRequestHandler
   */
  public static IntegrationRequestHandler newHandler(String className) {
    Type handlerType = String.isBlank(className)
      ? null
      : Type.forName(className);
    Object handler = handlerType == null ? null : handlerType.newInstance();
    if (handler instanceof IntegrationRequestHandler) {
      return (IntegrationRequestHandler) handler;
    }
    throw new HandlerException(
      'Handler ' +
        className +
        ' was not found, or does not implement IntegrationRequestHandler.'
    );
  }

  private static Integer count(Decimal value) {
    return value == null ? 0 : value.intValue();
  }

  /**
   * @description Thrown when Handler__c names no class, or a class that doesn't implement
   * IntegrationRequestHandler.
   */
  public class HandlerException extends Exception {
  }
}
