# AGENTS.md

Guidance for coding agents running or changing this repo. Read README.md first.

## What running this touches

- **`probe.sh`** only makes requests: client-credentials token requests to the IdP and MCP JSON-RPC calls through the gateway. It creates nothing. It writes request and response files to `$OUT` (default `/tmp/mcp-jwt-out`, mode 700).
- **Reproducing the findings** means changing an MCP integration's `configurations` in SCM (`airs-cli aigateway mcp integrations update`). That changes the server for everyone using it in every workspace it's granted to. Use an integration created for the test (name it `*-test-*`), not a shared one.
- **IdP:** the test clients and users need to exist (client credentials, a `groups` claim for the group cases). Create them in a realm you own.
- **Gateway:** the signed `jwt_header` case needs `JWT_PRIVATE_KEY` in the hybrid gateway's environment. That redeploys a shared data plane: get the operator's go-ahead first and remove it afterwards.

## Rules

- **Secrets.**
  - Never print, log or commit tokens, client secrets, gateway keys or the upstream's static header value.
  - Pass client secrets through the environment from a 0600 file, not on the command line.
  - `integrations get` returns `introspectClientSecret` and static headers in clear text. Select known-safe fields (`jq '.configurations | del(.headers) | .jwt_validation | del(.introspectClientSecret)'`, or `jq 'keys'` first).
  - Response bodies in `$OUT` can hold forwarded tokens (see `probe.sh`). Don't commit or share them.
- **Tenant data stays out of git.** Don't add tenant IDs, workspace or integration UUIDs, gateway or IdP URLs, real IPs or customer names to tracked files; use placeholders (`<gateway>`, `<realm-url>`).
- **Only touch what you created.** Never change or delete integrations, IdP clients or users you didn't create.
- **Wait for delivery.** A configuration change takes up to about 75 seconds to reach the gateway. Poll with a case whose result changes before reporting a result.
- **Report what you observe.** A result counts only if a response shows it. If a claim comes from docs or code reading rather than a run, say so.

## Cleanup (always finish with this)

1. Restore or delete the test integration's configuration. Remove an introspection client secret from SCM as soon as the case is done.
2. Remove `JWT_PRIVATE_KEY` from the gateway if you set it.
3. Delete the IdP test clients and users you created, and `$OUT`.

## Changing the code

- `probe.sh` is bash with `set -euo pipefail`, needing only `curl` and `jq`. Keep it that way.
- Add a case in `case_hdrs` and, if it should run by default, in `ALL`. Never write a raw token to a file.
