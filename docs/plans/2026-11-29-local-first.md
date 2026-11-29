---
kind: plan
status: implemented
last_verified: 2026-11-29
---
# Local-first Agent Knowledge implementation plan

Ship an offline fact writer and search tool first. Let each user choose whether to sync with GitHub, another Git host, or an operator-run server. Existing users can adopt their current facts checkout in place.

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

## Goal

A fresh Linux user can unpack a release, initialize a private Git checkout, record a fact, and find it again without a network connection. Version 0.2.0 implements this interface. Follow the [install manual](../install.md) to use the build.

## Architecture

Keep the existing CLI responsible for fact validation, file writes, search ranking, and Git commits. Give every entry point one resolver for user settings. The agent adapters invoke that CLI. A local commit completes a fact write. Delivery to a remote has its own result. [Architecture diagrams and editable sources](../diagrams/README.md)

| Owner | What lives there |
|---|---|
| Release source | Generic CLI, validators, templates, optional adapters, service code, and synthetic tests. Distribute a versioned archive independently of the current private source checkout. |
| User | One config file, local install receipt, and optional user timer. Git owns remote URLs and commit identities. SSH or a Git credential helper owns credentials. |
| Facts checkout | Existing Markdown under `knowledge/facts/`, its Git history, and any proposals, cases, rules, and decisions already present. Search indexes are rebuildable. |
| Server operator | Service paths, allowed repo and branch, role and key enrollment, allowed commit identities, host restrictions, and optional mirror destination. Only the operator can change server authorization. |

## Tech Stack

Reuse Bash, Git, jq, the current filesystem lock, and the existing fact validators. Keyword search can use SQLite FTS5 or the existing text fallback. Python MCP, the semantic model, systemd, and SSH server administration belong to their respective optional installations.

## Global Constraints

- Keep existing fact bytes, frontmatter, writer attribution, project ranking, and unrelated Git staging intact. Read facts as data.
- Make local setup work without a remote, SSH key, systemd user manager, agent host, or model download.
- Keep credentials out of examples, config, and diagnostics. A fact writer identifies the contributor. Git author and committer fields record commit provenance. Server role comes from authenticated access.
- Check prerequisites for the selected feature only. Keep release and data directories separate after resolving symlinks.

## Complexity budget

Keep one shared settings resolver and one setup/diagnostic command. Reuse the three existing client commands and their validators. Hosted Git uses the installed Git client. It needs no provider SDK or additional service.

| Item | Budget | Planned | Over by | Reason |
|---|---|---|---|---|
| New modules or packages | 3 | 1 | 0 | Shared configuration resolver |
| New external services or daemons | 0 | 0 | 0 | Reuse the optional semantic service |
| New protocols or wire formats | 0 | 0 | 0 | Use Git and the existing MCP and semantic APIs |
| New abstraction layers or wrappers around a framework | 0 | 0 | 0 | |
| New lines, estimated | unset | 2200 | 0 | Includes user commands, migration, packaging, and tests |

## Library search

Not needed: Git handles transport and credential selection. The current shell tooling already uses jq to parse JSON, and the MCP wrapper already delegates to the CLI. Reuse both.

## Coupling in the previous release

| Previous coupling | Affected source and design decision |
|---|---|
| Owner and paths | The [client installer](../../knowledge-sync/install.sh) resolves a shared home link, sets the owner's Git identity and SSH command, generates a host key, installs links and a five-minute timer, and edits agent hooks. Split local setup from these deployment choices. |
| Git policy and server | [Review](../../knowledge-sync/bin/knowledge-review) forces an owner identity and chooses particular keys. The [receive hook](../../knowledge-server/hooks/pre-receive) checks one email. The [SSH wrapper](../../knowledge-server/git-shell-commands/knowledge-shell) restricts one named repo. Replace the shipped fleet keys, addresses, hostnames, account paths, and mirror assumptions with operator-owned settings and generic templates. |
| Sync and semantic search | [Sync](../../knowledge-sync/bin/knowledge-sync) expects an existing remote branch and can refresh fleet instructions. [Search](../../knowledge-sync/lib/knowledge-remember-read.sh) defaults to a private endpoint. The [semantic installer](../../knowledge-semantic/deploy/install.sh) expects a VPN address and cached model. Make each integration explicit. |
| Agent packages | The [plugin builder](../../scripts/build-plugin) embeds the build user's launcher path for Codex. Claude uses a bundled launcher. Resolve the destination launcher at install time. Treat publisher metadata separately from user identity. Test Grok per capability as described in the [support notes](../grok-support.md). |

