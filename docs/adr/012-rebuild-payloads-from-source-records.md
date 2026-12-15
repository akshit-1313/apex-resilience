# 012. Rebuild payloads from their source records on replay, through an optional builder interface

- **Status:** Proposed
- **Date:** 2026-12-14

## Context

Many payloads are built from a Salesforce record: an order from an Opportunity, a customer from an
Account. When the receiver rejects one because that record's data was wrong (a 4xx, TERMINAL), the
person fixing it corrects the record, not the JSON. Until now replay could only resend the stored
payload, so they had to edit the payload by hand to match the record, which is slow and easy to get
wrong.

Resending a corrected body also raises an idempotency question. A handler that sends the request
number as the receiver's idempotency key sends the same key with a different body, and a receiver
that honours keys may return its stored answer for the old body.

## Options

1. **A "retrigger" checkbox on the request or attempt** that a trigger acts on. An instruction
   stored as data: a mass update or data load would resend thousands of messages, and it needs a
   trigger on the ledger.
2. **Rebuild automatically when the source record changes.** Sends messages nobody asked for, and
   would need triggers on subscriber objects.
3. **A source record link and an optional builder interface, used only when a person asks**, with
   a payload revision for the receiver's key.

## Decision

Option 3.

- `SourceRecordId__c` on the request: Text(18), because a custom field can't look up more than one
  object. `submit()` rejects a value that isn't a record Id.
- `IntegrationPayloadBuilder`, implemented by the handler class alongside `IntegrationRequestHandler`:
  `Map<Id, String> buildPayloads(Set<Id>)`. It's a separate interface so existing handlers keep
  compiling, and bulk so one call covers every request with that handler.
- Rebuild runs only from **Rebuild & Replay**, never on automatic retries: a retry must resend the
  same message.
- A request that can't be rebuilt (no source record, record deleted, handler not a builder, builder
  threw) is skipped and reported, never sent with its old payload. Builder exceptions are caught
  so one bad builder can't roll back the others.
- The builder runs as the person who clicked, so its sharing and `WITH USER_MODE` queries apply.
- `PayloadRevision__c` goes up when a replay sends a payload that isn't exactly what the latest
  attempt sent, compared with `equals()` because Apex's `==` on strings ignores case. Retries keep
  it. With no attempt history the payload can't be shown to be the same, so it counts as new.
  `IdempotencyKey__c` is unchanged: it stops the org submitting the same event twice, while the
  revision is for the receiver.
- Two buttons on the request, quick actions running small screen flows: **Replay** (current
  payload) and **Rebuild & Replay**. The rebuild Flow action returns a message per request instead
  of throwing, because an exception would roll back the requests that could be rebuilt.

## Consequences

- Fixing data in Salesforce and resending is one click, and the attempt history keeps both the old
  and the rebuilt payload.
- Handlers opt in; one that isn't a builder still works with plain Replay.
- The receiver gets a new key only when the body changes, so handlers that want this must send
  `Name` and `PayloadRevision__c` together; the example handler shows how.
- A builder is subscriber code that runs in the replaying user's transaction: it must not call out
  and should be bulk-safe. A `LimitException` in it can't be caught and rolls back the rebuild.
