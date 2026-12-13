# 011. Keep attempt history in a child object, and only scheduling state on the request

- **Status:** Proposed
- **Date:** 2026-12-13

## Context

Through v0.1, `IntegrationRequest__c` held the last failure: `LastVerdict__c`, `LastError__c`,
`LastStatusCode__c`, plus `FailureSignature__c` and `SameFailureCount__c` for the
repeated-identical-failure rule (ADR 009). Each attempt overwrote the one before. Testing in a
Developer Edition org showed the cost: after a replay, or once a payload has been corrected, nobody
can see what was sent before or how the receiver answered. It was also unclear which of the
fields described the current state, a question the Dev Hub test campaign raised (F1).

People who run integrations expect one queue entry per message, with a log entry for every time
it was sent, which is how SAP PI's message monitoring works.

## Options

1. **Keep the `Last*` fields and add a `PreviousPayload__c`.** Cheap, but it keeps only one step of
   history and still mixes state with history.
2. **A child object for attempts, and keep the `Last*` fields as a summary for list views.** Full
   history, but the same facts in two places, and the master still has fields that describe the
   past.
3. **A child object for attempts, and remove the `Last*` fields.** The request holds only what
   scheduling needs; everything about what happened is in the attempts.

## Decision

Option 3. `IntegrationAttempt__c` is master-detail to the request: one row per attempt, written once
and never edited, with the payload it ran with, its outcome, verdict, status code, error and
signature. The request keeps status, counters, when the next attempt is due, the payload to send
next and the dispatch token.

- **Outcome and verdict are picklists, not checkboxes** such as `IsSuccessful__c` or
  `IsPoison__c`. Checkboxes can contradict each other, and a new value would need a new field.
- **Repeated failures are read from the attempts.** The dispatcher loads the signatures of the
  current round's earlier attempts, newest first, and counts how many in a row match this failure.
  A success or a different failure ends the run.
- **Replay starts a new round.** `Replays__c` on the request goes up by one, and attempts carry it
  as `Round__c`, so attempt numbers start at 1 again and old failures don't count towards a new
  run. This replaces resetting `SameFailureCount__c`.
- **List views use formula fields.** A list view can't show a child's fields on its parent, so the
  attempt carries `IsLatest__c` (its round and number match the request's), `RequestStatus__c` and
  `Integration__c`. The triage views list each stuck request's latest attempt.

## Consequences

- Every attempt and payload ever sent stays visible until the request is purged; purge deletes
  attempts with their request.
- One extra insert per attempt, in the same transaction as the outcome, after the handler's
  callout, so the "no callout after DML" rule is unaffected. On a failure, one extra query reads
  the round's earlier signatures (at most `MaxAttempts__c` rows). Inserting a child locks its
  request, which only the job holding the dispatch token is writing (ADR 008).
- Each attempt is a record, and most records count 2 KB of data storage whatever their size. A
  request with five attempts uses six records' worth; small orgs need the purge job.
- The repeated-failure decision depends on attempt rows existing, so the permission set gives no
  edit or delete on attempts, and a dispatch-loop dead-letter writes a row too.
- Removing the five fields is a breaking change for anyone who used them in reports, list views or
  code. An unlocked package upgrade may leave removed fields in the org marked as deprecated rather
  than deleting them, and a deprecated name can't be reused by a later version.
- This is the ledger's own audit trail, with a fixed shape and no logging API; it doesn't make the
  library a logging framework, which stays out of scope (ADR 010).
