# CI authentication with JWT and an External Client App

CI logs in to the Dev Hub with an SFDX auth URL stored as the `SFDX_AUTH_URL` secret. That works,
but the URL holds a refresh token for a user session. The JWT bearer flow is the sturdier option:
CI proves its identity with a private key and gets a short-lived session, and nothing long-lived
that could be replayed is stored. Since Spring '26 new Connected Apps are blocked by default, so
the app is an **External Client App**.

This is a runbook for the maintainer: it needs a certificate and an app created in the Dev Hub.
Setup labels below are as of Winter '27; if a screen differs, follow its own wording.

## 1. Create a key and certificate (local, once)

```sh
openssl req -x509 -sha256 -nodes -days 730 -newkey rsa:2048 \
  -keyout server.key -out server.crt -subj "/CN=apex-resilience-ci"
```

Keep `server.key` private; never commit it. `server.crt` is uploaded to the app.

## 2. Create the External Client App in the Dev Hub

1. **Setup > External Client App Manager > New External Client App.** Name it
   `apex-resilience CI`, distribution state Local.
2. **Enable OAuth.** Callback URL `http://localhost:1717/OauthRedirect`. Scopes: _Manage user data
   via APIs (api)_ and _Perform requests at any time (refresh_token, offline_access)_.
3. **Flow enablement:** turn on _JWT Bearer Flow_ and upload `server.crt`.
4. **Policies:** Permitted Users _Admin approved users are pre-authorized_, then add the profile or
   permission set of the Dev Hub user CI logs in as.
5. Copy the app's **Consumer Key**.

## 3. Add the GitHub secrets

In the repository's **Settings > Secrets and variables > Actions**:

| Secret               | Value                                          |
| -------------------- | ---------------------------------------------- |
| `SF_JWT_KEY`         | The full contents of `server.key`              |
| `SF_CLIENT_ID`       | The Consumer Key                               |
| `SF_DEVHUB_USERNAME` | The username of the Dev Hub user CI logs in as |

## 4. Change the login step in `.github/workflows/ci.yml`

Replace the `sf org login sfdx-url` step's command with:

```yaml
- name: Log in to the Dev Hub
  env:
    SF_JWT_KEY: ${{ secrets.SF_JWT_KEY }}
    SF_CLIENT_ID: ${{ secrets.SF_CLIENT_ID }}
    SF_DEVHUB_USERNAME: ${{ secrets.SF_DEVHUB_USERNAME }}
  run: |
    key_file="$RUNNER_TEMP/server.key"
    trap 'rm -f "$key_file"' EXIT
    (umask 077 && printf '%s\n' "$SF_JWT_KEY" > "$key_file")
    sf org login jwt --client-id "$SF_CLIENT_ID" --jwt-key-file "$key_file" \
      --username "$SF_DEVHUB_USERNAME" --alias devhub --set-default-dev-hub --json \
      | jq -r 'if .status == 0 then "Logged in to the Dev Hub." else .message end'
```

The key is written to the runner's temp directory, readable only by its owner, just for the login.
The `trap` removes it when the step exits, even when the login fails: the job runs bash with `-e`,
so a plain `rm` after the login would be skipped on failure. `--json` with `jq` keeps tokens out of
the log.

The `scratch-org-tests` job also needs two environment variables. Scratch-org signup copies the
Dev Hub session's app into the new org, and it can't copy an External Client App, so
`sf org create scratch` fails with error C-1016 (_"We encountered a problem while attempting to
configure and approve the Connected App for your org"_). Since sf 2.147.7 these make signup use
`PlatformCLI`, Salesforce's built-in CLI app, which every org has:

```yaml
env:
  SF_SCRATCH_SIGNUP_CONNECTED_APP: PlatformCLI
  SF_SCRATCH_SIGNUP_CALLBACK_URL: http://localhost:1717/OauthRedirect
```

The scratch org was signed in through `PlatformCLI` with the auth URL too, so nothing changes for
it; only the Dev Hub login moves to JWT. See
[forcedotcom/cli#3515](https://github.com/forcedotcom/cli/issues/3515). The variables become
no-ops once the platform can copy External Client Apps.

## 5. Verify, then retire the old secret

Open a PR that only changes this step and confirm the `scratch-org-tests` job logs in and passes.
After it merges, delete the `SFDX_AUTH_URL` secret, and revoke the session it came from in the Dev
Hub (**Setup > Connected Apps OAuth Usage**, or the user's **OAuth Connected Apps** list).

## Rotating the key

Before the certificate expires (730 days above), create a new key pair, upload the new
certificate to the app, update `SF_JWT_KEY`, and confirm a run passes before removing the old
certificate.
