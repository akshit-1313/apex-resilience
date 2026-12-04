# 009. Repeated identical failures become POISON at the attempt cap

- **Status:** Accepted (2026-12-04)
- **Proposed:** 2026-12-02

## Context

A message that fails the same way on every attempt is probably wrong itself, not unlucky, so it
should end as POISON. But "the same way" is hard to judge: response bodies carry timestamps and Ids,
and an outage returns the same 503 body for minutes. Separately, a `LimitException` is usually
deterministic for the same message.

## Options

1. **POISON after N identical failures in a row (say 3).** Stops early, but dead-letters healthy
   messages during every outage.
2. **Ignore repetition.** Everything that runs out of attempts looks the same to the person triaging.
3. **Compare failure signatures, and decide at the attempt cap.**

## Decision

Option 3. Each failure gets a signature: SHA-256 of its kind, status code and the first 2,000
characters of its text with every run of digits replaced by `#`. When the attempts run out and every
attempt failed with the same signature, the verdict recorded is POISON; otherwise RETRYABLE. A
`LimitException` is retried once and dead-lettered as POISON if it repeats.

## Consequences

- No healthy message is dead-lettered early because of an outage.
- The person triaging sees whether a dead-lettered request failed identically (POISON) or
  differently (RETRYABLE).
- Numbers inside the text are ignored for the comparison, so two different order numbers in an
  otherwise identical error count as the same failure, which is the intent.
