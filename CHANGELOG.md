# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Changed

- The next package version is 0.4.0 (`sfdx-project.json`).

## [0.3.0] - 2026-12-16

The third released unlocked package version (`04tNS000000fxVZYAY`). Upgrading from 0.2.0 needs no
steps.

### Added

- Rebuild & Replay: `SourceRecordId__c` on the request and the optional `IntegrationPayloadBuilder`
  interface for handlers. `IntegrationRequestReplay.rebuildAndReplay` builds fresh payloads from
  the source records and replays the requests; one that can't be rebuilt (no source record, record
  deleted, handler not a builder, builder error) is skipped with the reason, never sent with its
  old payload. ADR 012.
- `PayloadRevision__c` on the request and its attempts: it goes up when a replay sends a payload
  different from what the latest attempt sent, so a handler can give the receiver a new
  idempotency key for a corrected body.
- **Replay** and **Rebuild & Replay** buttons on the request page (quick actions running the screen
  flows `IntegrationRequestReplayScreen` and `IntegrationRequestRebuildScreen`), and the Flow action
  **Rebuild and Replay Integration Requests** (`IntegrationRequestRebuild`), which reports what
  happened to each request.

### Changed

- `submit()` rejects a `SourceRecordId__c` that isn't a record Id.
- The example handler sends the request number and payload revision as its Idempotency-Key, and
  rebuilds orders from their Opportunities.

## [0.2.0] - 2026-12-14

The second released unlocked package version (`04tNS000000ey5VYAQ`). Upgrading from 0.1.0: see
**Removed**.

### Added

- Attempt history: `IntegrationAttempt__c`, master-detail to the request, with one row per attempt
  that is never edited: the payload it ran with, its outcome, verdict, status code, error and
  failure signature (ADR 011). It has a tab, a page layout, an **Attempts** related list on the
  request (newest first) and list views of each stuck request's latest attempt. The
  `IntegrationRequestAdmin` permission set reads attempts and can't edit or delete them.
- `Replays__c` on the request: each replay starts a new round of attempts, numbered from 1 again.

### Changed

- CI logs in to the Dev Hub with the JWT bearer flow and an External Client App, in place of a
  stored SFDX auth URL (`docs/ci-jwt.md`).
- The handler contract says to do DML last: DML before a failure is committed and repeated on
  retry, and no savepoint is possible before a callout.
- The circuit's State field has help text: a circuit with no traffic still says Open after its
  cooldown, while its next attempt runs as a trial.
- Whether a failure repeats (ADR 009) is read from the current round's attempt rows.
- A request dead-lettered for a dispatch loop records that as one more attempt, with the reason.
- `NebulaLoggerAdapter.logFailedAttempt` takes the attempt row in place of the request fields the
  dispatcher wrote.

### Removed

- The request's `LastVerdict__c`, `LastError__c`, `LastStatusCode__c`, `FailureSignature__c` and
  `SameFailureCount__c` fields: the attempt rows hold that information. Before upgrading, move any
  report, list view or code that uses them to `IntegrationAttempt__c`. The upgrade leaves the
  fields in your org, marked as deprecated, with their data; delete them once you no longer need it.

### Fixed

- A job that hit a CPU or heap limit was parked as TERMINAL instead of being retried once: the
  Finalizer receives the `LimitException` wrapped in a `System.AsyncException`, and
  `IntegrationFailure.fromException` now unwraps it.
- `submit()` returned a null Id when the idempotency key belonged to a request the user couldn't
  see: system mode doesn't bypass record sharing. The library's ledger bookkeeping now ignores
  sharing (ADR 007 amendment), and the sweeper and purge see every request whoever scheduled them.
- The **Replay Integration Requests** Flow action did nothing, silently, when none of the requests
  could be replayed (wrong status, or no access to them); it now fails with the reason.
- `submit()` took every free Queueable slot, so a caller's own `System.enqueueJob` afterwards threw
  an uncatchable `LimitException` and rolled back the whole transaction, submitted requests
  included. `submit()` and replay now take at most half the free slots (25 of 50, none of 1);
  requests submitted from asynchronous code start when the sweeper next runs.
- Replay cleared `FailureSignature__c` but kept the other last-failure fields. It now keeps them
  all as history (the same-failure count still restarts), and the fields' descriptions say so.
- A request dead-lettered for a dispatch loop had no verdict; it is now POISON.
- A request with a blank `Handler__c` was rejected as "Handler null was not found"; the message is
  now `Every request needs a Handler__c.`
- `IntegrationSweeper.schedule()` threw when the sweeper was already scheduled; it now keeps the
  existing jobs and adds only missing ones.

## [0.1.0] - 2026-12-05

The first released unlocked package version (`04tNS000000dvfxYAA`).

### Added

- Project scaffolding: Salesforce DX project (API 67.0, no namespace), Prettier with the Apex
  plugin, and Husky with lint-staged.
- MIT licence.
- Community files: pull request template, issue forms, this changelog and a security policy.
- CI: a static-analysis job (Prettier and Salesforce Code Analyzer) on every pull request and
  push to `main`.
