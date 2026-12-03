/**
 * Tests for ApexExceptionClassifier. A LimitException can't be constructed, so it is captured by
 * its type name through IntegrationFailure's test-visible factory.
 *
 * ApexUnitTestClassShouldHaveRunAs is suppressed: runAs verifies behaviour under a user's
 * permissions and sharing, and the classifier reads and writes no data, so nothing about it
 * depends on the running user.
 */
@IsTest
@SuppressWarnings('PMD.ApexUnitTestClassShouldHaveRunAs')
private class ApexExceptionClassifierTest {
  @IsTest
  static void classifiesByExceptionType() {
    Map<String, FailureClass> expectedVerdicts = new Map<String, FailureClass>{
      'System.LimitException' => FailureClass.RETRYABLE,
      'System.NullPointerException' => FailureClass.TERMINAL,
      'System.TypeException' => FailureClass.TERMINAL,
      'System.QueryException' => FailureClass.TERMINAL,
      // Type names are compared exactly, as Apex reports them
      'system.limitexception' => FailureClass.TERMINAL
    };
    FailureClassifier classifier = new ApexExceptionClassifier();
    List<String> mismatches = new List<String>();

    for (String exceptionType : expectedVerdicts.keySet()) {
      FailureClass expectedVerdict = expectedVerdicts.get(exceptionType);
      FailureClass actualVerdict = classifier.classify(
        IntegrationFailure.fromExceptionDetails('Test', exceptionType, 'boom')
      );
      if (actualVerdict != expectedVerdict) {
        mismatches.add(
          exceptionType +
            ': expected ' +
            expectedVerdict +
            ', got ' +
            actualVerdict
        );
      }
    }

    Assert.areEqual(
      0,
      mismatches.size(),
      'Misclassified exceptions: ' + String.join(mismatches, '; ')
    );
  }

  @IsTest
  static void classifiesARealException() {
    FailureClass verdict = new ApexExceptionClassifier()
      .classify(
        IntegrationFailure.fromException(
          'Test',
          new IllegalArgumentException('bad input')
        )
      );

    Assert.areEqual(
      FailureClass.TERMINAL,
      verdict,
      'An ordinary exception is a code problem a person must fix'
    );
  }

  @IsTest
  static void rejectsFailuresItDoesNotHandle() {
    HttpResponse response = new HttpResponse();
    response.setStatusCode(500);
    // Each key is text the error message must contain.
    Map<String, IntegrationFailure> failures = new Map<String, IntegrationFailure>{
      'null' => null,
      'HTTP_RESPONSE' => IntegrationFailure.fromResponse('Test', response),
      'CALLOUT_EXCEPTION' => IntegrationFailure.fromCalloutException(
        'Test',
        new CalloutException('Read timed out')
      )
    };
    FailureClassifier classifier = new ApexExceptionClassifier();
    List<String> problems = new List<String>();

    for (String expectedText : failures.keySet()) {
      try {
        FailureClass verdict = classifier.classify(failures.get(expectedText));
        problems.add(
          expectedText + ': returned ' + verdict + ' instead of throwing'
        );
      } catch (IllegalArgumentException expected) {
        if (!expected.getMessage().contains(expectedText)) {
          problems.add(
            expectedText +
              ': error message does not say why: ' +
              expected.getMessage()
          );
        }
      }
    }

    Assert.areEqual(
      0,
      problems.size(),
      'Failures this classifier does not handle must be rejected: ' +
      String.join(problems, '; ')
    );
  }
}
