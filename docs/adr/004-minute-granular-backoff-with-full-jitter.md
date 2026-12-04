# 004. Minute-granular backoff with full jitter

- **Status:** Accepted (2026-12-04)
- **Proposed:** 2026-10-28

## Context

Apex has no sleep, so waiting means scheduling a later job, and `AsyncOptions` takes whole minutes
(at most 10). Many requests often fail together, for example during a receiver outage; if they all
retry on the same schedule, they hit the recovering receiver at the same moment.

## Options

1. **Fixed delay.** Predictable, but synchronised retries.
2. **Exponential backoff.** Spreads attempts over time, but requests that failed together still
   retry together.
3. **Exponential backoff with full jitter:** a random delay between zero and the exponential
   ceiling.

## Decision

Option 3, in whole minutes: after n failed attempts the ceiling is 2^(n-1) minutes, capped at 60,
and the delay is a random whole number in [0, ceiling] from `Crypto.getRandomInteger()`.

## Consequences

- A delay of 0 is a valid draw; the attempt cap, not the delay, ends a failing request.
- Delays over 10 minutes are carried by the sweeper, which runs every 15 minutes, so a long delay can
  run up to 15 minutes late.
- The random number is a parameter of a test-visible method, so tests pin it.
