---
kind: reference
status: active
last_verified: 2026-11-29
---
# What Grok can load from the agent-knowledge plugin

Grok installs the Claude-format bundle. In a disposable home, Grok 1.0.92 installed
the plugin and reported the skill directory, MCP declaration, and hook manifest.
Explicit MCP registration started the server and discovered all five tools. Session
behavior still needs a live check.

| Capability | Verified in Grok 1.0.92 |
| --- | --- |
| Local plugin | `grok plugin install` installed the Claude-format bundle. |
| Skill | `grok plugin details agent-knowledge` found one skill directory. Skill activation in a session remains unverified. |
| MCP | `grok mcp doctor knowledge` passed the handshake after explicit registration. Automatic attachment from the plugin remains unverified. |
| SessionStart | The plugin inventory found the hook. Delivery of the project fact list to the model remains unverified. |

## Install in Grok

Set `markets` to the absolute path to the built marketplaces on the destination
machine. Install the Claude-format plugin and explicitly trust it.

```sh
grok plugin install "$markets/claude/plugins/agent-knowledge" --trust
grok plugin details agent-knowledge
```

If a new session lacks the `knowledge` tools, register the launcher directly.
Check its connection with `grok mcp doctor`.

```sh
grok mcp add knowledge -- "$markets/claude/plugins/agent-knowledge/mcp/knowledge-mcp"
grok mcp doctor knowledge
```

Use `knowledge_index` with a project name to list facts during a session, or run
`knowledge-remember index --project NAME` in the shell. These commands use the same
facts checkout as the other adapters. [Plugin setup](../plugin/README.md)