## Settings, setup, and diagnostics

Select the config file by `--config`, then `KNOWLEDGE_CONFIG`, then `$XDG_CONFIG_HOME/agent-knowledge/config.json`. The fallback config root is `~/.config`. For an individual setting, use the explicit command option, then its documented environment override, then the file, then the built-in default. An invalid selected file fails before writes or network access. An explicit `--repo` or legacy `KNOWLEDGE_REPO` can select an existing checkout without a default config file.

```json
{
  "version": 1,
  "facts_repo": "agent-knowledge/facts",
  "sync": { "mode": "off" },
  "semantic": { "enabled": false }
}
```

Resolve relative fact paths under `$XDG_DATA_HOME`, defaulting to `~/.local/share`. Accept absolute paths and spaces. Reject unknown versions, keys, invalid types, and inconsistent settings. New checkouts start on `main`. Optional `branch` names the local and remote branch. Optional `host` defaults to the hostname. Preserve `KNOWLEDGE_HOSTNAME` and per-write `--machine`. For writer attribution, use `--writer`, then `KNOWLEDGE_WRITER`, then `VAULT_WRITER`. MCP writes already supply the writer explicitly.

Run the local installer from the unpacked release. Setup validates the destination and both effective Git identities. If Git lacks identity settings, offer to set a name and email in this checkout only. In noninteractive use, report the missing settings and exit. Create the initial commit and facts directory before writing the config atomically. Track an empty directory marker outside the fact filename pattern so a new clone can accept its first fact. A repeat run recognizes its own completed steps. A checkout that setup did not create requires explicit adoption. When a config already selects a valid checkout, setup can update only the requested settings, as in the hosted Git example.

```sh
./install.sh --user
agent-knowledge setup
agent-knowledge doctor
printf '%s\n' 'The sample guide is in docs/.' |
  knowledge-remember fact guide-location --writer agent:demo --project sample
knowledge-remember search --project sample guide
knowledge-remember show guide-location
```

Keep `doctor` local by default. Show the config path, winning source of each setting, checkout, branch, identity readiness, and enabled features. Redact credentials and URL user information. A bad config reports the key and expected value. A missing checkout reports what selected it and how to correct the path. Ordinary commands never initialize a missing store. Keep existing CLI exit meanings for bad arguments and refused operations. If a requested push fails after a fact commit, the write succeeds locally and reports the commit and retry command. An explicit failed sync exits nonzero.

## Optional Git hosting, search, and plugins

**GitHub or another Git host.** Create an empty private repository on the chosen host. From the facts checkout, use the clone URL the host supplies and existing SSH or HTTPS credentials. These commands choose manual sync and publish the first branch. Later syncs fetch and push that branch. A local-only user skips this step.

```sh
git remote add origin "$FACTS_REMOTE_URL"
agent-knowledge setup --sync manual --remote origin --branch main
knowledge-sync
```

On the first sync, seed a confirmed empty remote with a normal push. If a remote has unrelated history or only a different branch, stop and explain how to select or adopt it. If a host rejects a push, retain the local commits and report the host’s reason. Keep managed-server conflict-branch recovery specific to that transport policy. Use ordinary Git for trusted collaborators. The optional operator-run server enforces agent, approver, and owner permissions. Hosted deployments that require those rules must supply and verify equivalent enforcement. A mirror is a separate opt-in. The sync modes are `off`, `manual`, and `on-write`. An optional timer invokes the same sync command independently.

