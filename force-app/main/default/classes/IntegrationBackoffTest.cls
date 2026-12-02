/**
 * Tests for IntegrationBackoff: the ceiling for each attempt, the delay for pinned random numbers
 * (including negative and extreme ones), and that real random delays stay in range.
 *
 * ApexUnitTestClassShouldHaveRunAs is suppressed: pure arithmetic, nothing depends on the user.
 */
@IsTest
@SuppressWarnings('PMD.ApexUnitTestClassShouldHaveRunAs')
private class IntegrationBackoffTest {
  @IsTest
  static void ceilingDoublesUpToSixtyMinutes() {
    Map<Integer, Integer> expectedCeilings = new Map<Integer, Integer>{
      1 => 1,
      2 => 2,
      3 => 4,
      4 => 8,
      5 => 16,
      6 => 32,
      7 => 60,
      8 => 60,
      999 => 60
    };
    List<String> mismatches = new List<String>();

    for (Integer attemptsMade : expectedCeilings.keySet()) {
      Integer actual = IntegrationBackoff.ceilingMinutes(attemptsMade);
      if (actual != expectedCeilings.get(attemptsMade)) {
        mismatches.add(
          attemptsMade +
            ' attempts: expected ' +
            expectedCeilings.get(attemptsMade) +
            ', got ' +
            actual
        );
      }
    }

    Assert.areEqual(
      0,
      mismatches.size(),
      'Wrong ceilings: ' + String.join(mismatches, '; ')
    );
  }

  @IsTest
  static void delayMapsAnyRandomNumberIntoRange() {
    // Each row: attempts made, random number, expected delay. The ceiling after 3 attempts is 4.
    List<List<Integer>> rows = new List<List<Integer>>{
      new List<Integer>{ 3, 0, 0 },
      new List<Integer>{ 3, 4, 4 },
      new List<Integer>{ 3, 5, 0 },
      new List<Integer>{ 3, 7, 2 },
      new List<Integer>{ 3, -1, 1 },
      new List<Integer>{ 3, -7, 2 },
      new List<Integer>{ 3, 2147483647, 2 },
      // The lowest Integer, written this way because 2147483648 itself is not a valid literal`n      new List<Integer>{ 3, -2147483647 - 1, 3 },
      new List<Integer>{ 1, 12345, 1 }
    };
    List<String> mismatches = new List<String>();

    for (List<Integer> row : rows) {
      Integer actual = IntegrationBackoff.delayMinutes(row[0], row[1]);
      if (actual != row[2]) {
        mismatches.add(
          row[0] +
            ' attempts, random ' +
            row[1] +
            ': expected ' +
            row[2] +
            ', got ' +
            actual
        );
      }
    }

    Assert.areEqual(
      0,
      mismatches.size(),
      'Wrong delays: ' + String.join(mismatches, '; ')
    );
  }

  @IsTest
  static void randomDelaysStayWithinTheCeiling() {
    List<String> outOfRange = new List<String>();

    for (Integer attemptsMade = 1; attemptsMade <= 8; attemptsMade++) {
      Integer ceiling = IntegrationBackoff.ceilingMinutes(attemptsMade);
      for (Integer draw = 0; draw < 25; draw++) {
        Integer delay = IntegrationBackoff.delayMinutes(attemptsMade);
        if (delay < 0 || delay > ceiling) {
          outOfRange.add(attemptsMade + ' attempts: ' + delay);
        }
      }
    }

    Assert.areEqual(
      0,
      outOfRange.size(),
      'Delays outside [0, ceiling]: ' + String.join(outOfRange, '; ')
    );
  }

  @IsTest
  static void rejectsFewerThanOneAttempt() {
    List<Integer> invalid = new List<Integer>{ null, 0, -1 };
    List<String> problems = new List<String>();

    for (Integer attemptsMade : invalid) {
      try {
        IntegrationBackoff.ceilingMinutes(attemptsMade);
        problems.add(attemptsMade + ' did not throw');
      } catch (IllegalArgumentException expected) {
        if (!expected.getMessage().contains('' + attemptsMade)) {
          problems.add(attemptsMade + ': message does not name the input');
        }
      }
    }

    Assert.areEqual(
      0,
      problems.size(),
      'Invalid attempt counts must be rejected: ' + String.join(problems, '; ')
    );
  }
}
