# Architecture decision records

Each record explains one structural decision: the context, the options considered, what was
decided, and what follows from it. Records start as **Proposed** and become **Accepted** once the
maintainer has reviewed the reasoning. A decision that changes later gets a new record that
supersedes the old one; old records are never rewritten.

| Record                                                 | Decision                                                       | Status   |
| ------------------------------------------------------ | -------------------------------------------------------------- | -------- |
| [001](001-classification-before-retry.md)              | Classify every failure before deciding to retry                | Proposed |
| [002](002-retry-state-in-a-custom-object.md)           | Keep retry state in a custom object                            | Proposed |
| [003](003-queueable-finalizer-and-sweeper.md)          | Queueable and Finalizer as the fast path, sweeper as the truth | Proposed |
| [004](004-minute-granular-backoff-with-full-jitter.md) | Minute-granular backoff with full jitter                       | Proposed |
| [005](005-unlocked-package-without-namespace.md)       | Unlocked package, no namespace, specific names                 | Proposed |
| [006](006-overrides-in-custom-metadata.md)             | Per-integration overrides in Custom Metadata, loaded by SOQL   | Proposed |
| [007](007-ledger-access-in-system-mode.md)             | Ledger reads and writes in system mode                         | Proposed |
| [008](008-dispatch-tokens-instead-of-locks.md)         | Dispatch tokens instead of row locks                           | Proposed |
| [009](009-repeated-identical-failures.md)              | Repeated identical failures become POISON at the attempt cap   | Proposed |

| [010](010-optional-nebula-logger-through-callable.md) | Integrate with Nebula Logger optionally, through Callable | Proposed |

Template: [000-template.md](000-template.md).
