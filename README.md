# aigw-mcp-jwt-validation

An MCP integration in the AIRS AI Gateway can check a user's JWT per server: a `jwt_validation` block (JWKS or token introspection, required claims, claim values) in the integration's `configurations`, set through SCM. It can also pass the user's identity to the upstream (`user_identity_forwarding`). On the hybrid gateway (2.27.0, unified mode, tested 2026-10-14 with Keycloak) this works as configured. It is not the same check as the gateway's own authentication, and it differs from the Portkey docs in three places: introspection posts form-encoded, `jwt_header` is unsigned unless the gateway has a signing key, and the signed token has no audience.

> **Disclaimer:** Personal test notes. Not an official Palo Alto Networks or Portkey statement, and no support. Behavior may change in later releases.

## How to recognize it

- `initialize` on an MCP server fails with HTTP 401 and a JSON body such as `{"error":"unauthorized","error_description":"Invalid claims: groups"}`, `Missing Authorization header` or `Token is not active`. That is the server's `jwt_validation`, not gateway authentication: a gateway auth failure reads `The access token is invalid or has expired` or `JWT verification failed`.
- The client authenticates to the gateway with its IdP JWT in `x-portkey-api-key`, and a server still answers `Missing Authorization header`: by default `jwt_validation` reads `Authorization`, a different header.
- With introspection configured, every token is rejected (`Token is not active`) while the IdP logs that the introspecting client is not in the token's audience.
- The upstream expects a signed `X-User-JWT` and gets plain JSON.

## Workaround

Nothing is broken; configure around the differences:

