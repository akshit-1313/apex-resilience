/**
 * @description One failed integration attempt, captured so it can be classified: an HTTP response
 * with an error status, a callout that got no response, DML that returned errors, or any other
 * exception the work threw.
 *
 * Immutable. The factory methods copy the values out of the response, exception or error list,
 * so nothing done to those objects afterwards changes what was classified. Only the fields for
 * the failure's kind are set; the others are null.
 *
 * The factories reject only inputs with nothing to classify: null, or a DML result with no
 * errors. What the content means, for example that a 2xx status is not a failure, is for the
 * classifiers to decide.
 */
public inherited sharing class IntegrationFailure {
  /**
   * @description What kind of failure this is. The kind decides which classifier handles it. The
   * value names are the values allowed in FailureClassificationRule__mdt.FailureKind__c.
   */
  public enum FailureKind {
    /** An HTTP response with an error status. */
    HTTP_RESPONSE,
    /** A callout that got no response at all, which Apex raises as a CalloutException. */
    CALLOUT_EXCEPTION,
    /** A DML operation that returned one or more errors for a record. */
    DML_ERRORS,
    /** Any other exception, such as a bug in the calling code or a LimitException. */
    APEX_EXCEPTION
  }

  // Signatures read only the start of the text: enough to tell failures apart, and it keeps the
  // regex below off multi-megabyte bodies.
  private static final Integer SIGNATURE_TEXT_LENGTH = 2000;
  private static final String DML_STATEMENT_MARKER = 'first error:';
  private static final String ASYNC_EXCEPTION = 'System.AsyncException';
  private static final String LIMIT_EXCEPTION = 'System.LimitException';

  /**
   * @description The integration's name, for example SAP_PI_Orders. Overrides for this name apply
   * first; blank means only global overrides and the built-in rules apply.
   */
  public final String integration;

  /**
   * @description What kind of failure this is.
   */
  public final FailureKind kind;

  /**
   * @description The response's HTTP status code. Set for HTTP_RESPONSE only.
   */
  public final Integer statusCode;

  /**
   * @description The response's body. Set for HTTP_RESPONSE only.
   */
  public final String responseBody;

  /**
   * @description The exception's message. Set for CALLOUT_EXCEPTION and APEX_EXCEPTION.
   */
  public final String exceptionMessage;

  /**
   * @description The exception's type name, for example System.LimitException. Set for
   * CALLOUT_EXCEPTION and APEX_EXCEPTION.
   */
  public final String exceptionType;

  // A private copy: Apex has no read-only list, so a public final list could still be changed.
  private final List<Database.Error> dmlErrors;

  private IntegrationFailure(String integration, HttpResponse response) {
    this.integration = integration;
    this.kind = FailureKind.HTTP_RESPONSE;
    this.statusCode = response.getStatusCode();
    this.responseBody = response.getBody();
  }

  private IntegrationFailure(String integration, CalloutException error) {
    this.integration = integration;
    this.kind = FailureKind.CALLOUT_EXCEPTION;
    this.exceptionMessage = error.getMessage();
    this.exceptionType = error.getTypeName();
  }

  private IntegrationFailure(
    String integration,
    String exceptionType,
    String exceptionMessage
  ) {
    this.integration = integration;
    this.kind = FailureKind.APEX_EXCEPTION;
    this.exceptionType = exceptionType;
    this.exceptionMessage = exceptionMessage;
  }

  private IntegrationFailure(String integration, List<Database.Error> errors) {
    this.integration = integration;
    this.kind = FailureKind.DML_ERRORS;
    this.dmlErrors = new List<Database.Error>(errors);
  }

  /**
   * @description Captures an HTTP response that came back with an error status.
   * @param integration the integration's name; blank means no integration-specific overrides
   * @param response the response; its status code and body are copied
   * @return the failure, of kind HTTP_RESPONSE
   * @throws IllegalArgumentException if response is null
   */
  public static IntegrationFailure fromResponse(
    String integration,
    HttpResponse response
  ) {
    if (response == null) {
      throw new IllegalArgumentException(
        'Cannot capture a null HttpResponse: a callout that got no response is a CalloutException; use fromCalloutException.'
      );
    }
    return new IntegrationFailure(integration, response);
  }

  /**
   * @description Captures a callout that got no response, such as a timeout or a refused
   * connection.
   * @param integration the integration's name; blank means no integration-specific overrides
   * @param error the exception; its message is copied
   * @return the failure, of kind CALLOUT_EXCEPTION
   * @throws IllegalArgumentException if error is null
   */
  public static IntegrationFailure fromCalloutException(
    String integration,
    CalloutException error
  ) {
    if (error == null) {
      throw new IllegalArgumentException(
        'Cannot capture a null CalloutException.'
      );
    }
    return new IntegrationFailure(integration, error);
  }

  /**
   * @description Captures the errors DML returned for one record. Takes Database.Error, so it
   * works for insert, update, upsert and delete results alike.
   * @param integration the integration's name; blank means no integration-specific overrides
   * @param errors the record's errors, for example from Database.SaveResult.getErrors(); the
   * list is copied
   * @return the failure, of kind DML_ERRORS
   * @throws IllegalArgumentException if errors is null or empty: a successful result has no
   * errors, so there is nothing to classify
   */
  public static IntegrationFailure fromDmlErrors(
    String integration,
    List<Database.Error> errors
  ) {
    if (errors == null || errors.isEmpty()) {
      throw new IllegalArgumentException(
        'Cannot capture DML errors from a null or empty list: a successful DML result has no errors to classify.'
      );
    }
    return new IntegrationFailure(integration, errors);
  }

  /**
   * @description Returns the DML errors. Set for DML_ERRORS only.
   * @return a copy of the errors, so changing it does not change this failure; null for other
   * kinds
   */
  public List<Database.Error> getDmlErrors() {
    return dmlErrors == null ? null : new List<Database.Error>(dmlErrors);
  }

  /**
   * @description Captures any other exception the integration's work threw: a bug in the calling
   * code, a missing class, or a LimitException observed afterwards by a Transaction Finalizer.
   *
   * A Finalizer never receives the LimitException itself: it receives a System.AsyncException
   * whose message is "System.LimitException: " and the limit's message. That shape is captured as
   * the LimitException it reports, so it is classified as one.
   * @param integration the integration's name; blank means no integration-specific overrides
   * @param error the exception; its type name and message are copied
   * @return the failure, of kind APEX_EXCEPTION
   * @throws IllegalArgumentException if error is null
   */
  public static IntegrationFailure fromException(
    String integration,
    Exception error
  ) {
    if (error == null) {
      throw new IllegalArgumentException('Cannot capture a null Exception.');
    }
    String exceptionType = error.getTypeName();
    String exceptionMessage = error.getMessage();
    String limitPrefix = LIMIT_EXCEPTION + ': ';
    if (
      ASYNC_EXCEPTION.equals(exceptionType) &&
      exceptionMessage != null &&
      exceptionMessage.startsWith(limitPrefix)
    ) {
      exceptionType = LIMIT_EXCEPTION;
      exceptionMessage = exceptionMessage.removeStart(limitPrefix);
    }
    return fromExceptionDetails(integration, exceptionType, exceptionMessage);
  }

  /**
   * @description Captures a DmlException as the DML errors it reports, so a row lock thrown by
   * insert or update is classified like one returned by Database.insert(records, false). Every
   * failed row's errors are combined, so the most severe decides.
   * @param integration the integration's name; blank means no integration-specific overrides
   * @param error the exception
   * @return the failure, of kind DML_ERRORS; of kind APEX_EXCEPTION for a DmlException constructed
   * in code, which has no failed rows to report
   * @throws IllegalArgumentException if error is null
   */
  public static IntegrationFailure fromDmlException(
    String integration,
    DmlException error
  ) {
    if (error == null) {
      throw new IllegalArgumentException('Cannot capture a null DmlException.');
    }
    // A DmlException constructed in code carries no row data, and getNumDml() on it throws
    // System.UnexpectedException, which can't be caught even by catch (Exception). One thrown by a
    // DML statement always says "first error:" in its message, which tells the two apart.
    String message = error.getMessage();
    if (message == null || !message.contains(DML_STATEMENT_MARKER)) {
      return fromException(integration, error);
    }
    Integer failedRows = error.getNumDml();
    // Database.Error has no public constructor; deserializing is the only way to build one.
    List<Map<String, Object>> errors = new List<Map<String, Object>>();
    for (Integer row = 0; row < failedRows; row++) {
      errors.add(
        new Map<String, Object>{
          'statusCode' => error.getDmlStatusCode(row),
          'message' => error.getDmlMessage(row),
          'fields' => error.getDmlFieldNames(row)
        }
      );
    }
    return fromDmlErrors(
      integration,
      (List<Database.Error>) JSON.deserialize(
        JSON.serialize(errors),
        List<Database.Error>.class
      )
    );
  }

  // Tests can't construct a LimitException, so classifier tests capture one by its type name here.
  // Tests of the Finalizer path pass the AsyncException a Finalizer really receives instead.
  @TestVisible
  private static IntegrationFailure fromExceptionDetails(
    String integration,
    String exceptionType,
    String exceptionMessage
  ) {
    return new IntegrationFailure(integration, exceptionType, exceptionMessage);
  }

  /**
   * @description Returns the failure's text: what overrides search and what the request ledger
   * records. The response body (HTTP_RESPONSE), the exception message (CALLOUT_EXCEPTION), each
   * DML error as "STATUS_CODE: message" on its own line (DML_ERRORS), or "Type: message"
   * (APEX_EXCEPTION).
   * @return the text; never null
   */
  public String text() {
    switch on kind {
      when HTTP_RESPONSE {
        return responseBody == null ? '' : responseBody;
      }
      when CALLOUT_EXCEPTION {
        return exceptionMessage;
      }
      when DML_ERRORS {
        List<String> lines = new List<String>();
        for (Database.Error error : dmlErrors) {
          lines.add(error.getStatusCode() + ': ' + error.getMessage());
        }
        return String.join(lines, '\n');
      }
      when else {
        return exceptionType + ': ' + exceptionMessage;
      }
    }
  }

  /**
   * @description Returns a fingerprint of the failure: equal for failures that differ only in
   * numbers, such as timestamps, record Ids or counters. Used to spot a request that fails the same
   * way on every attempt.
   * @return a 64-character SHA-256 hex digest of the kind, the status code and the start of the
   * text with every run of digits replaced by #
   */
  public String signature() {
    String normalisedText = text()
      .left(SIGNATURE_TEXT_LENGTH)
      .replaceAll('[0-9]+', '#');
    String identity = kind + '|' + statusCode + '|' + normalisedText;
    return EncodingUtil.convertToHex(
      Crypto.generateDigest('SHA-256', Blob.valueOf(identity))
    );
  }
}
