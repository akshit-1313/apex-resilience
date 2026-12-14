# Architecture decision records

Each record explains one structural decision: the context, the options considered, what was
decided, and what follows from it. Records start as **Proposed** and become **Accepted** once the
maintainer has reviewed the reasoning. A decision that changes later gets a new record that
supersedes the old one; old records are never rewritten.

| Record                                                 | Decision                                                       | Status   |
| ------------------------------------------------------ | -------------------------------------------------------------- | -------- |
| [001](001-classification-before-retry.md)              | Classify every failure before deciding to retry                | Accepted |
| [002](002-retry-state-in-a-custom-object.md)           | Keep retry state in a custom object                            | Accepted |
| [003](003-queueable-finalizer-and-sweeper.md)          | Queueable and Finalizer as the fast path, sweeper as the truth | Accepted |
| [004](004-minute-granular-backoff-with-full-jitter.md) | Minute-granular backoff with full jitter                       | Accepted |
| [005](005-unlocked-package-without-namespace.md)       | Unlocked package, no namespace, specific names                 | Accepted |
| [006](006-overrides-in-custom-metadata.md)             | Per-integration overrides in Custom Metadata, loaded by SOQL   | Accepted |
| [007](007-ledger-access-in-system-mode.md)             | Ledger reads and writes in system mode                         | Accepted |
| [008](008-dispatch-tokens-instead-of-locks.md)         | Dispatch tokens instead of row locks                           | Accepted |
| [009](009-repeated-identical-failures.md)              | Repeated identical failures become POISON at the attempt cap   | Accepted |
| [010](010-optional-nebula-logger-through-callable.md)  | Integrate with Nebula Logger optionally, through Callable      | Accepted |
| [011](011-attempt-history-in-a-child-object.md)        | Keep attempt history in a child object                         | Proposed |
| [012](012-rebuild-payloads-from-source-records.md)     | Rebuild payloads from source records on replay                 | Proposed |

Template: [000-template.md](000-template.md).
