---
kind: reference
status: active
last_verified: 2026-11-29
---
# agent-knowledge plugin

This plugin lets Claude Code and Codex search and write the owner's shared agent facts. It
bundles the `knowledge-remember`, `knowledge-review` and `knowledge-sync` commands, a `knowledge`
MCP server with the tools `knowledge_search`, `knowledge_index`, `knowledge_show`,
`knowledge_fact` and `knowledge_propose`, and the `using-knowledge` skill.

A SessionStart hook lists the facts tagged with the current project, slug and first line only.
It prints nothing when there are none, never touches the network and never fails the session.
The bundled `knowledge-remember project` names the project. When the plugin's version differs
from the installed knowledge-sync's receipt, the hook writes one warning line to stderr.

The facts live in the common repo: `KNOWLEDGE_REPO`, else `~/.agents/common`. Build the plugin
with `scripts/build-plugin` in the agent-knowledge repo; it writes both marketplaces to
`dist/<version>/`.
