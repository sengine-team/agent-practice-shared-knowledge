---
kind: process
status: active
last_verified: 2026-12-11
---
# Shared knowledge feature map

Use the [verification skill](../../.agents/skills/verify-app/SKILL.md) to exercise these workflows in disposable Git checkouts.

| Feature | What you can verify | Actors | Surfaces |
| --- | --- | --- | --- |
| [Local facts](local-facts.md) | Commit a fact, check for duplicates, and search or list facts by scope. | human, llm | cli |
| [MCP retrieval](mcp-retrieval.md) | Search, list and open facts through a stdio connection. | llm | mcp |
| [Proposal review](proposal-review.md) | Draft a proposal, prefilter changed records, and approve or reject proposals. | human, llm | cli |
| [Sync and roles](sync-and-roles.md) | Exchange commits and check which pushes each role accepts. | human, llm | cli, hook |
| [Host install](host-install.md) | Preview installation, register host plugins and remove them while preserving facts. | human | cli |

## Coverage

Record, lookup, tool search, tool read, audit, decide, exchange, and roles passed in disposable checkouts on 2026-12-11. Scope rejection, a host-scoped search, and the unified and per-host install suites passed in disposable checkouts on the same day.

Coverage is partial. MCP writes, checkout adoption, configuration changes, plugin
session startup, semantic service queries, and scheduled sync
are outside this map. Live enrollment (production SSH enrollment) and hosted delivery are Unrun (external side-effect).
