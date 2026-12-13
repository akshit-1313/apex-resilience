# 007. Ledger reads and writes in system mode

- **Status:** Accepted (2026-12-04)
- **Proposed:** 2026-12-02

## Context

At API 67, a plain Apex `insert` was refused for fields the running user had no field-level
security on ("Operation failed due to fields being inaccessible"). Dispatch jobs run as the user who
submitted the request, and the ledger's bookkeeping fields (dispatch token, signature, counters) are
internal state no business user needs to see.

## Options

1. **Plain DML and grant users field access.** Every submitting user would need a permission set
   covering internal fields, and a missing grant would break dispatch at runtime.
2. **User mode, explicitly.** Same problem, stated more clearly.
3. **System mode, explicitly:** `AccessLevel.SYSTEM_MODE` on DML and `WITH SYSTEM_MODE` on SOQL.

## Decision

Option 3 for every ledger read and write in the library. The `IntegrationRequestAdmin` permission
set is for the people who work the queue, not a prerequisite for submitting.

## Consequences

- Callers need no access to `IntegrationRequest__c` to submit work.
- Static analysis sees the access mode stated on every query and DML statement.
- Handlers still run as the submitting user, so their own data access follows that user's
  permissions.

## Amendment (2026-12-13): system mode doesn't bypass sharing

Testing v0.1.0 in a Developer Edition org found that `WITH SYSTEM_MODE` and
`AccessLevel.SYSTEM_MODE` skip object and field checks but **not record sharing**, which follows
the class's sharing keyword. `IntegrationRequest__c` is Private, so in a synchronous transaction a
user without the permission set couldn't see another user's request: `submit()` returned a null Id
for an idempotency key that request held, and replay silently skipped it.

Decision: the library's bookkeeping ignores sharing; a person's action respects it.

- Ledger reads and writes in `IntegrationRequests` and `IntegrationDispatcher` go through a private
  inner `without sharing` class. Inner classes don't inherit their outer class's sharing, so the
  outer classes, and the handlers they call, keep their sharing.
- `IntegrationSweeper` and `IntegrationRequestPurge` are `without sharing`: they run as whoever
  scheduled them, must see every request, and run no handler.
- Replay keeps `inherited sharing`: a user replays only requests they can see and edit, and the Flow
  action fails with a reason when nothing could be replayed.

Consequence: "callers need no access" holds for submitting. Working the queue (viewing, editing,
replaying other users' requests) needs the `IntegrationRequestAdmin` permission set. Also observed:
an `inherited sharing` batch or Queueable started as a job already ran without sharing, contrary to
the documented entry-point rule; the explicit keywords keep the library from depending on that.
