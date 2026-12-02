/**
 * @description How long to wait before retrying a request: exponential backoff with full jitter,
 * in whole minutes.
 *
 * After n failed attempts the ceiling is 2^(n-1) minutes, capped at 60, and the delay is a random
 * whole number of minutes in [0, ceiling].
 * - Whole minutes, because Apex has no sleep: a retry is a new Queueable, and
 *   AsyncOptions.MinimumQueueableDelayInMinutes takes whole minutes (at most 10). Longer delays are
 *   left to the sweeper.
 * - Full jitter, because many requests that failed together would otherwise retry together and hit
 *   the recovering receiver at the same moment. A delay of 0 is allowed: it is a valid draw.
 * - The cap keeps a long-failing request from waiting hours between attempts; the attempt cap, not
 *   the delay, is what ends it.
 */
public inherited sharing class IntegrationBackoff {
  @TestVisible
  private static final Integer MAX_DELAY_MINUTES = 60;

  /**
   * @description Returns the longest delay allowed after a number of failed attempts.
   * @param attemptsMade the attempts already made, at least 1
   * @return 2^(attemptsMade - 1) minutes, at most 60
   * @throws IllegalArgumentException if attemptsMade is null or less than 1
   */
  public static Integer ceilingMinutes(Integer attemptsMade) {
    if (attemptsMade == null || attemptsMade < 1) {
      throw new IllegalArgumentException(
        'Backoff needs at least 1 attempt made, got ' + attemptsMade + '.'
      );
    }
    Integer ceiling = 1;
    for (
      Integer doubling = 1;
      doubling < attemptsMade &&
      ceiling < MAX_DELAY_MINUTES;
      doubling++
    ) {
      ceiling *= 2;
    }
    return Math.min(ceiling, MAX_DELAY_MINUTES);
  }

  /**
   * @description Returns a random delay before the next attempt, using Crypto.getRandomInteger().
   * @param attemptsMade the attempts already made, at least 1
   * @return whole minutes in [0, ceilingMinutes(attemptsMade)]
   */
  public static Integer delayMinutes(Integer attemptsMade) {
    return delayMinutes(attemptsMade, Crypto.getRandomInteger());
  }

  // The random number is a parameter so tests can pin it. Math.mod keeps the dividend's sign, so the
  // result is in (-(ceiling + 1), ceiling + 1) and its absolute value is in [0, ceiling].
  @TestVisible
  private static Integer delayMinutes(Integer attemptsMade, Integer random) {
    Integer ceiling = ceilingMinutes(attemptsMade);
    return Math.abs(Math.mod(random, ceiling + 1));
  }
}
