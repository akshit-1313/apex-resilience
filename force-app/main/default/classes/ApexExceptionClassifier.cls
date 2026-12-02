/**
 * @description Classifies an exception the integration's work threw that is neither a callout
 * failure nor a DML result: a bug in the calling code, a missing class, or a LimitException.
 *
 * - System.LimitException (CPU time, heap size): RETRYABLE. It can't be caught, only observed
 *   afterwards by a Transaction Finalizer, and it may have come from something else in the same
 *   transaction. It is usually deterministic for the same message, so the request ledger retries it
 *   only once before dead-lettering it.
 * - Anything else: TERMINAL. A NullPointerException or a missing handler class fails the same way
 *   on every attempt until a person fixes the code.
 */
public inherited sharing class ApexExceptionClassifier implements FailureClassifier {
  private static final String LIMIT_EXCEPTION = 'System.LimitException';

  /**
   * @description Returns the verdict for an Apex exception, by its type.
   * @param failure a failure of kind APEX_EXCEPTION
   * @return RETRYABLE for a LimitException; otherwise TERMINAL
   * @throws IllegalArgumentException if failure is null or not APEX_EXCEPTION
   */
  public FailureClass classify(IntegrationFailure failure) {
    if (failure == null) {
      throw new IllegalArgumentException(
        'Cannot classify a null IntegrationFailure.'
      );
    }
    if (failure.kind != IntegrationFailure.FailureKind.APEX_EXCEPTION) {
      throw new IllegalArgumentException(
        'ApexExceptionClassifier handles APEX_EXCEPTION failures, not ' +
          failure.kind +
          '.'
      );
    }
    return LIMIT_EXCEPTION.equals(failure.exceptionType)
      ? FailureClass.RETRYABLE
      : FailureClass.TERMINAL;
  }
}
