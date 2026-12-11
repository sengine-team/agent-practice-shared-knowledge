---
kind: reference
status: active
last_verified: 2026-12-07
---
# agent-knowledge plugin

Claude Code and Codex can search and write facts in the same checkout as the CLI. The
plugin bundles the `using-knowledge` skill, `knowledge-remember`, `knowledge-review`,
`knowledge-sync`, and an MCP server with `knowledge_search`, `knowledge_index`,
`knowledge_show`, `knowledge_fact`, and `knowledge_propose`.

## Register one host

Set up your local fact store first. Run `scripts/build-plugin` from the release to
build both marketplaces under `dist/<version>/`. Keep that directory at a stable path on the destination
machine. You can build the marketplaces on another machine and copy them over.
Set `markets` to the absolute path of that directory on the destination.
The launcher and CLI need Python 3.13 or later, Bash, Git, and jq on the destination.

Add the Claude Code marketplace, install the plugin, and check its MCP connection.

```sh
claude plugin marketplace add "$markets/claude"
claude plugin install agent-knowledge@agent-knowledge-local
claude mcp list
```

Claude loads the bundled MCP launcher from the plugin root. In Codex, the plugin
provides the skill and hook. Register the MCP launcher by its destination path.

```sh
codex plugin marketplace add "$markets/codex"
codex plugin add agent-knowledge@agent-knowledge-local
agent-ops trust-codex-hooks --plugin agent-knowledge@agent-knowledge-local
codex mcp add knowledge -- "$markets/codex/plugins/agent-knowledge/mcp/knowledge-mcp"
codex mcp get knowledge
```

Each install changes the hooks' content hash, so `agent-ops trust-codex-hooks` trusts the
SessionStart hook again; without it, new Codex sessions stop at "Hooks need review". Run it
after every reinstall. If a session still asks, approve the hook with `/hooks`. If you move the
marketplace directory, update the marketplace and the MCP registration to point to
the new paths. To remove the Codex MCP registration, run `codex mcp remove knowledge`.

Grok uses the Claude-format plugin. Install and trust it with one command.

```sh
grok plugin install "$markets/claude/plugins/agent-knowledge" --trust
```

If a new Grok session lacks the tools, register the launcher directly and check
its connection.

```sh
grok mcp add knowledge -- "$markets/claude/plugins/agent-knowledge/mcp/knowledge-mcp"
grok mcp doctor knowledge
```

Grok's SessionStart delivery to the model remains unverified. To list a team’s facts, call
`knowledge_index` with `{"scope":"team:platform"}`. The `project` argument still accepts a repository name.

Antigravity (`agy`) loads the plugin directly (including the `using-knowledge` skill and `SessionStart` hook):

```sh
agy plugin install /path/to/agent-practice-shared-knowledge/plugin
```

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
