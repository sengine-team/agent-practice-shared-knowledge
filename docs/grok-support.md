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

From the release checkout or unpacked archive, install the Grok plugin and register its MCP server. Then check the plugin details and MCP connection.

```sh
./install.sh --host grok
grok plugin details agent-knowledge
grok mcp doctor knowledge
```

Use `knowledge_index` with a project name to list facts during a session, or run
`knowledge-remember index --project NAME` in the shell. These commands use the same
facts checkout as the other adapters. [Plugin setup](../plugin/README.md)
