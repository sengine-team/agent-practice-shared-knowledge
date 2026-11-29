---
kind: reference
status: active
last_verified: 2026-11-29
---
# agent-knowledge

Agent Knowledge gives your agents a shared way to find and record verified facts across your
machines. This repository supplies the commands, server tools and plugins. Facts stay in a separate
Git checkout, normally `machine-configuration-common` on the current fleet.

A project tag helps Agent Knowledge rank your facts. Agent Practice Docs indexes this repository's own
documentation using [its repository configuration](agent-practice-docs.toml).

- [Install or try a release](docs/install.md) for the command line and agent plugins.
- [Review the proposed local-first design and parallel implementation plan](docs/plans/2026-11-29-local-first.md).
- [Use the commands](knowledge-sync/README.md) for search, fact writing and proposal review.
- [Operate the Git server](knowledge-server/README.md) and [semantic search](knowledge-semantic/README.md).
- [Check the fleet rollout](docs/rollout.md) for migration status, host checks and recovery steps.
- [See what the plugin provides](plugin/README.md) and [check Grok support](docs/grok-support.md).

Run `just ci` to lint and test Bash and Python and check the documentation and Sprawl reports.
Run `just agent-practice-docs` for the strict documentation check. Run `just` to list recipes. The [agent guidance](AGENTS.md),
[original design](docs/design/2026-11-09-agent-knowledge-design.md) and
[original build plan](docs/plans/2026-11-09-agent-knowledge-build.md) explain the repository's
structure and history.
