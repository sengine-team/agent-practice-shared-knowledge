---
kind: process
status: active
last_verified: 2026-12-11
---
# Shared knowledge feature map

Use the [verification skill](../../.agents/skills/verify-app/SKILL.md) to exercise these workflows in disposable Git checkouts.

| Feature | What you can verify | Actors | Surfaces |
| --- | --- | --- | --- |
| [Local facts](local-facts.md) | Commit a fact, search for it and read it by slug. | human, llm | cli |
| [MCP retrieval](mcp-retrieval.md) | Search, list and open facts through a stdio connection. | llm | mcp |
| [Proposal review](proposal-review.md) | Audit recent facts and approve or reject a proposal. | human, llm | cli |
| [Sync and roles](sync-and-roles.md) | Exchange commits and check which pushes each role accepts. | human, llm | cli, hook |

## Coverage

All eight listed sub-features passed in disposable checkouts on 2026-12-11.

Coverage is partial. MCP writes, checkout adoption, configuration changes, plugin
session startup, semantic service queries, release installation and scheduled sync
are outside this map. Live server enrollment and hosted delivery are Unrun (external side-effect).