**Semantic search.** Require an explicit endpoint when enabled. Preserve an explicitly empty `KNOWLEDGE_SEMANTIC_URL` as off and `--keyword` as a per-call override. The optional service binds to loopback by default and indexes a local copy of the selected checkout. A remote service receives query text only when configured. On timeout, return keyword results and expose the fallback through diagnostics.

**Agent adapters.** Install one chosen host at a time. Keep MCP reads and writes on the CLI. Session-start fact listing reads the calling project's local facts, remains bounded, and exits quietly if the store is unavailable. Session-start sync, any timer, and instruction regeneration are separate choices. Record each host's actual MCP, skill, and hook support independently.

## Adoption and rollback

Run `agent-knowledge setup --adopt --dry-run` on each existing installation. Resolve the old shared link, receipt, local Git config, launchers, hooks, semantic endpoint, and timer/service targets. Report ambiguity or a dependency supplied by another checkout. Never infer permission to contact a service from the presence of a remote. Show the proposed settings and any behavior that would change before applying them.

Apply adoption to the same checkout with `agent-knowledge setup --adopt`. Write the config only after resolving the selected behaviors. Record the old release, links, and settings before a separate launcher cutover. The adoption command changes only the user config.

Before cutover, inventory the existing launchers, plugin registrations, receipts, hook files, user units and their enabled state, and checkout-local Git settings. Save the original values for every item the cutover will touch. Keep the old binaries and credentials available.

The [rollout record](../rollout.md) identifies auto-approval and nightly review jobs that still used the older common checkout at its last inspection. Verify their targets on each machine before retiring that code.

To roll back, stop the new scheduled jobs first. Restore saved config and Git settings, launchers, plugin registrations, hooks, receipts, and unit files. Reload the user manager and restore the prior timers’ enabled and running states. Verify that the prior CLI reads the same checkout and that queued commits are still present.

## Parallel implementation and merge order

Land the resolver contract first. Fix the persisted keys as top-level `version`, `facts_repo`, `host`, `branch`, `sync`, and `semantic`. Nest `mode`, `remote`, and `transport` under `sync`, and `enabled` and `url` under `semantic`. The first integration test must parse the example config and assert the effective values and their sources. Then run three workers on separate branches or worktrees. Each worker owns the listed files and its tests. The integrator owns the root task runner, shared test registration, release packaging, and operator documentation. Merge producers before consumers. Test new behavior against disposable homes and Git remotes.

| Order | Worker and ownership | Dependency and deliverable |
|---|---|---|
| 1 | Integrator — new `knowledge-sync/lib/config.sh` and `tests/test-knowledge-config.bash` | Freeze v1 keys, path and environment precedence, branch/remote validation, and errors. Expose one Bash resolver returning effective JSON plus each value's source. Supply synthetic fixtures covering local, hosted, and legacy setups. |
| 2a | Local CLI — new root `install.sh`, new `knowledge-sync/bin/agent-knowledge`, `knowledge-sync/bin/knowledge-remember`, both remember libraries, and their CLI tests | After 1. Deliver setup, doctor, offline write/read, and the settings interface used in the examples. Own the write-time sync trigger and keyword/semantic query selection. |
| 2b | Git transport — `knowledge-sync/bin/knowledge-sync`, `knowledge-sync/lib/alert.sh`, `knowledge-sync/systemd/`, and sync tests | After 1. Deliver manual hosted sync, empty-remote bootstrap, conflict handling, and optional scheduling. Publish the command exit/status behavior to 2a. |
| 2c | Agent adapters — `plugin/`, `knowledge-mcp/`, `scripts/build-plugin`, and plugin tests | After 1. Develop against the CLI contract with fixtures. Test real CLI parity after 2a merges. Keep the resolver available in bundled releases. |
| 3a | Migration — new `knowledge-sync/lib/adopt.sh`, setup dispatch in `agent-knowledge`, legacy `knowledge-sync/install.sh`, and migration tests | After 2a and 2b. Take over the setup entry point after its first author merges. Verify old services and user-selected settings before switching launchers. |
| 3b | Managed server and review — `knowledge-server/`, `knowledge-sync/bin/knowledge-review`, and server/review tests | After 2b. Configure the server and reviewer together. Keep role checks, proposal validation, and exact approval pushes. Deploy only against a disposable server for acceptance. |
| 3c | Semantic service — `knowledge-semantic/` and its installation tests | After 1. Can fill the first free slot. Test the service independently with its own checkout. After 2a merges, run the CLI-to-service test before merging 3c. |
| 4 | Integrator — `justfile`, release packaging, installation and migration docs | Merge completed workers in dependency order. Deliver the offline milestone after 2a. Release adoption and integrations only after their joint checks pass. |

