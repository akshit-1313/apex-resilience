/**
 * Tests for IntegrationFailure: each factory captures the right values and only those, the DML
 * errors can't be changed from outside, and inputs with nothing to classify are rejected.
 *
 * ApexUnitTestClassShouldHaveRunAs is suppressed: runAs verifies behaviour under a user's
 * permissions and sharing, and this class reads and writes no data, so nothing about it depends
 * on the running user.
 */
@IsTest
@SuppressWarnings('PMD.ApexUnitTestClassShouldHaveRunAs')
private class IntegrationFailureTest {
  // Database.Error has no public constructor; JSON.deserialize is the only way to build one.
  private static List<Database.Error> dmlErrors(String errorsJson) {
    return (List<Database.Error>) JSON.deserialize(
      errorsJson,
      List<Database.Error>.class
    );
  }

  @IsTest
  static void fromResponseCapturesStatusAndBody() {
    HttpResponse response = new HttpResponse();
    response.setStatusCode(503);
    response.setBody('Service Unavailable');

    IntegrationFailure failure = IntegrationFailure.fromResponse(
      'SAP_PI_Orders',
      response
    );
    // Changing the response afterwards must not change the captured failure.
    response.setStatusCode(200);
    response.setBody('changed');

    List<String> problems = new List<String>();
    if (failure.integration != 'SAP_PI_Orders') {
      problems.add('integration: ' + failure.integration);
    }
    if (failure.kind != IntegrationFailure.FailureKind.HTTP_RESPONSE) {
      problems.add('kind: ' + failure.kind);
    }
    if (failure.statusCode != 503) {
      problems.add('statusCode: ' + failure.statusCode);
    }
    if (failure.responseBody != 'Service Unavailable') {
      problems.add('responseBody: ' + failure.responseBody);
    }
    if (failure.exceptionMessage != null || failure.getDmlErrors() != null) {
      problems.add('fields for other kinds are set');
    }
    Assert.areEqual(
      0,
      problems.size(),
      'fromResponse captured the wrong values: ' + String.join(problems, '; ')
    );
  }

  @IsTest
  static void fromCalloutExceptionCapturesMessage() {
    IntegrationFailure failure = IntegrationFailure.fromCalloutException(
      null,
      new CalloutException('Read timed out')
    );

    List<String> problems = new List<String>();
    if (failure.integration != null) {
      problems.add('integration: ' + failure.integration);
    }
    if (failure.kind != IntegrationFailure.FailureKind.CALLOUT_EXCEPTION) {
      problems.add('kind: ' + failure.kind);
    }
    if (failure.exceptionMessage != 'Read timed out') {
      problems.add('exceptionMessage: ' + failure.exceptionMessage);
    }
    if (
      failure.statusCode != null ||
      failure.responseBody != null ||
      failure.getDmlErrors() != null
    ) {
      problems.add('fields for other kinds are set');
    }
    Assert.areEqual(
      0,
      problems.size(),
      'fromCalloutException captured the wrong values: ' +
      String.join(problems, '; ')
    );
  }

  @IsTest
  static void fromDmlErrorsCapturesACopyOfTheErrors() {
    List<Database.Error> errors = dmlErrors(
      '[{"statusCode":"UNABLE_TO_LOCK_ROW","message":"unable to obtain exclusive access to this record","fields":[]},' +
      '{"statusCode":"FIELD_CUSTOM_VALIDATION_EXCEPTION","message":"Plant is required","fields":["Plant__c"]}]'
    );

    IntegrationFailure failure = IntegrationFailure.fromDmlErrors(
      'SAP_PI_Orders',
      errors
    );
    // Neither the caller's list nor a returned copy may change the captured errors.
    errors.clear();
    failure.getDmlErrors().clear();

    List<String> problems = new List<String>();
    if (failure.kind != IntegrationFailure.FailureKind.DML_ERRORS) {
      problems.add('kind: ' + failure.kind);
    }
    List<Database.Error> captured = failure.getDmlErrors();
    if (captured.size() != 2) {
      problems.add('expected 2 errors, got ' + captured.size());
    } else if (
      captured[0].getStatusCode() != StatusCode.UNABLE_TO_LOCK_ROW ||
      captured[1].getStatusCode() !=
      StatusCode.FIELD_CUSTOM_VALIDATION_EXCEPTION
    ) {
      problems.add(
        'wrong errors: ' +
          captured[0].getStatusCode() +
          ', ' +
          captured[1].getStatusCode()
      );
    }
    if (
      failure.statusCode != null ||
      failure.responseBody != null ||
      failure.exceptionMessage != null
    ) {
      problems.add('fields for other kinds are set');
    }
    Assert.areEqual(
      0,
      problems.size(),
      'fromDmlErrors captured the wrong values: ' + String.join(problems, '; ')
    );
  }

