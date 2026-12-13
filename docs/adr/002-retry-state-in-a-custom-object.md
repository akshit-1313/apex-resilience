# 002. Keep retry state in a custom object

- **Status:** Accepted (2026-12-04)
- **Proposed:** 2026-10-28

## Context

A retry crosses transactions: Apex has no sleep, so a retry is a new asynchronous job. The state
between attempts (attempt count, next due time, last failure) must survive a job that dies, be
visible to people working the queue, and support "send this exactly once".

## Options

1. **Platform Events.** Publishing survives a rollback, which is ideal for capture. But retention
   is time-limited, events can't be updated in place, and a trigger in an error state drops them.
2. **Big Objects.** Scale well, but have limited query and update support and no standard UI.
3. **A custom object.** Queryable, reportable, updatable in place, supports a unique External ID,
   and works with list views and reports.

## Decision

Option 3: `IntegrationRequest__c`, the request ledger. One record per unit of work, holding its
payload, status, attempts, next due time, last failure and verdict, and an optional idempotency key
(External ID, unique, case-sensitive).

## Consequences

- List views and reports are the operations UI; no custom UI is built.
- Data storage grows with volume, so a purge job deletes old succeeded requests (failed ones are
  kept as evidence).
- Status and verdict are restricted picklists, because admins filter and report on them daily.

## Amendment (2026-12-13)

The last failure and its verdict moved from the request to `IntegrationAttempt__c`, one row per
attempt; the request keeps only scheduling state (ADR 011).
