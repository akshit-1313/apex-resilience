# Classification comes before retry

_How I built failure-aware integrations in Apex, and what the platform taught me along the way._

## Retrying the wrong failures

At work I built automated re-triggering for failed SAP interfaces, and it cut the manual recovery
effort by about 40%. The lesson that stuck wasn't about retry counts or delays. It was this: **a
timeout you retry; a missing master-data record you don't.** The second one fails identically every
time, fills the queue, and burns the async allowance that every other process in the org shares.

Most retry libraries start from "how many times, and how long between?". apex-resilience, the
open-source Apex library I built from that experience, starts one step earlier: what kind of failure
is this?

## Three verdicts

Every failure gets exactly one verdict:

- **RETRYABLE**: transient. Retry with backoff. Timeouts, 429, most 5xx, `UNABLE_TO_LOCK_ROW`.
- **TERMINAL**: the same message can succeed once someone fixes something _outside_ it:
  configuration, permissions, master data, a validation rule. Don't retry; a person fixes the cause,
  then replays.
- **POISON**: only a _different_ message can succeed. Quarantine it.

The line between the last two is the useful one. If fixing the org would make this exact message
succeed, it's TERMINAL. If the message itself has to change, it's POISON.

There are classifiers for HTTP responses (status codes, plus SOAP faults, which travel on a 500),
callout exceptions, DML errors and any other Apex exception, all behind one interface.

## What the platform forces on you

Apex makes retry harder than most runtimes, and every constraint shaped the design:

- **There is no sleep.** A retry is a new asynchronous job. `AsyncOptions` can delay a Queueable by
  at most 10 minutes, so backoff is minute-granular, and anything later is picked up by a scheduled
  sweeper.
- **No callout after DML in the same transaction.** The job that runs an attempt can't even mark the
  request as "processing" before it calls out. That ruled out the obvious locking scheme.
- **`LimitException` can't be caught.** CPU or heap exhaustion is only visible afterwards, from a
  Transaction Finalizer. So every attempt runs in its own Queueable with a Finalizer, and one request
  per job means a limit kills one attempt of one request, never a whole batch.
- **Non-2xx responses don't throw.** Status codes must be classified explicitly.
- **Finalizers can fail to run**, and scratch orgs cap a Queueable chain at 5. So the sweeper, not
  the chain, is the source of truth.

## The design in one paragraph

A request is a record on a custom object, `IntegrationRequest__c`: queryable, reportable, updatable,
and it survives a job that dies. `submit()` records it, with an optional idempotency key that is
unique on the object, and enqueues a job. The job runs your handler, the failure is classified, and
the request moves to Queued for a retry (with full-jitter backoff), Succeeded, NeedsAttention
(TERMINAL) or DeadLettered (POISON). The Finalizer enqueues retries that are due soon; a sweeper
every 15 minutes dispatches everything else that's due, including orphans whose job and Finalizer
both died. Admins work the queue from list views and replay fixed requests from a Flow action.

Two details I'm proud of:

- **Dispatch tokens instead of locks.** Two jobs can end up holding the same request. Every enqueue
  writes a fresh random token and hands it to the job; a job whose token no longer matches does
  nothing. There's no `FOR UPDATE` held across a callout that can take two minutes, and no write
  before the callout. It's safe because an enqueued job never starts before the enqueuing
  transaction commits.
- **POISON at the cap, not after three strikes.** A failure signature (the text with every run of
  digits replaced, so timestamps and Ids don't matter) tells me whether a request failed the same way
  every time. But I only call it POISON when the attempts run out: during an outage, every request
  gets the same 503 for minutes, and "three identical failures" would dead-letter healthy messages.

## Overrides for the cases status codes get wrong

SAP PI reports some business errors, like "material does not exist", as HTTP 500. By status code
that's RETRYABLE, and it's wrong. Per-integration rules in Custom Metadata fix it without code: for
`SAP_PI_Orders`, a 500 containing "Material does not exist" is TERMINAL. Per-integration policies
tune the attempt cap, a circuit breaker and a bulkhead the same way.

## Things the platform taught me while building it

Each of these I found by running code in a scratch org, not by reading:

1. `getAll()` on Custom Metadata silently cuts Long Text Area values to 255 characters. A cut match
   string matches _more_ failures than its author meant, so rules load with one SOQL query instead.
2. At API 67, a plain `insert` was refused for fields the running user had no field-level access to.
   The library reads and writes its own ledger in explicit system mode; callers need no access to it.
3. Calling `getNumDml()` on a `DmlException` you constructed yourself throws
   `System.UnexpectedException`, which can't be caught even by `catch (Exception e)`.
4. Apex tests _do_ run the jobs a Finalizer enqueues, but how many chained jobs a test runner
   executes varied between runs. Tests that depend on chain depth are flaky, so I simulate the
   "chain too deep" failure instead.
5. A scratch org stops accepting asynchronous test runs after enough of them in 24 hours. Running
   each test class synchronously still works.
6. A best-effort write with `allOrNone=false` hid a real bug in my circuit breaker: an upsert on a
   key the query hadn't selected. The tests caught it only because they assert the outcome, not just
   the absence of an exception.

## How it's tested

Every classifier is table-driven: each test collects every wrong row and asserts once, so a failure
lists all of them. Before each change, I break two things on purpose, confirm the tests name both,
and restore the file byte-for-byte. That caught tests that would have passed a real bug, including
two breaks that masked each other until I ran them separately. CI creates a fresh scratch org per
run and gates on 90% coverage; the library sits at 100%.

## Beyond the decision

The decision layer made the next features small: a per-integration circuit breaker (its state lives
on a record, because statics reset every transaction), bulkheads that cap how many requests one
integration may have in flight, a helper that queues only the row-locked rows of a batch DML for
retry, and an optional Nebula Logger adapter through its `Callable` interface. The reasoning behind
each structural choice is written up as an architecture decision record in the repository.

## Try it

The code, the ADRs and an example handler are on GitHub:
[github.com/akshit-1313/apex-resilience](https://github.com/akshit-1313/apex-resilience).

The question I'd ask of any retry logic you have today: what does it do with a failure that will
never succeed?