- **One header for both checks:** set `jwt_validation.headerKey: "x-portkey-api-key"`, so the JWT the client authenticates with is the one the server checks. Otherwise a client can authenticate as one identity and pass another in `Authorization` (both are accepted). With that headerKey, the server accepts JWTs only: a service key fails `Invalid JWT format`.
- **Audience:** gateway authentication doesn't check `aud`. To restrict a server to tokens meant for it, add `claimValues.aud {values: <audience>, matchType: contains}`.
- **Introspection:** the introspecting client must be in the token's audience (Keycloak), and the endpoint must accept form-encoded requests. A revoked token stays valid for up to `introspectCacheMaxAge` seconds.
- **Signed identity for the upstream:** `jwt_header` is signed only when the gateway has `JWT_PRIVATE_KEY` (PKCS#8 PEM) in its environment, a gateway-wide setting. The upstream then verifies it against `<gateway>/.well-known/jwks.json`. The token has no `aud`, server or workspace claim, so a token issued for one server is accepted by any upstream that trusts the same gateway, within its 5 minutes. Where the upstream needs to authorize per user itself, forward the user's own token with `method: bearer` and let the upstream check its audience and claims.
- **Rotating `JWT_PRIVATE_KEY`:** the gateway reads it at startup only, so a new key needs a pod restart. If the key reaches the pod from a synced Secret (External Secrets, CSI), make sure the sync has happened *before* the restart, and that something actually triggers the restart (unchanged Helm values don't). The JWKS switches to the new key with no overlap, and its `kid` is the key's RFC 7638 thumbprint, so upstreams must re-fetch the JWKS on an unknown `kid`; headers signed with the old key (at most 300 s old) stop verifying once an upstream has the new JWKS.

Example `configurations` (Keycloak realm `<realm-url>`; the static header is the upstream's own credential):

```json
{
  "headers": {"x-mcp-token": "<upstream token>"},
  "jwt_validation": {
    "jwksUri": "<realm-url>/protocol/openid-connect/certs",
    "algorithms": ["RS256"],
    "headerKey": "x-portkey-api-key",
    "requiredClaims": ["sub"],
    "claimValues": {
      "iss": {"values": "<realm-url>", "matchType": "exact"},
      "groups": {"values": ["eng-l1"], "matchType": "contains"}
    }
  },
  "user_identity_forwarding": {"method": "claims_header", "include_claims": ["sub", "azp", "groups"]}
}
```

Set it with `airs-cli gateway mcp integrations update <integration id> --file <file>` (body `{"configurations": {...}}`). Changes reach the hybrid gateway in about 35 to 75 seconds.

## Choosing the gateway credential

Which JWT or key goes in `x-portkey-api-key` matters once `jwt_validation` checks a different header. The tested behavior is under Findings, in "Gateway credential plus the end user's JWT" and "Which fields name the end user" (2026-12-19, gateway 2.37.0).

- **Configure `jwt_validation` whenever the upstream or your audit needs to know the user** (behind a gateway OAuth login without it, different users even got the identical forwarded `X-User-JWT`, because the gateway reuses a signed one for the same claim values; tested 2026-12-20, gateway 2.37.0): on 2.37.0, whether the gateway credential is a key, a JWT or the token from a gateway OAuth login at your IdP, `jwt_validation` is what puts the user's claims into the forwarded identity and the user into the request log (see Findings: without it, a gateway OAuth login forwarded and logged no user).
- **Recommended:** the app or agent authenticates with its own gateway credential (a workspace service key, or an agent's JWT from a client-credentials grant). The end user's JWT goes in `Authorization`, and the integration's `jwt_validation` checks it (issuer and JWKS, `aud`, `groups` as needed). Identity forwarding then gives the upstream the verified end user.
- **Pin the end user's JWT to your agent:** in the integration's `jwt_validation`, set `claimValues` for `azp` (`matchType: exact`, the client your agent uses to sign users in) and for `aud` (`matchType: contains`; `aud` is often an array, and `exact` then fails because it requires a single value). A JWT for the same user obtained through another client is rejected with 401 (`Invalid claims: azp`). The pins only accept or reject; they don't change what's forwarded, and they apply to the JWT `jwt_validation` checks, not to the gateway credential.
- **What the upstream gets:** one gateway-signed `X-User-JWT` (RS256, `iss: portkey-mcp-gateway`, verifiable at `<gateway>/.well-known/jwks.json`) that names both parties: the user in `sub`, `email`, `preferred_username` and `groups` (from the user's JWT), the agent's sign-in client in `azp` (also from the user's JWT, and enforced by the pin above), and, with an agent's JWT as the gateway credential, the agent in `user_id` and `username` (from the gateway's record of that credential), plus `workspace_id`. Neither the user's JWT nor the agent's JWT reaches the upstream. It is the closest the gateway comes to on-behalf-of without a token exchange: subject and actor in one verifiable assertion, but in field names that don't say so and without an `act` claim, and the gateway's own request log shows only the user.
- **Where the gateway credential lives:** this pattern suits hosted agents, where the gateway credential stays in a backend or comes from workload identity and only the user's JWT comes from the user. On a user's own machine (a coding agent, for example), a key or agent secret there is held by the user too, so it identifies the tool rather than an independent workload; a single user token (the user's IdP JWT as the gateway credential, or the MCP OAuth login) is the simpler choice. The client needs a way to send two headers. Claude Code's MCP `headersHelper` can run an authorization code + PKCE login for the user's JWT and print both headers; the helper's IdP client is then the `azp` of the user's JWT (tested with Claude Code 2.1.353, see Findings).
- **Avoid:** another user's JWT as the gateway credential while `jwt_validation` checks a different user's JWT. The forwarded `X-User-JWT` then names two people: the IdP claims (`sub`, `email`, `groups`) belong to one, `user_id` and `username` to the other. No use case calls for it.
- **In the upstream:** take the end user from the claims of the JWT `jwt_validation` checked (`sub`, `email`), not from `user_id` or `username`, which describe the gateway credential's record.
- **Audit:** the gateway's request log shows the end user, not the app or agent behind the gateway credential. To know which app or agent acted, log it yourself, or read `user_id` and `username` in the forwarded `X-User-JWT` when the gateway credential is an agent JWT.

## Setup used

- Hybrid gateway 2.27.0, Helm chart airs-gw-1.2.0, `SERVER_MODE=unified`; gateway authentication by the organisation's JWKS (the same Keycloak realm), so a client can use its IdP JWT as `x-portkey-api-key`.
- Keycloak 26.7.5, client-credentials tokens: two clients with different `azp`, and test clients with a `groups` claim.
- Upstream: an MCP server whose `whoami` tool returns the request headers it received (the probe server in article `aigw-webhook-guardrail`, `mcp/server.py`).
- Driver: [`probe.sh`](probe.sh), one fresh MCP session per case (initialize, notifications/initialized, tools/call `whoami`). The integration's configuration was replaced between runs.

## Findings

Tested 2026-10-14 against hybrid gateway 2.27.0 (chart airs-gw-1.2.0, unified mode) with Keycloak 26.7.5. Not tested on SaaS.

### Storage and delivery

- SCM stores `jwt_validation` and `user_identity_forwarding` as sent. `integrations get` returns them, including `introspectClientSecret` in clear text.
- A change reaches the gateway in about 35 to 75 seconds, without a re-save of anything else.

### Validation

| Case | Result |
|---|---|
| No JWT | 401 `Missing Authorization header` |
| Not a JWT | 401 `Invalid JWT format: Invalid JWT` |
| Tampered signature | 401 `signature verification failed` |
| Valid, with or without `Bearer ` | 200 |
| `claimValues.azp exact`, other client's token | 401 `Invalid claims: azp` |
| `claimValues.groups contains eng-l1`, user without the group / without a `groups` claim | 401 `Invalid claims: groups` / `Invalid claims: groups (missing)` |
| Same, user in `eng-l10` | 401: `contains` is array membership, not a substring match |
| `headerKey: x-idp-token`, token in `Authorization` | 401 `Missing x-idp-token header` |
| `maxTokenAge: 10`, token 20 s old | 401 `"iat" claim timestamp check failed (too far in the past)` |
| `claimValues.aud contains <aud>`, token without `aud` | 401 `Invalid claims: aud (missing)` |

- Failures come on `initialize`, so the client never gets a session.
- Gateway authentication runs first: without a gateway credential the call fails there, whatever the JWT.

### Gateway authentication vs `jwt_validation`

- They are separate checks on separate headers. With the IdP JWT only in `x-portkey-api-key`, gateway auth passes and `jwt_validation` fails `Missing Authorization header`.
- With different tokens in the two headers (identity B as the gateway key, A in `Authorization`), the call succeeds and the upstream gets A's claims.
- `headerKey: x-portkey-api-key` makes one JWT serve both checks.
- The gateway credential JWT must be in `x-portkey-api-key`: the same JWT only as `Authorization: Bearer` got 401 "The access token is invalid or has expired" before `jwt_validation` ran, on integrations with and without it (2.37.0, 2026-12-20, organization-level JWT settings). A per-gateway JWT override on the gateway's deployment (`deployment_config.jwks_url`) doesn't change that: it changes which keys the gateway's JWT check trusts, not which header it reads (2.37.0, 2026-12-21).
- By default, a user's JWT as the gateway credential needs a Portkey user who is a member of the resolved workspace: a user not synced to the organization got 403 "User is not a member of the resolved workspace …" (code 033) (2.37.0, 2026-12-20). With `JWT_JIT_USER_ACCESS=ON` in the gateway's environment, that user's JWT was admitted into the workspace named by its `portkey_workspace` claim as an anonymous identity (`user_id` empty, `username` the local part of the email); `jwt_validation` claim gates still applied, and with `jwt_validation` the user's IdP claims were merged into the forwarded identity, but Portkey access policies were not evaluated for that user (2.37.0, 2026-12-21). Agents' client-credentials JWTs work as gateway credentials (tested 2026-12-19 and 2026-12-20).
- Gateway authentication doesn't check `aud`.
- When a JWT is the gateway credential, the keys it is checked against are the org's JWT settings, or, on a hybrid gateway whose deployment registration sets `jwks` / `jwks_url` (newer releases, seen 2026-12-17 on 2.36.0, not tested by this article), that registration's instead. `jwt_validation` is unaffected: it uses the integration's own settings.

### Identity forwarding

| `method` | Upstream receives |
|---|---|
| `claims_header` | `X-User-Claims`: JSON of the `include_claims` present for the caller (missing ones silently left out) |
| `jwt_header`, no `JWT_PRIVATE_KEY` | `X-User-JWT`: unsigned JSON of the claims, not a JWT |
| `jwt_header`, gateway env `JWT_PRIVATE_KEY` set | `X-User-JWT`: RS256 JWT, `iss: portkey-mcp-gateway`, `exp` = `iat` + 300 s by default (`jwt_expiry_seconds`, see below), only the `include_claims`; no `aud`, server or workspace claim. Public keys at `<gateway>/.well-known/jwks.json` (unauthenticated, 503 when no key is set) |
| `bearer`, no `header_name` | `Authorization: Bearer <the caller's IdP token>` (RFC 6750 form). On an `oauth_auto` (2c) integration this overwrites the upstream token 2c sets: behind a gateway OAuth login the upstream got the client's gateway token and the call failed (500, 2.37.0, 2026-12-20); set `header_name` there |
| `bearer`, `header_name: x-fwd-token` | the caller's IdP token in `x-fwd-token`, without a `Bearer ` prefix; no `Authorization` |

Tested 2026-12-19 against gateway 2.37.0 (hybrid), one integration per setting. Three JWTs are involved, named this way below: the **caller's JWT** (issued by the IdP, sent by the client as the gateway credential in `x-portkey-api-key`), the JWT **`jwt_validation` checks** (read from its `headerKey`; in these tests the same caller's JWT, `headerKey: x-portkey-api-key`), and the **forwarded `X-User-JWT`** (a new JWT the gateway signs for the upstream).

- **Where the forwarded claims come from:** a record the gateway builds when it authenticates the caller, not a copy of the caller's JWT. The caller's JWT claims are inputs to that record (to identify the user, workspace and organization), but only the record's fields can be forwarded: the forwarded `sub` is the gateway's id for the credential, not the caller's JWT `sub`, and caller's JWT claims such as `email` or `groups` aren't forwarded. The exception is an integration with `jwt_validation`: when the JWT it checks is valid, that JWT's claims are merged into the record, its value wins where both have a claim (the forwarded `sub` became the caller's JWT `sub`), and record fields it lacks stay. Which fields exist depends on how the caller authenticated. Without `include_claims`, the forwarded `X-User-JWT` carried the default set as far as the record had it: `sub`, `username`, `user_id`, `workspace_id`, `organisation_id`, `scope`, plus `iss`, `iat`, `exp`. On 2.29.0, `claims_header` forwarded the caller's JWT claims on this path.
- **Behind a gateway OAuth login at your IdP** (the client sends the IdP's access token as `Authorization: Bearer` after the integration's `external_auth_config` login): without `jwt_validation`, `jwt_header` and `claims_header` forwarded no user (`username: "unknown"`, no `sub` or `email`; only the gateway's OAuth client in `client_id`, `organisation_id`, `workspace_id` and `scope`), and the gateway's request log showed user `unknown`. `bearer` still passed the IdP token on unchanged. With `jwt_validation` checking that same token, its claims (`sub`, `email`, `preferred_username`, `groups`, `azp`) were merged in and the request log named the user. On 2.29.0, `claims_header` forwarded the token's claims on this path without `jwt_validation`.
- **Gateway credential plus the end user's JWT:** the client authenticates with its own **gateway credential** in `x-portkey-api-key` (a workspace service key, or an agent's JWT from a client-credentials grant) and sends the end user's JWT in `Authorization`; `jwt_validation` (default `headerKey`: `Authorization`) checks that JWT and identity forwarding passes it on. The forwarded `X-User-JWT` carried `sub`, `email`, `groups`, `preferred_username` and `azp` from the JWT `jwt_validation` checks, and `user_id`, `username` and `workspace_id` from the gateway credential's record. Without the `Authorization` header, `jwt_validation` rejected the request with 401.
- **Gateway credential with an `oauth_client_credentials` integration:** with an agent's JWT as the gateway credential, the end user's JWT checked by `jwt_validation` (`azp` pinned `exact`, `aud` `contains`) and the integration's `auth_type` set to `oauth_client_credentials`, the upstream received the integration's own client-credentials token (no user and no agent in it) and, next to it, a gateway-signed `X-User-JWT` with the end user's IdP claims and the agent's `user_id` and `username`. The user (and the agent) reach the upstream only in `X-User-JWT`. The token endpoint saw only a `client_credentials` grant: no authorization code, no PKCE and no browser step. Without the `Authorization` header the request got 401 before the upstream was contacted, and the gateway's request log named the user. Tested 2026-12-19, gateway 2.37.0.
- **Which fields name the end user:** `user_id` and `username` were empty with a service key, named the agent's record with an agent JWT, and named the other user when that user's JWT was the gateway credential, so an upstream takes the end user from the checked JWT's claims (`sub`, `email`), not from `user_id` or `username`. The gateway's request log recorded the checked JWT's user in all three cases; the gateway credential's identity appeared only on calls without `jwt_validation`.
- **Pinning the JWT `jwt_validation` checks** (agent JWT as the gateway credential): `claimValues` `azp` `exact` set to the client that issued the end user's JWT accepted it; the same pin rejected a JWT for the same user issued to another client, and a pin to an unknown client, with 401 `Invalid claims: azp`. `aud` with `matchType: contains` accepted a value the JWT carried and rejected one it didn't (401 `Invalid claims: aud`); `aud` with `exact` failed on a two-value `aud` (401 `Invalid claims: aud (exact match requires single value, got 2)`). Rejected calls failed at `initialize`. Accepted calls forwarded the same claims as without a pin.
- **Two headers from one Claude Code `headersHelper`** (Claude Code 2.1.353): the helper ran an authorization code + PKCE login at the IdP for the user's JWT and printed `Authorization: Bearer <user's JWT>` and `x-portkey-api-key: <agent's JWT>`. The MCP server connected and `initialize`, `tools/list` and `tools/call` succeeded, with `jwt_validation` pinning `azp` to the helper's IdP client and `aud` with `contains`. Claude Code didn't start its own MCP OAuth for that server. The forwarded `X-User-JWT` carried the user's IdP claims and the agent's `user_id` and `username`; the request log named the user. Not covered: the helper refreshing the user's JWT during a session.
- **`include_claims` replaces the default set.** With `["workspace_id", "organisation_id"]` the forwarded `X-User-JWT` carried only those two plus `iss`, `iat`, `exp`. A field of the record outside the default set (`organisation_name`) can be selected. Names the record doesn't have (`groups`, without `jwt_validation`) and dotted paths (`_organisationDetails.id`) are left out without an error. `claims_header` applies the same selection to `X-User-Claims`.
- **`jwt_expiry_seconds` sets the forwarded JWT's lifetime, but not reliably per integration.** `120` gave `exp` − `iat` = 120 on a freshly signed `X-User-JWT`. The gateway reuses a signed `X-User-JWT` whenever the selected claims have the same values, across integrations, until shortly before it expires: two integrations that forward the same claims for the same caller got one `X-User-JWT`, with the lifetime of whichever signed it first (seen in both orders). A different `include_claims` set gives each integration its own. The reuse follows the selected claim values only: a new caller's JWT with the same values got the `X-User-JWT` signed for the previous one.
- **`bearer` with `header_name: X-Fwd-Token`:** the caller's JWT, as sent and without a `Bearer ` prefix, in `X-Fwd-Token`; no `Authorization`, `X-User-JWT` or `X-User-Claims`.
- **`bearer` without `header_name`** (tested 2026-12-20, gateway 2.37.0, same caller and upstream): `Authorization: Bearer <caller's JWT>`, the caller's JWT unchanged (same length and hash); no `X-Fwd-Token`, `X-User-JWT` or `X-User-Claims`. The 2026-12-19 `header_name` setting, run again alongside, gave the same result as before.
- Each setting sent exactly one identity header, and SCM stored every `user_identity_forwarding` block as sent (including `jwt_expiry_seconds` and `header_name`).

- In no case does the upstream get the client's `x-portkey-*` headers. The header named by `headerKey` isn't forwarded either.
- A client-sent `X-User-Claims` doesn't override the gateway's on the upstream request. This was tested with article `aigw-webhook-guardrail`, which also covers what reaches a guardrail webhook: no verified claims.

### Introspection

- `introspectEndpoint` with `introspectClientId` / `introspectClientSecret` replaces the local JWKS checks.
- The gateway posts **form-encoded** (`token=...`), as RFC 7662 specifies. The Portkey docs describe a JSON body, which Keycloak rejects (`Token not provided`).
- Keycloak answers `active: false` unless the introspecting client is in the token's `aud`; the gateway then rejects every token with `Token is not active`. With the audience added, valid tokens pass.
- Revocation: a token revoked at the IdP was still accepted 0, 11 and 21 seconds later and rejected from 32 seconds, with `introspectCacheMaxAge: 30`.

Not tested: natural `exp` expiry, `headerPayloadMatch`, `regex` and `containsAll` match types, SaaS.

**Tested 2026-12-17: `JWT_PRIVATE_KEY` rotation, gateway 2.36.0** (hybrid, AKS, chart airs-gw 1.2.1; key from Azure Key Vault through External Secrets into the env Secret).

- Before rotation, `X-User-JWT` on the `jwt_header` path was an RS256 JWT whose header `kid` matched the single key in `<gateway>/.well-known/jwks.json`, `iss: portkey-mcp-gateway`, `exp` − `iat` = 300 s (as on 2.27.0).
- A new key version in Key Vault changed nothing on its own: the synced Secret kept the old key until the next External Secrets refresh (hourly), and a `helm upgrade` with unchanged values didn't restart the pod. The JWKS kept the old `kid`.
- After forcing the sync and restarting the pod, the JWKS went from the old key only to the new key only (polled every 2 s: old `kid` last seen at the old pod, new `kid` from the new pod, one failed request during the switch). No overlap period.
- The `kid` equals the RFC 7638 JWK thumbprint (SHA-256) of the public key, not a version or a random id.
- Not tested: an upstream that verifies `X-User-JWT` across the rotation (JWKS cache, refetch on unknown `kid`), and `X-User-JWT` from a session that started before the rotation.

## License

MIT; see [LICENSE](LICENSE).