  @IsTest
  static void rejectsInputsWithNothingToClassify() {
    List<String> problems = new List<String>();

    try {
      IntegrationFailure.fromResponse('Test', null);
      problems.add('fromResponse(null) did not throw');
    } catch (IllegalArgumentException expected) {
      checkMessage(expected, 'null HttpResponse', problems);
    }
    try {
      IntegrationFailure.fromCalloutException('Test', null);
      problems.add('fromCalloutException(null) did not throw');
    } catch (IllegalArgumentException expected) {
      checkMessage(expected, 'null CalloutException', problems);
    }
    try {
      IntegrationFailure.fromDmlErrors('Test', null);
      problems.add('fromDmlErrors(null) did not throw');
    } catch (IllegalArgumentException expected) {
      checkMessage(expected, 'null or empty', problems);
    }
    try {
      IntegrationFailure.fromDmlErrors('Test', new List<Database.Error>());
      problems.add('fromDmlErrors(empty) did not throw');
    } catch (IllegalArgumentException expected) {
      checkMessage(expected, 'null or empty', problems);
    }

    Assert.areEqual(
      0,
      problems.size(),
      'Inputs with nothing to classify must be rejected: ' +
      String.join(problems, '; ')
    );
  }

  @IsTest
  static void fromExceptionCapturesTypeAndMessage() {
    IntegrationFailure failure = IntegrationFailure.fromException(
      'SAP_PI_Orders',
      new NullPointerException()
    );
    List<String> problems = new List<String>();

    if (failure.kind != IntegrationFailure.FailureKind.APEX_EXCEPTION) {
      problems.add('kind: ' + failure.kind);
    }
    if (failure.exceptionType != 'System.NullPointerException') {
      problems.add('exceptionType: ' + failure.exceptionType);
    }
    if (failure.statusCode != null || failure.getDmlErrors() != null) {
      problems.add('fields for other kinds are set');
    }
    try {
      IntegrationFailure.fromException('Test', null);
      problems.add('fromException(null) did not throw');
    } catch (IllegalArgumentException expected) {
      checkMessage(expected, 'null Exception', problems);
    }

    Assert.areEqual(
      0,
      problems.size(),
      'fromException captured the wrong values: ' + String.join(problems, '; ')
    );
  }

  @IsTest
  static void fromExceptionUnwrapsTheLimitAFinalizerReceives() {
    // What a Finalizer received in a real org when its job hit the CPU limit.
    IntegrationFailure limitHit = IntegrationFailure.fromException(
      'SAP_PI_Orders',
      new AsyncException('System.LimitException: Apex CPU time limit exceeded')
    );
    IntegrationFailure otherAsync = IntegrationFailure.fromException(
      'SAP_PI_Orders',
      new AsyncException('Maximum stack depth has been reached.')
    );
    List<String> problems = new List<String>();

    if (limitHit.exceptionType != 'System.LimitException') {
      problems.add('limit exceptionType: ' + limitHit.exceptionType);
    }
    if (limitHit.exceptionMessage != 'Apex CPU time limit exceeded') {
      problems.add('limit exceptionMessage: ' + limitHit.exceptionMessage);
    }
    if (otherAsync.exceptionType != 'System.AsyncException') {
      problems.add('other exceptionType: ' + otherAsync.exceptionType);
    }

    Assert.areEqual(
      0,
      problems.size(),
      'Wrong unwrapping: ' + String.join(problems, '; ')
    );
  }

