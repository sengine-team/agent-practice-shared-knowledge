---
kind: reference
status: active
last_verified: 2026-11-09
---
# What Grok can load from the agent-knowledge plugin

Grok can load the plugin's skill and probably its MCP server, but the SessionStart fact list
does not reach Grok's model. Grok installs Claude-format plugins, so it would install from the
Claude tree, `dist/<version>/claude/plugins/agent-knowledge`. None of this was tried live: the
plugin was not installed into Grok, and nothing under `~/.grok` was changed.

Checked on omarchy-main on 2026-11-09 against Grok 1.0.77 (`grok --version`), by reading
`~/.grok/README.md`, `~/.grok/docs/user-guide/09-plugins.md` and `10-hooks.md`,
`~/.grok/installed-plugins/registry.json`, `~/.grok/config.toml`, `grok plugin --help` and the
strings in the `grok-native` binary.

| Part | Loads in Grok? | Evidence |
| --- | --- | --- |
| Plugin | Yes, from the Claude tree | `grok plugin install <path>` takes a local folder. The registry shows the owner's other plugins installed from `agent-plugins/dist/claude-local/plugins/<name>`. |
| Skill | Yes | The guide lists `skills/` as a plugin part. The installed plugins' skills already load. |
| MCP server | Likely, not proven | The guide lists `.mcp.json` as a plugin part, and trusted plugins attach its servers. The Claude tree has `.mcp.json` with `${CLAUDE_PLUGIN_ROOT}/mcp/knowledge-mcp`. The guide documents that variable for hooks only, but the binary holds `${CLAUDE_PLUGIN_ROOT}` and `${GROK_PLUGIN_ROOT}` as substitution tokens. |
| SessionStart hook | Runs, per the guide, but its output is dropped | The guide lists `hooks/hooks.json` as a plugin part and sets `CLAUDE_PLUGIN_ROOT` for plugin hooks. For `SessionStart`, Grok reads only a top-level `systemMessage` JSON field from stdout, and the hook prints plain text. |

## Things to know before installing it in Grok

- Grok runs a plugin's hooks and MCP servers only after the plugin is trusted. Install with
  `grok plugin install <path> --trust`, or trust it from `/plugins`.
- In agent-plugins, `docs/specs/2026-08-22-host-hook-routing-design.md` found that Grok 1.0.5 did
  not run plugin hooks at all. The 1.0.77 guide says it does. This was not checked live.
- `~/.grok/config.toml` sets `[compat.claude] hooks = false` and `mcps = false`. These appear to
  cover Claude's own settings files, not plugins, but that is not confirmed.
- `~/.grok/hooks/knowledge-sync.json` already runs `knowledge-sync` at session start. The plugin
  hook never runs sync, so the two do not overlap.

## How Grok sessions can still see project facts

The `using-knowledge` skill tells the agent to run `knowledge-remember search` before it acts,
and the MCP tool `knowledge_index` lists a project's facts. A Grok-only hook could print
`{"systemMessage": "..."}` instead. Grok shows that message to the user, and the guide does not
say whether the model sees it. Leave that change until it is tested live.
