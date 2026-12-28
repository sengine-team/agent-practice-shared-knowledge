---
kind: reference
status: active
last_verified: 2026-12-16
---
# Agent Practice Shared Knowledge

Agent Practice Shared Knowledge records verified facts as Markdown in your own Git checkout. Write and search offline, or sync with GitHub, another Git host, or a managed server. Local setup requires no agent plugin or background service.

It was called Agent Knowledge until 2026-12-02. The `knowledge-*` commands, MCP tool names, and plugin id `agent-knowledge` keep that name.

From a release checkout or unpacked archive, run `./install.sh --setup`. It installs the six commands, registers plugins for detected hosts, and initializes your facts checkout. For a CLI-only install, use `./install.sh --host none --setup`.

Start with the [installation guide](docs/install.md) for the first fact, versioned settings, hosted sync, and migration. The [command reference](knowledge-sync/README.md) covers scoped retrieval, duplicate warnings, proposal drafts, and review prefiltering.

- [Feature map](docs/features/README.md) lists the workflows verified in disposable checkouts.
- [Agent plugins](plugin/README.md) connect supported hosts to the same commands.
- [Semantic search](knowledge-semantic/README.md) adds an optional model-backed search service.
- [Managed Git](knowledge-server/README.md) gives an operator separate agent, approver, and owner roles.

## Development

Run `just ci` or `just check` for code and repository checks. Run `just agent-practice-docs` for the strict documentation check. Run `just package` or `just build` to create a distributable archive from the current commit. The [local-first implementation plan](docs/plans/2026-11-29-local-first.md) describes the architecture and acceptance checks.

Run `just test-mcp` or `just test-semantic` to check a Python package. Pass pytest
arguments to select tests, such as `just test-mcp -k 'protocol or real_cli'`.

GitHub Actions runs both Python package gates on Linux, macOS, and Windows.
Linux and macOS also run the Bash lint and suites. Windows checks Bash syntax
and the docs fixture in Git Bash, then exercises CLI configuration with MSYS2.
Run `just ci` locally for the documentation, diagram, and Sprawl gates too.

Run `just sprawl --full --strict` to run the Sprawl gate on its own. Run `just sprawl-audit` for a read-only review of language standards and integration-point complexity.

The architecture diagrams in `docs/diagrams/` are PlantUML. After you change a `.puml` file, run `just diagrams` to re-render the SVGs and commit both. `just ci` runs `just diagrams-check`, which fails when an SVG no longer matches its source. `just diagrams` records the PlantUML and Graphviz versions in `docs/diagrams/render-versions.txt`. The check compares SVGs only when your versions match that file, and otherwise only checks that the sources parse. Without PlantUML it reports that it checked nothing.

The [module map](agent-practice-sprawl.toml) lists which files own configuration, checkout setup, record validation, fact writes, proposal review, and Git sync. The managed server reads operator settings and enrollment during installation. Its receive hook uses the same record validators as the client.

### Use a local build scratch disk

Set `BUILD_SCRATCH_ROOT` in the Git-ignored `.env.just` to an existing writable directory on your scratch disk.

```dotenv
BUILD_SCRATCH_ROOT=/srv/build-scratch
```

Run `just test`. Each invocation prints its private directory and holds a directory lock until it exits. Nested recipes share that directory. Pytest creates its fixtures there, and the disk’s cleanup job can reclaim it after the run. The same setting works with `just ci`, `just package`, and `just test-release`. Archives stay in `dist/`. Virtual environments and persistent caches keep their normal locations. To bypass scratch for one run, use `env -u BUILD_SCRATCH_ROOT just --no-dotenv test`.

Run `just clean` to remove this project's marked, unlocked runs from the configured scratch root.
