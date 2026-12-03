/**
 * @description Optional integration with Nebula Logger: every failed attempt is logged as a Nebula
 * entry linked to its IntegrationRequest__c, so failures show up alongside the rest of the org's
 * logs. apex-resilience is the decision layer; Nebula is the logging layer.
 *
 * There is no compile-time dependency. Nebula's documented Callable entry point, CallableLogger,
 * is found at runtime: first in the managed package's Nebula namespace, then unpackaged. When
 * neither is installed, nothing is logged and nothing fails.
 *
 * - A failure that will be retried is logged at WARN; one that needs attention or was dead-lettered
 *   at ERROR. Successes are not logged.
 * - Each entry carries the request's Id (recordId) and the tags apex-resilience and the integration.
 * - Logging never breaks dispatch: if a Nebula call throws, the attempt's outcome is already saved,
 *   and the problem is written to the debug log instead.
 */
public inherited sharing class NebulaLoggerAdapter {
  // Tests set a fake Callable here: Nebula isn't installed in this project's orgs.
  @TestVisible
  private static Callable loggerForTest;
  private static Callable nebula;
  private static Boolean lookedForNebula = false;

  /**
   * @description Whether Nebula Logger is installed in this org.
   * @return true if its CallableLogger was found
   */
  public static Boolean isAvailable() {
    return logger() != null;
  }

  /**
   * @description Logs one failed attempt, after its outcome has been recorded.
   * @param request the request as it was before the attempt, with Id, Name and Integration__c
   * @param outcome the fields the dispatcher wrote, with Status__c and LastVerdict__c
   * @param failure the attempt's failure; null for a success, which is not logged
   */
  public static void logFailedAttempt(
    IntegrationRequest__c request,
    IntegrationRequest__c outcome,
    IntegrationFailure failure
  ) {
    Callable logger = logger();
    if (logger == null || failure == null) {
      return;
    }
    Boolean willRetry = outcome.Status__c == IntegrationDispatcher.QUEUED;
    Map<String, Object> entry = new Map<String, Object>{
      'loggingLevel' => willRetry ? 'WARN' : 'ERROR',
      'message' => message(request, outcome, failure),
      'recordId' => request.Id,
      'tags' => new List<String>{ 'apex-resilience', request.Integration__c }
    };
    try {
      logger.call('newEntry', entry);
      logger.call('saveLog', null);
    } catch (Exception loggingFailed) {
      System.debug(
        LoggingLevel.WARN,
        'apex-resilience: Nebula Logger call failed: ' +
        loggingFailed.getMessage()
      );
    }
  }

  private static String message(
    IntegrationRequest__c request,
    IntegrationRequest__c outcome,
    IntegrationFailure failure
  ) {
    return String.format(
      '{0} ({1}): attempt {2} failed, {3}, now {4}. {5}',
      new List<Object>{
        request.Name,
        request.Integration__c,
        outcome.Attempts__c,
        outcome.LastVerdict__c,
        outcome.Status__c,
        failure.text().left(1000)
      }
    );
  }

  private static Callable logger() {
    if (loggerForTest != null) {
      return loggerForTest;
    }
    if (!lookedForNebula) {
      lookedForNebula = true;
      Type callableType = Type.forName('Nebula', 'CallableLogger');
      if (callableType == null) {
        callableType = Type.forName('CallableLogger');
      }
      Object instance = callableType?.newInstance();
      nebula = instance instanceof Callable ? (Callable) instance : null;
    }
    return nebula;
  }
}
