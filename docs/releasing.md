# Releasing

How a version of apex-resilience becomes an installable unlocked package. Every command here is
run by the maintainer, against the maintainer's Dev Hub. The package has no namespace (see
[ADR 005](adr/005-unlocked-package-without-namespace.md)).

## Before the first release (once)

1. In the Dev Hub, turn on **Setup > Dev Hub > Unlocked Packages and Second-Generation Managed
   Packages**. This can't be turned off again.
2. Create the package. This adds a `packageAliases` entry to `sfdx-project.json`; commit that
   change through a PR.

   ```sh
   sf package create --name apex-resilience --package-type Unlocked \
     --path force-app --no-namespace --target-dev-hub devhub
   ```

Only `force-app` is packaged. `examples/` is a second package directory without a `package` key, so
it is never part of a version.

## Each release

1. **Check `main` is green**, and that `sfdx-project.json` has the version you want:
   `versionNumber` such as `0.1.0.NEXT` and `versionName` such as `v0.1`.

2. **Create a beta version.** `--code-coverage` runs the package's Apex tests and records coverage,
   which promotion requires (at least 75%; the project gates at 90%). Version creation counts
   against the Dev Hub's daily package-version allowance.

   ```sh
   sf package version create --package apex-resilience --installation-key-bypass \
     --code-coverage --wait 30 --target-dev-hub devhub
   ```

   The command prints a subscriber package version Id (`04t...`) and adds an alias such as
   `apex-resilience@0.1.0-1` to `sfdx-project.json`.

3. **Install it in a fresh scratch org and try it.** A beta version installs only in scratch orgs
   and sandboxes.

   ```sh
   sf org create scratch --definition-file config/project-scratch-def.json --alias pkg-check \
     --duration-days 1 --target-dev-hub devhub
   sf package install --package apex-resilience@0.1.0-1 --target-org pkg-check \
     --security-type AdminsOnly --wait 15
   sf org assign permset --name IntegrationRequestAdmin --target-org pkg-check
   ```

   Then run the post-install steps below and submit a request through a test handler.

4. **Promote.** This can't be undone: a promoted version can be installed in production, and its
   version number can't be reused.

   ```sh
   sf package version promote --package apex-resilience@0.1.0-1 --target-dev-hub devhub
   ```

5. **Record it.** In a PR: move the `Unreleased` entries in `CHANGELOG.md` under a heading such as
   `## [0.1.0] - 2026-12-15`, add the install link to the README, and commit the updated
   `sfdx-project.json` aliases. After the merge, create a GitHub release tagged `v0.1.0` on `main`
   with the changelog section and the install URL:
   `https://login.salesforce.com/packaging/installPackage.apexp?p0=04t...`

6. **Bump the version** in `sfdx-project.json` (for example `0.2.0.NEXT`, `v0.2`) in the next PR.

## After installing (subscriber steps)

1. Assign the **Integration Request Admin** permission set to the people who work the queue.
2. Schedule the background jobs once, from Anonymous Apex:

   ```apex
   IntegrationSweeper.schedule();       // every 15 minutes
   IntegrationRequestPurge.schedule();  // daily at 02:00, keeps 30 days
   ```

3. Create the Named Credentials your handlers call, write the handlers
   (`IntegrationRequestHandler`), and add `FailureClassificationRule__mdt` records for the failures
   your integrations need to treat differently.