Keep a shared file with one owner at a time. Send a contract change through the integrator before rebasing dependent branches. Run the narrower suite on each worker branch and `just ci` on the integrated tree. The offline milestone can ship while optional features are under development.

## Review Focus

Prioritize a mistyped checkout, inherited commit identity, a nonempty remote with unrelated history, existing uncommitted work, and a plugin built under a different home. Each case has a check below.

## Build verification

The integrated build recorded and retrieved a fact offline after installation from the archive. Two disposable clones exchanged commits through a Git smart HTTP server. An adoption fixture kept its Git index, HEAD, tracked and untracked data, and legacy links intact through setup and rollback.

A local semantic service returned a synonym that keyword search missed. Claude, Codex, and Grok accepted the plugin in fresh user homes, and the bundled MCP server returned the sample project fact. The packaged CLI also exchanged synthetic facts over HTTPS between two independent homes using a private GitHub repository. The GitHub API and both clones reported the same branch tip. Authenticated agent conversations and delivery of hook output inside Grok remain separate deployment checks.

## Acceptance checks

- [x] **Resolver and offline CLI.** In a clean home with network access disabled, run the local example twice through setup and record the fact once. Check one store, a single fact commit, the expected project-ranked hit, and no new keys, units, or hooks. Exercise paths with spaces, missing identities, conflicting flags and environment values, a bad version, and a missing checkout. Inspect the actual author, committer, and writer. With FTS5 available, build the index, update the fact, and confirm a search rebuilds the index and ranks the updated project match. Repeat a keyword lookup without SQLite.
- [x] **Hosted sync.** Use two disposable clones and an empty bare remote with a nondefault remote name. Publish, fetch on the second clone, update, and sync back. Test an unrelated branch, concurrent pushes, a rejected write, and an unavailable remote. Recover the original commits in every failure case.
- [x] **Adoption.** Compare the checkout path, HEAD, tracked fact and proposal bytes, staging, and untracked files before and after dry-run, apply, repeat, and rollback. Repeat with a legacy home link, old timers, and a checkout containing both facts and legacy tooling. Verify the previous CLI can still read the same store.
- [x] **Managed server.** Use synthetic keys and identities. Prove allowed fact writes, denied rule edits by an agent, exact approval/rejection pushes, and rejection of a wrong committer. Confirm no mirror push until a mirror is configured.
- [x] **Search and adapters.** With semantic search off, observe zero requests. With an unreachable configured endpoint, retrieve a known keyword hit. Install a plugin under a different home from the builder. Compare CLI and MCP results, writer, and project scope. Check a fresh session's project hook with the store present and absent.
- [x] **Release.** Run `just ci`. Unpack the release under a new home and follow the user examples there. Inspect distributed artifacts for real keys, fleet addresses, owner identities, private checkout URLs, and absolute build paths.
- [x] **Live hosted Git.** Exchange facts with a private GitHub repository using standard Git credentials, then compare the branch tip on GitHub and both clients.
- [ ] **Live agent sessions.** Confirm the project fact appears inside an authenticated fresh conversation for each supported hook.
