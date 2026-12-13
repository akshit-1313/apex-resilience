# 003. Queueable and Finalizer as the fast path, sweeper as the source of truth

- **Status:** Accepted (2026-12-04)
- **Proposed:** 2026-10-28

## Context

Each attempt needs its own transaction, with callouts allowed. CPU and heap limits throw a
`LimitException`, which Apex can't catch; it can only be observed afterwards. A Transaction
Finalizer runs after a Queueable in a separate transaction and can see it, but the docs warn a
Finalizer can fail to run. Developer-edition and scratch orgs also cap a Queueable chain at 5, and
`AsyncOptions` delays a Queueable by at most 10 minutes.

## Options

1. **Batch Apex only.** Simple scheduling, but slow to react and can't observe a `LimitException`
   per request.
2. **Queueable chains only.** Fast, but a lost Finalizer or a broken chain strands a request
   forever.
3. **Queueable plus Finalizer for speed, and a scheduled sweeper that trusts only the ledger.**

## Decision

Option 3. One `IntegrationDispatchJob` per attempt, with an `IntegrationDispatchFinalizer` that
records a job that died and enqueues retries due within 10 minutes. `IntegrationSweeper` runs every
15 minutes and dispatches everything due that no job owns, plus orphans whose job and Finalizer
both died.

## Consequences

- One request per job: a `LimitException` kills one attempt of one request, and the Finalizer knows
  which request to record it on.
- The Finalizer doesn't receive the `LimitException` itself but a `System.AsyncException` whose
  message starts with `System.LimitException:` (seen in a real org, 12 Dec 2026). The library
  unwraps that shape; tests use it rather than a hand-built type name.
- Correctness never depends on the Finalizer running; latency does.
- Enqueue capacity (50 per synchronous transaction, 1 per asynchronous) is respected; anything over
  it waits for the sweeper rather than failing the caller. In the caller's transaction (`submit()`,
  replay) the library takes at most half the free slots, rounded down, because exceeding the limit
  is an uncatchable `LimitException` that rolls back the caller's work (found in a real org on
  12 Dec 2026). So async callers always wait for the sweeper.
- A dispatch-loop cap dead-letters a request enqueued twice its attempt cap without finishing.
