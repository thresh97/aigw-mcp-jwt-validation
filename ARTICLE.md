---
id: aigw-mcp-jwt-validation
title: Per-server JWT validation and user identity forwarding for MCP on the hybrid AI Gateway
area: aigw
type: behavior            # guide | behavior | capability | limitation | workaround | position
status: verified          # verified | reported | stale | superseded | retracted
visibility: public        # internal | public
verified: 2026-10-14      # YYYY-MM-DD: date of the newest private evidence folder; empty if never tested
versions:                 # component: version, as confirmed by that evidence
  aigw-image: 2.27.0
  aigw-chart: airs-gw-1.2.0
  keycloak: 26.7.5
source:                   # required when status is reported: where the claim came from
related: [aigw-byo-guardrail-mcp, aigw-mcp-tiered-tool-access]               # other article IDs
supersedes: []
superseded_by:
tags: [mcp, mcp-gateway, jwt, oidc, keycloak, introspection, identity-forwarding, hybrid, authentication]
---
Metadata for this article, read by `kb`, Obsidian Dataview and agents. The content is in [README.md](README.md).
