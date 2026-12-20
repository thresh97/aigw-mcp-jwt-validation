---
id: aigw-mcp-jwt-validation
title: Per-server JWT validation and user identity forwarding for MCP on the hybrid AI Gateway
area: aigw
type: behavior            # guide | behavior | capability | limitation | workaround | position
status: verified          # verified | reported | stale | superseded | retracted
visibility: public        # internal | public
verified: 2026-12-20      # YYYY-MM-DD: date of the newest private evidence folder; empty if never tested
versions:                 # component: version, as confirmed by that evidence
  aigw-image: 2.27.0
  aigw-chart: airs-gw-1.2.0
  keycloak: 26.7.5
  aigw-image-key-rotation: 2.36.0   # JWT_PRIVATE_KEY rotation and kid derivation only (2026-12-17, airs-gw 1.2.1)
  aigw-image-identity-forwarding: 2.37.0   # include_claims, jwt_expiry_seconds, header_name (2026-12-19)
source:                   # required when status is reported: where the claim came from
related: [aigw-webhook-guardrail]               # other article IDs
supersedes: []
superseded_by:
internal_refs: []
tags: [mcp, mcp-gateway, jwt, oidc, keycloak, introspection, identity-forwarding, hybrid, authentication]
---
Metadata for this article, read by `kb`, Obsidian Dataview and agents. The content is in [README.md](README.md).
