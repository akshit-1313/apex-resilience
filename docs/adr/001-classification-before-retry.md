# 001. Classify every failure before deciding to retry

- **Status:** Accepted (2026-12-04)
- **Proposed:** 2026-10-28

## Context

Most retry libraries assume a failure is worth retrying and only decide how often and how long to
wait. In integrations that assumption is expensive: a timeout recovers on its own, but a missing
master-data record or a rejected payload fails identically every time, fills the queue, and burns
the org's daily async allowance that every other process shares.

## Options

1. **Retry everything with a cap.** Simple, but every deterministic failure uses its whole attempt
   budget and reaches a person late.
2. **Retry by status code only.** Covers HTTP, but not callout exceptions, DML errors or errors
   reported inside a 500, such as SOAP faults.
3. **Classify every failure into one verdict first,** then let the verdict drive what happens.

## Decision

Option 3. Every failure gets exactly one verdict:

- **RETRYABLE**: transient; retry with backoff.
- **TERMINAL**: the same message can succeed once someone fixes something outside it
  (configuration, permissions, master data, a validation rule). Don't retry; a person fixes the
  cause, then replays.
- **POISON**: only a different message can succeed. Quarantine it.

Classifiers exist for HTTP responses (status codes and SOAP faults), callout exceptions, DML errors
and other Apex exceptions, behind one interface (`FailureClassifier`) and one input type
(`IntegrationFailure`).

## Consequences

- The verdict is the library's core abstraction; retry, dead-lettering and replay all hang off it.
- A status code can't always tell TERMINAL from POISON or a business error from an outage, so
  per-integration overrides are needed (ADR 006).
- Classification rules must be documented and tested row by row, because a wrong row silently
  changes behaviour.
