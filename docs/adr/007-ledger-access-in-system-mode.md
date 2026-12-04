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
