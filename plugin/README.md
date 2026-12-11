---
kind: reference
status: active
last_verified: 2026-12-07
---
# agent-knowledge plugin

Claude Code, Codex, Grok, and Antigravity can search and write facts in the same checkout as the CLI. The
plugin bundles the `using-knowledge` skill, the four CLI commands, and an MCP server. The server provides `knowledge_search`, `knowledge_index`,
`knowledge_show`, `knowledge_fact`, and `knowledge_propose`.

## Register one host

Run the installer from a release checkout or unpacked archive. Select your host by name. Add `--setup` if you need a local facts checkout.

```sh
./install.sh --host codex --setup
```

Use `--host claude`, `--host codex`, `--host grok`, or `--host agy` for one host. Omit `--host` to register every supported host on your PATH. The MCP launcher needs Python 3.13 or later. Installation requires Bash, Git, jq, flock, and standard GNU command-line utilities.

| Host | How the installer connects the plugin | How to check |
| --- | --- | --- |
| Claude Code | Adds the local marketplace. The plugin declares its bundled MCP server. | Run `claude mcp list`. |
| Codex | Adds the local marketplace and registers the `knowledge` MCP server. Runs `agent-ops trust-codex-hooks` when available. | Run `codex mcp get knowledge`. If Codex asks to review the SessionStart hook, open `/hooks`. |
| Grok | Installs the trusted Claude-format plugin and registers the launcher for the current user. | Run `grok mcp doctor knowledge`. |
| Antigravity | Installs the staged Antigravity bundle, which includes the skill, SessionStart hook, and MCP configuration. | Run `agy plugin list`. |

Grok's SessionStart delivery to the model remains unverified. To list a team’s facts, call `knowledge_index` with `{"scope":"team:platform"}`. The `project` argument still accepts a repository name.

## Use the configured facts

The bundled commands use the same user config and environment overrides as the
installed CLI. The standard config path is `$XDG_CONFIG_HOME/agent-knowledge/config.json`
and the default config directory is `~/.config`. The MCP server runs the bundled
`knowledge-remember`, so scope filtering, writer attribution, and sync behavior
follow the CLI. The `KNOWLEDGE_REPO` override selects a different facts checkout.

The SessionStart hook uses `knowledge-remember project` to name the calling project.
It lists each matching fact's slug and first line, up to 15 lines including the heading
and any count of additional facts. It exits quietly if the checkout is unavailable or
the project has no facts. SessionStart uses local reads only.

To verify the adapter, compare the project's MCP `knowledge_index` results with
`knowledge-remember index --project NAME` from the same machine.
