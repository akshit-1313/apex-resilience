# 010. Integrate with Nebula Logger optionally, through Callable

- **Status:** Accepted (2026-12-04)
- **Proposed:** 2026-12-03

## Context

People working an integration queue want failures next to the rest of the org's logs, and many
orgs already run Nebula Logger. apex-resilience is the decision layer, not a logging framework, and
must not force a second package on orgs that don't use Nebula.

## Options

1. **A package dependency on Nebula Logger.** Typed calls, but every subscriber must install Nebula
   first.
2. **Our own logging.** Duplicates a mature project and pulls this library outside its scope.
3. **Nebula's documented `Callable` entry point,** found at runtime with `Type.forName`.

## Decision

Option 3. `NebulaLoggerAdapter` looks up `CallableLogger`, first in the managed package's `Nebula`
namespace, then unpackaged, and logs each failed attempt (`newEntry`, then `saveLog`) at WARN when it
will be retried and ERROR when it needs attention or was dead-lettered, linked to the request by
`recordId`.

## Consequences

- No compile-time dependency; without Nebula nothing is logged and nothing fails.
- A logging failure never breaks dispatch: the attempt's outcome is saved first, and a failing
  Nebula call is caught and written to the debug log.
- The adapter depends on Nebula's documented action names and argument keys, which are a public
  contract on Nebula's side.