  @IsTest
  static void fromDmlExceptionKeepsTheStatusCodes() {
    IntegrationFailure fromRealDml;
    try {
      insert new Account();
    } catch (DmlException error) {
      fromRealDml = IntegrationFailure.fromDmlException('Test', error);
    }
    IntegrationFailure fromConstructed = IntegrationFailure.fromDmlException(
      'Test',
      new DmlException('built in code, no rows')
    );
    List<String> problems = new List<String>();

    if (fromRealDml == null) {
      problems.add('inserting an Account with no Name should throw');
    } else if (
      fromRealDml.kind != IntegrationFailure.FailureKind.DML_ERRORS ||
      fromRealDml.getDmlErrors()[0].getStatusCode() !=
      StatusCode.REQUIRED_FIELD_MISSING
    ) {
      problems.add('real DmlException: ' + fromRealDml.text());
    }
    if (fromConstructed.kind != IntegrationFailure.FailureKind.APEX_EXCEPTION) {
      problems.add('a DmlException with no rows is an Apex exception');
    }
    try {
      IntegrationFailure.fromDmlException('Test', null);
      problems.add('fromDmlException(null) did not throw');
    } catch (IllegalArgumentException expected) {
      checkMessage(expected, 'null DmlException', problems);
    }

    Assert.areEqual(
      0,
      problems.size(),
      'fromDmlException captured the wrong values: ' +
      String.join(problems, '; ')
    );
  }

  @IsTest
  static void textDescribesEachKind() {
    HttpResponse withBody = new HttpResponse();
    withBody.setStatusCode(500);
    withBody.setBody('Material does not exist');
    HttpResponse withoutBody = new HttpResponse();
    withoutBody.setStatusCode(503);
    Map<String, IntegrationFailure> failures = new Map<String, IntegrationFailure>{
      'Material does not exist' => IntegrationFailure.fromResponse(
        'Test',
        withBody
      ),
      '' => IntegrationFailure.fromResponse('Test', withoutBody),
      'Read timed out' => IntegrationFailure.fromCalloutException(
        'Test',
        new CalloutException('Read timed out')
      ),
      'UNABLE_TO_LOCK_ROW: locked\nREQUIRED_FIELD_MISSING: Name' => IntegrationFailure.fromDmlErrors(
        'Test',
        dmlErrors(
          '[{"statusCode":"UNABLE_TO_LOCK_ROW","message":"locked","fields":[]},' +
          '{"statusCode":"REQUIRED_FIELD_MISSING","message":"Name","fields":[]}]'
        )
      ),
      'System.LimitException: Apex CPU time limit exceeded' => IntegrationFailure.fromException(
        'Test',
        new AsyncException(
          'System.LimitException: Apex CPU time limit exceeded'
        )
      )
    };
    List<String> mismatches = new List<String>();

    for (String expectedText : failures.keySet()) {
      String actualText = failures.get(expectedText).text();
      if (actualText != expectedText) {
        mismatches.add(
          'expected "' + expectedText + '", got "' + actualText + '"'
        );
      }
    }

    Assert.areEqual(
      0,
      mismatches.size(),
      'Wrong failure text: ' + String.join(mismatches, '; ')
    );
  }

  @IsTest
  static void signatureIgnoresNumbersButNotWords() {
    String first = httpFailure(500, 'Order 4711 failed at 2026-12-02T10:15:00Z')
      .signature();
    List<String> problems = new List<String>();

    if (first.length() != 64) {
      problems.add(
        'a SHA-256 hex digest has 64 characters, got ' + first.length()
      );
    }
    if (
      httpFailure(500, 'Order 9 failed at 2026-12-03T23:59:59Z').signature() !=
      first
    ) {
      problems.add('only numbers differ, so the signature must be the same');
    }
    if (
      httpFailure(500, 'Order 4711 rejected at 2026-12-02T10:15:00Z')
        .signature() == first
    ) {
      problems.add('different words must give a different signature');
    }
    if (
      httpFailure(502, 'Order 4711 failed at 2026-12-02T10:15:00Z')
        .signature() == first
    ) {
      problems.add('a different status code must give a different signature');
    }

    Assert.areEqual(
      0,
      problems.size(),
      'Signature is wrong: ' + String.join(problems, '; ')
    );
  }

  private static IntegrationFailure httpFailure(
    Integer statusCode,
    String body
  ) {
    HttpResponse response = new HttpResponse();
    response.setStatusCode(statusCode);
    response.setBody(body);
    return IntegrationFailure.fromResponse('Test', response);
  }

  private static void checkMessage(
    Exception thrown,
    String expectedText,
    List<String> problems
  ) {
    if (!thrown.getMessage().contains(expectedText)) {
      problems.add(
        'message should mention "' + expectedText + '": ' + thrown.getMessage()
      );
    }
  }
}
