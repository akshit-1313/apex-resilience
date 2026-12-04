# 005. Unlocked package, no namespace, specific names

- **Status:** Accepted (2026-12-04)
- **Proposed:** 2026-10-28

## Context

A library people must trust with their integrations should let them read all of its code. Its
classes also have to coexist with whatever a subscriber org already contains.

## Options

1. **Managed package with a namespace.** Names can't collide and code is hidden, but subscribers
   can't read or adapt it, and every public API needs `global`.
2. **Unlocked package without a namespace,** the model Nebula Logger uses. All code is readable and
   `public` is visible to subscriber code, but the subscriber's org is the namespace, so a name
   collision blocks installation.

## Decision

Option 2, MIT licensed, API version 67.0. Every name is specific to this library: two or more words
tied to its job (`HttpFailureClassifier`, `IntegrationRequest__c`, `IntegrationDispatchJob`), never a
bare generic word such as `Logger`, `Util` or `Request`. New API names have no underscores between
words.

## Consequences

- `public` is enough for the API; no `global` is needed.
- The roadmap's `DispatchJob` and `DispatchFinalizer` became `IntegrationDispatchJob` and
  `IntegrationDispatchFinalizer`, because a bare "DispatchJob" is likely to exist already.
- Packaging commands are documented in `docs/releasing.md`.