- `FailureClass` and `HttpFailureClassifier`: classifies a failed callout's HTTP status code as
  RETRYABLE, TERMINAL or POISON.
- CI: a scratch-org job that deploys to a fresh scratch org, runs the Apex tests and requires 90%
  org-wide coverage. Both CI jobs run on a pinned `ubuntu-24.04` runner.
- README (status, verdicts, current classifier rules, roadmap and prior art) and contributing
  guidelines, including how pull requests from forks are tested.
- Dependabot: weekly grouped updates for GitHub Actions and npm, with a 7-day cooldown on new
  releases.
- `FailureClassifier`, the interface every classifier implements, and `IntegrationFailure`, an
  immutable snapshot of one failed attempt (HTTP response, callout exception or DML errors).
  `HttpFailureClassifier` implements the interface.
- `CalloutFailureClassifier`: classifies a callout that got no response by its exception message.
  Configuration and code problems are TERMINAL; everything else is RETRYABLE.
- `DmlFailureClassifier`: classifies a record's DML errors by status code. Row locks are
  RETRYABLE, bad record data is POISON, everything else is TERMINAL; with several errors, the most
  severe wins.
- SOAP fault detection in `HttpFailureClassifier`: on a 400 or 500, a SOAP 1.1 or 1.2 fault's
  standard code decides first (Client/Sender POISON; VersionMismatch, MustUnderstand and
  DataEncodingUnknown TERMINAL); Server/Receiver faults fall through to the status rules.
- Per-integration overrides: the `FailureClassificationRule__mdt` Custom Metadata type (with
  validation rules and a page layout) and `ConfiguredFailureClassifier`, which tries matching
  rules before the built-in classifier for the failure's kind.
- A fourth failure kind, `APEX_EXCEPTION` (`IntegrationFailure.fromException`), classified by
  `ApexExceptionClassifier`: a `LimitException` is RETRYABLE, anything else TERMINAL. Every
  failure now has `text()` and a `signature()` that ignores numbers.
- The request ledger: the `IntegrationRequest__c` object (status, attempts, next attempt, last
  failure, idempotency key), with a page layout, list views, a tab and the
  `IntegrationRequestAdmin` permission set.
- `IntegrationBackoff`: exponential backoff with full jitter in whole minutes (ceiling 2^(n-1),
  capped at 60).
- `IntegrationRequestHandler` (the work behind a request) and `IntegrationDispatcher`, which runs
  one attempt and records its outcome: Succeeded, Queued for a retry, NeedsAttention (TERMINAL) or
  DeadLettered. A request that fails identically until its attempts run out is recorded as POISON;
  a repeated `LimitException` is dead-lettered after one retry.
  `IntegrationFailure.fromDmlException` keeps a thrown DML error's status codes.
- `IntegrationRequests.submit()` with idempotency keys, and dispatch through `IntegrationDispatchJob`
  (a Queueable per request) and `IntegrationDispatchFinalizer`, which records a job that died and
  enqueues retries due within 10 minutes. A dispatch token guarantees one job per attempt.
- `IntegrationSweeper`: a scheduled batch (every 15 minutes) that dispatches due requests no job
  owns and recovers orphans whose job and Finalizer both died.
- `IntegrationRequestReplay` (an invocable action for Flow) to send NeedsAttention and DeadLettered
  requests again, and `IntegrationRequestPurge` to delete old Succeeded requests on a schedule.
- An example handler and override rule in `examples/` (not packaged), deployed and tested by CI.
- Architecture decision records 001 to 009 in `docs/adr/`, status Proposed.
- `docs/releasing.md`: the packaging runbook (create, version, install, promote) and subscriber
  setup steps; README install section.
- `IntegrationPolicy__mdt` and `IntegrationPolicies`: per-integration attempt cap, bulkhead and
  circuit-breaker settings; `submit()` uses the policy's attempt cap.
- Circuit breaker: `IntegrationCircuitBreaker` and `IntegrationCircuit__c`. Consecutive RETRYABLE
  endpoint failures open an integration's circuit; its requests wait out the cooldown without using
  attempts.
- Bulkheads: `dispatch()` respects `IntegrationPolicy__mdt.MaxConcurrent__c`, so one integration
  can't take the org's whole async allowance.
- `IntegrationDmlRetry`: partial DML for batch jobs that queues only RETRYABLE rows (row locks) on
  the ledger for a later retry, and returns every other failure to the caller.
- `NebulaLoggerAdapter`: failed attempts are logged to Nebula Logger when it's installed, through its
  `Callable` interface, with no package dependency. ADR 010.
- `docs/ci-jwt.md`: a runbook for moving CI's Dev Hub login to the JWT bearer flow with an External
  Client App.
- ADRs 001 to 010 accepted, and `docs/article.md`, the story of why and how the library was built.

[Unreleased]: https://github.com/akshit-1313/apex-resilience/compare/v0.3.0...HEAD
[0.3.0]: https://github.com/akshit-1313/apex-resilience/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/akshit-1313/apex-resilience/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/akshit-1313/apex-resilience/releases/tag/v0.1.0
