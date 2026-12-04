# 008. Dispatch tokens instead of row locks

- **Status:** Accepted (2026-12-04)
- **Proposed:** 2026-12-02

## Context

Two jobs can hold the same request: the Finalizer enqueues a retry and the sweeper later finds the
same request, or a job sits in the queue long enough to look orphaned. Only one of them may run the
attempt. The job also can't write anything before its handler runs, because Apex forbids a callout
after DML in the same transaction.

## Options

1. **`SELECT ... FOR UPDATE`.** Locks the row for the whole transaction, including a callout that
   may take up to 120 seconds, and contends with the sweeper.
2. **A "Processing" status written at the start of the job.** Impossible: it is DML before the
   callout.
3. **A token per enqueue:** every enqueue writes a fresh random `DispatchToken__c` and gives it to
   the job; a job whose token no longer matches does nothing.

## Decision

Option 3. The enqueuing transaction enqueues the job first and writes the token after; that is safe
because an enqueued job never starts before the enqueuing transaction commits. An attempt clears the
token when it records its outcome.

## Consequences

- No locks and no writes before the callout.
- The latest enqueue wins, so re-dispatching an orphan is always safe: if the old job ever runs, it
  does nothing.
- `Dispatches__c` counts enqueues, which caps dispatch loops.
