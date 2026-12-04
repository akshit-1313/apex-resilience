# 006. Per-integration overrides in Custom Metadata, loaded by SOQL

- **Status:** Accepted (2026-12-04)
- **Proposed:** 2026-11-01

## Context

A status code can't always tell the right verdict. SAP PI, for example, reports "material does not
exist" as a 500, which the status rules call RETRYABLE. Each org needs to say "for this integration,
a failure that looks like this gets that verdict", without code. A spike also showed that
`getAll()` and `getInstance()` silently cut Long Text Area values to 255 characters.

## Options

1. **A custom object of rules.** Editable at runtime, but its records are data: they don't deploy
   with the code or live in version control.
2. **Custom Metadata, read with `getAll()`.** Free of SOQL limits, but a cut match text would match
   more failures than its author meant.
3. **Custom Metadata, read with one SOQL query.** Rules ship and deploy as metadata; the query
   counts once against the 100-query limit because it selects a Long Text Area field.

## Decision

Option 3: `FailureClassificationRule__mdt`, with integration, kind, status code, match text
("contains", ignoring case), verdict, priority and an active flag. Integration rules are tried before
global rules, then by priority, then by name; the first match wins, and the built-in classifier
decides otherwise. Kind and verdict are Text guarded by validation rules.

## Consequences

- `ConfiguredFailureClassifier` is the entry point and costs one SOQL query when created.
- Matching is "contains", not regex: predictable CPU on large bodies, and easy for admins to write.
- A unit test checks every deployed rule's kind and verdict.
