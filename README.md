---
status: active
last_verified: 2026-11-27
---
# agent-knowledge

agent-knowledge is the tooling that lets Claude Code, Codex and Grok share verified facts across the
owner's four machines. The facts themselves stay in the common repo, `machine-configuration-common`,
checked out on each machine at `~/.agents/common`. This repo holds the code that reads, writes,
syncs, checks and searches them.

Agents start at [AGENTS.md](AGENTS.md). Run `just ci` for the full gate; `just` alone lists the recipes. The design is in
[docs/design/2026-11-09-agent-knowledge-design.md](docs/design/2026-11-09-agent-knowledge-design.md).
To put a release on the machines, follow [docs/rollout.md](docs/rollout.md).

## Layout

| Folder | What it holds |
| --- | --- |
| `knowledge-sync/` | The `knowledge-sync`, `knowledge-review` and `knowledge-remember` commands, the 5-minute timer and `install.sh`. Its [README](knowledge-sync/README.md) documents the commands, including `--project`, `--no-project`, `--all` and `show`. |
| `knowledge-server/` | The push checks that run on omarchy-basement, their libraries, the agent keys and `install-server.sh`. |
| `knowledge-semantic/` | The meaning-based search service, a Python project managed by uv. |
| `knowledge-mcp/` | The MCP server that exposes the commands as tools, and `bin/knowledge-mcp`, the launcher that `install.sh` links into `~/.local/bin`. |
| `plugin/` | The Claude and Codex plugin sources: skill, SessionStart hook, manifests. |
| `scripts/build-plugin` | Builds both plugin marketplaces into `dist/<version>/`. |
| `tests/` | The Bash tests, `tests/test-knowledge-*.bash`. |
| `docs/` | The design, the rollout and where it stands, the [build plan](docs/plans/2026-11-09-agent-knowledge-build.md), the Grok notes, the AGENTS.md proposal and its case, and the proposed project tags (`backfill.md`). |

## The gate

`just ci` runs ShellCheck on every Bash file and `shfmt -i 2 -ci` on the files written here, then
every `tests/test-knowledge-*.bash`, then the lint, type check and tests of `knowledge-semantic` and
`knowledge-mcp`. Files moved from the common repo get ShellCheck only, so their history stays
readable. Add each new Bash file to `new_bash` in the `lint-bash` recipe of the `justfile`.

## Build the plugin

```bash
scripts/build-plugin            # writes dist/<VERSION>/
scripts/build-plugin --out DIR  # writes DIR instead
```

The output holds a Claude marketplace and a Codex marketplace, both named `agent-knowledge-local`.
The Codex manifest starts the MCP server with the absolute path `$HOME/.local/bin/knowledge-mcp`,
expanded when you build, so build as the user who will run it. The Claude tree starts it from
`${CLAUDE_PLUGIN_ROOT}/mcp/knowledge-mcp`. Grok installs from the Claude tree; see
[docs/grok-support.md](docs/grok-support.md).

## Versions and releases

`VERSION` holds the version. A release is the local git tag `v<VERSION>`, for example `v0.1.0`.
The live release is 0.1.2; [docs/rollout.md](docs/rollout.md) says where the rollout stands.
This repo has no remote, so tags stay on omarchy-main. The release worktree keeps its git data in
`/mnt/work/projects/agent-knowledge`, so that folder must stay where it is. If you move it, run
`git worktree repair` in the release checkout.

A machine installs from a release checkout, never from the working tree. Create it with
`git worktree add ~/.local/share/agent-knowledge/<version> v<version>`, or on another machine with
a `git clone` from a bundle. Then run `knowledge-sync/install.sh` and `scripts/build-plugin` from
that checkout. The exact commands are in [docs/rollout.md](docs/rollout.md).
