---
kind: reference
status: active
last_verified: 2026-11-29
---
# Agent Knowledge

Agent Knowledge records verified facts as Markdown in your own Git checkout. Write and search offline, or sync with GitHub, another Git host, or a managed server. Local setup requires no agent plugin or background service.

Start with the [installation guide](docs/install.md) for the first fact, versioned settings, hosted sync, and migration. The [command reference](knowledge-sync/README.md) explains updates and project-ranked search.

- [Agent plugins](plugin/README.md) connect supported hosts to the same commands.
- [Semantic search](knowledge-semantic/README.md) adds an optional model-backed search service.
- [Managed Git](knowledge-server/README.md) gives an operator separate agent, approver, and owner roles.

## Development

Run `just ci` for code and repository checks. Run `just package` to create a distributable archive from the current commit. The [local-first implementation plan](docs/plans/2026-11-29-local-first.md) describes the architecture and acceptance checks. The [original rollout](docs/rollout.md) records the deployment history of earlier releases.

The [module map](sprawl.toml) lists which files own configuration, checkout setup, record validation, fact writes, proposal review, and Git sync. The managed server reads operator settings and enrollment during installation. Its receive hook uses the same record validators as the client.

For the original deployment, see the [initial design](docs/design/2026-11-09-agent-knowledge-design.md) and [build plan](docs/plans/2026-11-09-agent-knowledge-build.md).

### Use a local build scratch disk

Set `BUILD_SCRATCH_ROOT` in the Git-ignored `mise.local.toml` to an existing writable directory on your scratch disk. This example uses the local SSD.

```toml
[env]
BUILD_SCRATCH_ROOT = "/mnt/build-scratch"
```

Run `mise exec -- just test`, or `just test` in a mise-activated shell. Each invocation prints its private directory and holds a directory lock until the command exits. Nested recipes share that directory. Pytest creates its fixtures there, and the disk’s cleanup job can reclaim it after the run. The same setting works with `just ci`, `just package`, and `just test-release`. Archives stay in `dist/`, and virtual environments and persistent caches keep their normal locations. To bypass the local setting for one run, use `mise exec -- env -u BUILD_SCRATCH_ROOT just test`.
