# apex-resilience

[![CI](https://github.com/akshit-1313/apex-resilience/actions/workflows/ci.yml/badge.svg?branch=main&event=push)](https://github.com/akshit-1313/apex-resilience/actions/workflows/ci.yml?query=branch%3Amain+event%3Apush)

_Decide what to retry. Retry it safely. Park what will never succeed._

An open-source Apex library for Salesforce integrations that fail gracefully. Its core idea:
**classification comes before retry.**

> [!NOTE]
> **Status: v0.3.0 released.** Everything on the roadmap through v0.2 is built, tested and in the
> package. The API may still change before 1.0.

## Why

Most retry frameworks assume a failure is worth retrying and only ask how many times and how long
to wait. But a timeout is worth retrying, and a missing master-data record is not: it fails the
same way every time and just fills the queue. apex-resilience makes that decision its main
abstraction. Every failure gets one of three verdicts:

| Verdict     | Meaning                                                                                                                                                                                  | Examples                                                      |
| ----------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------- |
| `RETRYABLE` | Transient: the same request can succeed later. Retry with backoff.                                                                                                                       | Timeouts, 429, most 5xx, `UNABLE_TO_LOCK_ROW`                 |
| `TERMINAL`  | The same message can succeed once someone fixes something outside it: configuration, permissions, master data or a validation rule. Don't retry; a person fixes the cause, then replays. | 401, 403, 404, 409, missing master data                       |
| `POISON`    | Only a different message can succeed. Quarantine it.                                                                                                                                     | An unparseable payload, 400, 422, repeated identical failures |

Backoff with jitter, dead-lettering, idempotency and circuit breaking all build on that decision.

## What works today

Every classifier implements `FailureClassifier`, whose `classify` method takes an
`IntegrationFailure`: an immutable snapshot of one failed attempt, built from an HTTP response, a
`CalloutException` or a record's DML errors, plus the name of the integration it belongs to.

### HTTP responses

`HttpFailureClassifier` classifies a failed HTTP response: SOAP faults first, then the status code.

```apex
HttpResponse response = new Http().send(request);
if (response.getStatusCode() >= 300) {
  FailureClassifier classifier = new HttpFailureClassifier();
  FailureClass verdict = classifier.classify(
    IntegrationFailure.fromResponse('SAP_PI_Orders', response)
  );
  // RETRYABLE: retry with backoff. TERMINAL: alert a person. POISON: quarantine the message.
}
```

`new HttpFailureClassifier().classify(statusCode)` applies the status rules alone to a bare status
code.

**SOAP faults.** When the status is 400 or 500 and the body is a SOAP 1.1 or 1.2 fault, the
standard fault code decides:

| Fault code                                                 | Verdict      | Why                                                                                |
| ---------------------------------------------------------- | ------------ | ---------------------------------------------------------------------------------- |
| `Client` (SOAP 1.1), `Sender` (SOAP 1.2)                   | `POISON`     | The receiver says the message itself is wrong                                      |
| `VersionMismatch`, `MustUnderstand`, `DataEncodingUnknown` | `TERMINAL`   | A protocol or configuration mismatch; someone fixes the setup, then replays        |
| `Server` (1.1), `Receiver` (1.2), or any other code        | status rules | Usually transient. SAP PI also reports business errors here; overrides catch those |

A SOAP 1.1 dotted code such as `Client.Authentication` counts as `Client`. Bodies over 100,000
characters skip SOAP parsing and go straight to the status rules: XML parsing takes several times
the body's size in heap, and running out of heap can't be caught in Apex.

**Status codes:**

| Status code            | Verdict     | Why                                                                                                 |
| ---------------------- | ----------- | --------------------------------------------------------------------------------------------------- |
| 3xx                    | `TERMINAL`  | A redirect reached the classifier, so it wasn't followed; the endpoint configuration must change    |
| 408, 425, 429          | `RETRYABLE` | Timing problems; the same request can succeed later                                                 |
| 400, 422               | `POISON`    | The receiver rejected the body itself                                                               |
| Other 4xx              | `TERMINAL`  | Authentication, permissions, missing resources or conflicts: a person fixes the cause, then replays |
| 501, 505               | `TERMINAL`  | The server doesn't support the method or the HTTP version                                           |
| Other 5xx              | `RETRYABLE` | The server erred                                                                                    |
| Below 100 or above 599 | `RETRYABLE` | Invalid HTTP; RFC 9110 says to treat an invalid status code as a 5xx                                |

`null` and 100-299 throw `IllegalArgumentException`, because they aren't failures. So does a
failure of another kind passed to `HttpFailureClassifier`: that's a bug in the caller.

500 is retried by default, even though some middleware returns deterministic business errors as
500: SOAP 1.1 faults always travel on 500, SAP PI's included. SOAP `Client` faults are caught
above; for business errors reported as `Server` faults, planned per-integration overrides and
attempt caps are the defence.

### Callout exceptions

A callout that gets no response at all throws `CalloutException`. `CalloutFailureClassifier`
classifies it by its message, ignoring case:

```apex
try {
  HttpResponse response = new Http().send(request);
} catch (CalloutException error) {
  FailureClass verdict = new CalloutFailureClassifier()
    .classify(IntegrationFailure.fromCalloutException('SAP_PI_Orders', error));
}
```

| Message contains                   | Verdict     | Why                                                                                                    |
| ---------------------------------- | ----------- | ------------------------------------------------------------------------------------------------------ |
| `Unauthorized endpoint`            | `TERMINAL`  | The Remote Site Setting is missing                                                                     |
| `named credential`                 | `TERMINAL`  | The named credential is missing or not permitted                                                       |
| `PKIX`, `certificate`, `handshake` | `TERMINAL`  | A TLS trust or certificate problem                                                                     |
| `uncommitted work pending`         | `TERMINAL`  | A callout after DML in the same transaction: a bug in the calling code                                 |
| Anything else                      | `RETRYABLE` | Timeouts, resets, refused connections and unreachable hosts are usually transient; attempts are capped |

A host that doesn't resolve falls into the last row: Salesforce sends callouts through a proxy, so
it surfaces as `Unable to tunnel through proxy. Proxy returns "HTTP/1.1 503 Service Unavailable"`,
the same message as a host that is briefly down.

### DML errors

`DmlFailureClassifier` classifies the errors DML returned for one record, by each error's status
code. It takes `Database.Error`, so it works for insert, update, upsert and delete results alike:

```apex
List<Database.SaveResult> results = Database.update(records, false);
for (Database.SaveResult result : results) {
  if (!result.isSuccess()) {
    FailureClass verdict = new DmlFailureClassifier()
      .classify(IntegrationFailure.fromDmlErrors('SAP_PI_Orders', result.getErrors()));
  }
}
```

| Status code                                                                                                                                                                 | Verdict     | Why                                                                                                      |
| --------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------- | -------------------------------------------------------------------------------------------------------- |
| `UNABLE_TO_LOCK_ROW`, or any error whose message contains it                                                                                                                | `RETRYABLE` | Row-lock contention clears once the other transaction commits; this also catches a lock inside a trigger |
| `REQUIRED_FIELD_MISSING`, `STRING_TOO_LONG`, `INVALID_TYPE_ON_FIELD_IN_RECORD`, `INVALID_EMAIL_ADDRESS`, `NUMBER_OUTSIDE_VALID_RANGE`, `MALFORMED_ID`, `DUPLICATE_VALUE`    | `POISON`    | The record's own data is wrong, so only a different message can succeed                                  |
| Anything else, for example `FIELD_CUSTOM_VALIDATION_EXCEPTION`, `INVALID_OR_NULL_FOR_RESTRICTED_PICKLIST`, `INVALID_CROSS_REFERENCE_KEY`, `INSUFFICIENT_ACCESS_OR_READONLY` | `TERMINAL`  | A validation rule, a missing picklist value, missing master data or permissions: a person fixes it first |

When a record has several errors, the most severe wins: `POISON`, then `TERMINAL`, then
`RETRYABLE`. A record that is locked and also fails validation won't succeed on retry.

### Other Apex exceptions

Anything else the integration's work throws, such as a bug in the calling code or a
`LimitException` seen afterwards by a Transaction Finalizer, is captured with
`IntegrationFailure.fromException` and classified by `ApexExceptionClassifier`. A Finalizer
receives a `LimitException` wrapped in a `System.AsyncException` whose message starts with
`System.LimitException:`; `fromException` unwraps it, so it is classified as the limit it reports.

| Exception               | Verdict     | Why                                                                                     |
| ----------------------- | ----------- | --------------------------------------------------------------------------------------- |
| `System.LimitException` | `RETRYABLE` | CPU or heap ran out, possibly because of other work in the same transaction; retry once |
| Anything else           | `TERMINAL`  | A code problem that fails the same way every time until a person fixes it               |

Every failure also has `text()` (what overrides search) and `signature()`: a SHA-256 fingerprint of
its kind, status code and text with every run of digits replaced by `#`, so two failures that
differ only in timestamps or record Ids have the same signature.

### Sending work through the ledger

Classification is the decision; the request ledger acts on it. Write the work as a handler, then
submit requests: each one is recorded on `IntegrationRequest__c` and attempted by a Queueable,
retried with backoff while its failures are RETRYABLE, and parked for a person when they aren't.

```apex
public class SapOrderHandler implements IntegrationRequestHandler {
  public IntegrationFailure handle(IntegrationRequest__c request) {
    HttpRequest call = new HttpRequest();
    call.setEndpoint('callout:SAP_PI/orders');
    call.setMethod('POST');
    call.setBody(request.Payload__c);
    HttpResponse response = new Http().send(call); // a CalloutException is captured for you
    return response.getStatusCode() < 300
      ? null
      : IntegrationFailure.fromResponse(request.Integration__c, response);
  }
}

IntegrationRequests.submit(new IntegrationRequest__c(
  Integration__c = 'SAP_PI_Orders',
  Handler__c = 'SapOrderHandler',
  Payload__c = JSON.serialize(order),
  IdempotencyKey__c = 'ORDER-' + order.Id   // optional: submitting the same key again is a no-op
));
```

| Status           | Meaning                                                                                  |
| ---------------- | ---------------------------------------------------------------------------------------- |
| `Queued`         | Waiting for its first attempt or a retry; `NextAttemptAt__c` says when                   |
| `Succeeded`      | The handler returned null                                                                |
| `NeedsAttention` | TERMINAL: a person fixes the cause (configuration, data, code), then replays the request |
| `DeadLettered`   | POISON, or RETRYABLE with its attempts used up (default 5); never retried automatically  |

- Retries: exponential backoff with full jitter, in whole minutes (Apex has no sleep): a random
  delay up to 1, 2, 4, 8 … minutes, capped at 60.
- A request that fails identically on every attempt until its cap is recorded as POISON. A
  `LimitException`, seen by the job's Transaction Finalizer, is retried once.
- Each request runs in its own Queueable, with a Finalizer that records a job that died and
  enqueues retries due within 10 minutes. Anything else is picked up by the sweeper.
- In a handler, call out first and do DML last. A failed attempt is recorded in the same
  transaction, so DML done before the failure is committed and a retry repeats it; a savepoint
  can't help, because Apex allows no callout after one. DML that must come earlier should be safe
  to repeat, such as an upsert on an external ID.
- Every attempt adds an `IntegrationAttempt__c` row (master-detail to the request), written once
  and never edited: the payload it ran with, its outcome, verdict, status code, error and failure
  signature. The request holds only what scheduling needs; the **Attempts** related list shows the
  history, newest first. `IsLatest__c` marks each request's latest attempt, so the attempt list
  views **Needs Attention: Latest Attempt** and **Dead-lettered: Latest Attempt** show one row per
  request with the reason it's stuck.
- A complete, tested example lives in [examples/](examples/main/default/classes/ExampleOrderHandler.cls):
  a handler that sends a won Opportunity to an ERP as an order, with an Idempotency-Key header (the
  request number and payload revision, unchanged across retries), rebuilds orders from their
  Opportunities, and an override rule that makes its ERP's "Material does not exist" 500 TERMINAL.
  It is deployed and tested by CI but is not part of the package.
- Ledger reads and writes are in system mode: callers need no field access to the ledger, and the
  `IntegrationRequestAdmin` permission set is for the people who work the queue. The library's own
  bookkeeping also ignores record sharing (`IntegrationRequest__c` is Private), so an idempotency
  key finds another user's request and the sweeper sees every request, whoever scheduled it.

### Per-integration policies

`IntegrationPolicy__mdt` records tune one integration without code. Leave a field blank for the
default.

| Field                       | Default  | Meaning                                                              |
| --------------------------- | -------- | -------------------------------------------------------------------- |
| `Integration`               | required | The integration's name, matched without regard to case               |
| `Max Attempts`              | 5        | Attempt cap for a request that sets none                             |
| `Max Concurrent`            | no cap   | Bulkhead: the most requests of this integration enqueued at once     |
| `Circuit Failure Threshold` | 5        | Consecutive RETRYABLE failures that open the circuit; 0 turns it off |
| `Circuit Cooldown Minutes`  | 5        | How long an open circuit waits before letting an attempt through     |

### Circuit breaker

After a run of RETRYABLE failures from one integration's endpoint (5 by default), its circuit opens:
that integration's requests wait out a cooldown (5 minutes by default) instead of hammering an
endpoint that is down, without using any of their attempts. When the cooldown ends, the next
attempts are trials: a success closes the circuit, a failure reopens it. Waiting requests are
spread over the cooldown so they don't all arrive at the recovering endpoint at once.

Only RETRYABLE failures of HTTP responses and callouts count: TERMINAL and POISON are about one
message, not the endpoint. State lives on `IntegrationCircuit__c` (one record per integration, with
its own tab), because static variables reset every transaction. Tune or turn it off per integration
with `IntegrationPolicy__mdt`.

### Bulkheads

Set `Max Concurrent` on an integration's `IntegrationPolicy__mdt` to cap how many of its requests
are enqueued at once. One slow or failing integration then can't use the org's whole async
allowance and delay every other integration. Requests over the cap stay `Queued` and are dispatched
by the sweeper when there is room. Orphans (jobs that died) don't hold a slot.

### Row-lock retries for batch DML

Batch jobs drop records on row-lock contention. `IntegrationDmlRetry.insertRecords` and
`updateRecords` run partial DML as the calling user, and queue only the rows that failed with a
RETRYABLE error (row locks) on the ledger, where a handler re-applies each one later with backoff:

```apex
List<IntegrationDmlRetry.RowOutcome> outcomes =
  IntegrationDmlRetry.updateRecords('Order_Sync_Batch', orders);
// outcome.success, outcome.verdict, outcome.retryRequestId (set when queued), outcome.errors
```

Every other failure (bad data, validation rules) is returned to the caller unqueued.

### Nebula Logger

If [Nebula Logger](https://github.com/jongpie/NebulaLogger) is installed, every failed attempt is
logged there automatically: WARN when it will be retried, ERROR when it needs attention or was
dead-lettered, linked to its `IntegrationRequest__c`. There is no dependency: the library finds
Nebula's `CallableLogger` at runtime, and does nothing when it isn't installed.

### Operations

Run this once after installing, from Anonymous Apex, to schedule the sweeper every 15 minutes:

```apex
IntegrationSweeper.schedule(); // IntegrationSweeper.unschedule() removes it
```

The sweeper is the source of truth for dispatch. It enqueues every `Queued` request that is due
and that no job owns (retries due more than 10 minutes out, requests `submit()` didn't enqueue,
retries the Finalizer couldn't chain), and every orphan: a request due over 15 minutes ago whose
job and Finalizer both died. A request enqueued twice its attempt cap without finishing is
dead-lettered, so nothing loops forever.

`submit()` runs in your transaction, so it enqueues at most half the free Queueable slots: 25 of 50
in a synchronous transaction, and none in an asynchronous one, which has only one slot. Going over
the limit throws a `LimitException` that can't be caught and rolls back your whole transaction, so
the rest of the slots stay yours. Requests submitted from Queueables, batches and other async code
therefore start when the sweeper next runs, within 15 minutes.

**Replay.** After fixing the cause of a `NeedsAttention` request (or deciding a dead-lettered one
deserves another chance), replay it: with the **Replay** button on the request, from Flow with the
**Replay Integration Requests** action, or from Apex with `IntegrationRequestReplay.replay(ids)`.
It starts over: Queued, due now, attempts reset, and `Replays__c` goes up by one. Each replay
starts a new round of attempts, numbered from 1 again; earlier rounds stay in the history, and a
failure that repeats after a replay counts as the first of its kind. Only `NeedsAttention` and
`DeadLettered` requests are replayed. Replay is a person acting on records, so it respects sharing:
users replay only requests they can see and edit, and the `IntegrationRequestAdmin` permission set
lets them replay any. When nothing could be replayed, the Flow action fails with a message saying
why instead of doing nothing.

**Rebuild & Replay.** When a payload was built from a Salesforce record and the fault was in that
record's data, fix the record, then click **Rebuild & Replay** on the request (or call
`IntegrationRequestReplay.rebuildAndReplay(ids)`). It needs two things:

- the request's `SourceRecordId__c`, set when you submit it (any object; `submit()` rejects a value
  that isn't a record Id);
- a handler that also implements `IntegrationPayloadBuilder`, which builds payloads from those
  records in bulk:

```apex
public Map<Id, String> buildPayloads(Set<Id> sourceRecordIds) {
  Map<Id, String> payloads = new Map<Id, String>();
  for (Opportunity opportunity : [
    SELECT Id, Name, Amount FROM Opportunity WHERE Id IN :sourceRecordIds WITH USER_MODE
  ]) {
    payloads.put(opportunity.Id, orderJson(opportunity));
  }
  return payloads;
}
```

A request is skipped, with the reason shown, never sent with its old payload, when it has no source
record, the record was deleted (the builder returned nothing for it), its handler isn't a builder,
or the builder threw. Automatic retries never rebuild: a retry resends the same message.

**Payload revision.** `PayloadRevision__c` goes up when a replay sends a payload different from
what the latest attempt sent (a rebuild, or a payload edited by hand); retries keep it. Send the
request number and revision as the receiver's idempotency key, such as `IR-000042-r1`: the same
body keeps its key, and a corrected one gets a new key, so the receiver doesn't answer it with its
stored response for the old body.

**Purge.** `IntegrationRequestPurge.schedule()` deletes `Succeeded` requests older than 30 days,
daily at 02:00 (`new IntegrationRequestPurge(days)` for another retention). Failed requests are
never purged automatically: they're the evidence a person needs. A purged request's attempts are
deleted with it.

### Per-integration overrides

A status code or a message can't always tell the right verdict: SAP PI, for example, can report
"material does not exist" as a 500. Rules in the `FailureClassificationRule__mdt` Custom Metadata
type override the built-in verdict for one integration, or for all of them.
`ConfiguredFailureClassifier` is the entry point: rules first, then the built-in classifier for
the failure's kind.

```apex
FailureClassifier classifier = new ConfiguredFailureClassifier(); // loads the rules: one SOQL query
FailureClass verdict = classifier.classify(
  IntegrationFailure.fromResponse('SAP_PI_Orders', response)
);
```

| Field           | Meaning                                                                                                                                                |
| --------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `Integration`   | The integration's name, as passed to `IntegrationFailure`, matched without regard to case. Blank makes a global rule                                   |
| `Failure Kind`  | `HTTP_RESPONSE`, `CALLOUT_EXCEPTION`, `DML_ERRORS` or `APEX_EXCEPTION`                                                                                 |
| `Status Code`   | HTTP status to match; blank matches any. `HTTP_RESPONSE` rules only                                                                                    |
| `Error Message` | Text the failure must contain, ignoring case: the response body, the exception message, or each DML error as `STATUS_CODE: message`. Blank matches any |
| `Verdict`       | `RETRYABLE`, `TERMINAL` or `POISON`                                                                                                                    |
| `Priority`      | Lower runs first                                                                                                                                       |
| `Active`        | Only active rules are used                                                                                                                             |

Example: Integration `SAP_PI_Orders`, Failure Kind `HTTP_RESPONSE`, Status Code `500`, Error
Message `Material does not exist`, Verdict `TERMINAL`. Store the distinctive part of a message,
not a whole response: bodies carry timestamps and IDs.

Rules for the failure's integration are tried before global rules, so a specific rule always beats
a general one; within each group, by priority, then by name. The first match wins. Validation
rules reject an unknown kind or verdict, and a status code on a non-HTTP rule. Rules load with one
SOQL query rather than `getAll()`, because `getAll()` cuts long text fields to 255 characters.

An override can also classify a 2xx response, such as a 200 whose body reports an error. Without
a matching rule, a 2xx still throws `IllegalArgumentException`.

## Installing

Install the unlocked package, v0.3.0, from
[this link](https://login.salesforce.com/packaging/installPackage.apexp?p0=04tNS000000fxVZYAY)
(use `test.salesforce.com` in place of `login.salesforce.com` for a sandbox), or with the CLI:

```sh
sf package install --package 04tNS000000fxVZYAY --target-org <your-org> --wait 15
sf org assign permset --name IntegrationRequestAdmin --target-org <your-org>
```

The package holds `force-app` only; the example handler in `examples/` is not part of it.
[docs/releasing.md](docs/releasing.md) describes how versions are built.

**Upgrading from 0.2.0:** nothing to do. The **Replay** and **Rebuild & Replay** buttons appear on
the Integration Request page layout; to use Rebuild & Replay, set `SourceRecordId__c` when you
submit and implement `IntegrationPayloadBuilder` in the handler.

**Upgrading from 0.1.0:** 0.2.0 removes five fields from `IntegrationRequest__c` in favour of the
attempt history (see the [changelog](CHANGELOG.md)). Move any report, list view or code that uses
them to `IntegrationAttempt__c` before upgrading. The upgrade leaves the old fields in your org,
marked as deprecated, with their data, until you delete them.

Then schedule the background jobs once, from Anonymous Apex:

```apex
IntegrationSweeper.schedule();       // every 15 minutes
IntegrationRequestPurge.schedule();  // daily at 02:00, keeps succeeded requests 30 days
```

The design decisions behind the library are recorded in [docs/adr](docs/adr/README.md), and the
[article](docs/article.md) tells the story of why and how it was built.

## Roadmap

| Stage | Scope                                                                                                                                                         |
| ----- | ------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 0     | Project skeleton and CI; status-code classification. Done.                                                                                                    |
| 1     | A classifier interface; classification of callout exceptions and DML results; per-integration overrides in Custom Metadata. Done.                             |
| 2     | A request ledger (custom object); dispatch through Queueable and Transaction Finalizer; backoff with full jitter; idempotency keys; dead-letter status. Done. |
| 3     | A scheduled sweeper that recovers orphaned requests; an invocable replay action; a purge job. Done.                                                           |
| 4     | The v0.1 unlocked package, an example handler, ADRs and a release runbook. Done: v0.1.0 released.                                                             |
| v0.2  | Circuit breaker, a row-lock retry helper for batch DML, bulkheads, a Nebula Logger adapter. Done; JWT-based CI is a [runbook](docs/ci-jwt.md)                 |

## Prior art

These projects overlap with parts of apex-resilience and are worth knowing:

- [jantaks/salesforce-apex-retry](https://github.com/jantaks/salesforce-apex-retry): scheduled
  Queueable retries backed by a custom object, with basic HTTP status classification.
- [j-fischer/rflib](https://github.com/j-fischer/rflib): a broad framework; retry is one
  Platform-Event-based feature inside it.
- [afawcett/force-brf](https://github.com/afawcett/force-brf): batch retry built on
  `BatchApexErrorEvent`, marked as a work in progress.
- [jongpie/NebulaLogger](https://github.com/jongpie/NebulaLogger): logging, not retry.
  apex-resilience plans to integrate with it rather than compete.

What's different here: failure classification is the core abstraction, covering callouts and DML,
with dead-lettering, idempotency and circuit breaking planned as one tested, documented package.

## Contributing and security

See [CONTRIBUTING.md](CONTRIBUTING.md). Please report vulnerabilities privately, as described in
[SECURITY.md](SECURITY.md).

## Licence

[MIT](LICENSE)
