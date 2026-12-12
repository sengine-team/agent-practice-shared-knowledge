---
kind: reference
status: active
last_verified: 2026-11-29
---
# knowledge-sync

Agent Practice Shared Knowledge records each verified fact as Markdown in a separate Git checkout.
Use the local commands offline. Enable sync to share commits through a Git remote.
Follow the [installation guide](../docs/install.md) to choose a checkout and inspect the effective settings.

## Write with knowledge-remember

Write one fact per slug. The CLI validates the fact and commits its file under the shared lock.
Supply the writer with `--writer`, `KNOWLEDGE_WRITER`, or `VAULT_WRITER`, in that order.
The Git author and committer come from your Git configuration.

```sh
printf '%s\n' 'The sample guide is in docs/.' |
  knowledge-remember fact guide-location --writer agent:demo --project sample
knowledge-remember show guide-location
knowledge-remember search --all guide
knowledge-remember index --project sample
```

Each fact records its machine, check date, writer, and optional source and scope.
Recheck an existing fact before replacing its body with `--update`.
Run `knowledge-remember --help` for the proposal syntax and required sections.

### Projects and other fact scopes

Use `--scope KIND:NAME` to record what a fact concerns. Examples include `host:tower`,
`division:agent-practice`, `team:platform`, `project:demo`, `domain:storage` and `topic:backups`.

The kind accepts one or more lowercase ASCII letters. Names are case-sensitive and use
1–100 ASCII letters, digits, dots, underscores or hyphens. Start the name with a letter,
digit or underscore. The separate `machine` field identifies where the fact was checked.

New writes store one `scope: KIND:NAME` field. A legacy `project: NAME` field means
`project:NAME`. Rechecking a fact preserves its scope. Use `--update --scope KIND:NAME`
to replace it or `--update --no-scope` to clear it. Pass only one scope selector.

`fact` adds no scope by default. Most facts describe a machine, and agents usually run inside
some repo, so a default taken from the folder would tag machine facts with whatever project the
agent happened to be in. The two mistakes cost different amounts: a missing tag only costs ranking,
because search still finds the fact, but a wrong tag adds noise to every session in that project.

- `fact --project NAME` selects `project:NAME`. `--project .` uses the main checkout of the folder you
  run it from, worktrees included, and exits 2 outside git. `--no-project` clears only a project scope.
- `search` and `index` print one line per fact: `SLUG: first body line`, or
  `SLUG [NAME]: first body line` for project scopes and `SLUG [KIND:NAME]: first body line` for other scopes.
  Output lines truncate at 200 characters.
- `search` defaults to the project of the folder you run it from, so facts about the work in front
  of you come first without a flag. `--project NAME` picks another project. `--all` turns the
  boost off. `--project` with `--all` exits 2. Outside a project, or when the folder name is not a
  valid project name, the search runs with no project and no error.
- `search --scope KIND:NAME` lifts exact matches from the best 40 results and keeps every
  result in the original top 20. `--limit N` caps returned matches (`0` for all up to 40).
- The CLI omits both `scope` and `project` from semantic requests. It merges keyword and
  semantic results first, then applies the selected boost.
- A `project:` value reads the same with or without spaces around it, as the server's check
  reads it: `project:sample` and `project:  sample ` both mean `sample`.
- `index --scope KIND:NAME` lists exact matches. `index --project NAME` lists only that project's facts. `index` defaults to `--limit 25` with a summary footer when more exist; pass `--all` or `--limit 0` to list every fact.
- `show SLUG` prints the fact file as written, or exits 1 if there is no such fact.
- `knowledge-remember project [DIR]` prints the project name of DIR, by default the folder you run
  it from, using the same rules as `search`. It prints nothing outside git or for a name that is
  not valid, and exits 0 either way; only bad use exits 2. It needs no facts checkout. The plugin's
  SessionStart hook uses it, so the hook and the CLI cannot disagree on a name.

### Search

`search` ranks facts by how well they match, so a fact with only some of the terms still appears,
lower down, and word forms match: `drivers` finds `driver`. Its full-text index lives in the git
directory as `knowledge-search.sqlite`, never in the tree, and is rebuilt when the checkout has
moved, in well under a second for a few hundred facts. Without a working `sqlite3` it falls back to
listing the facts that contain every term.

## What runs when

The default sync mode is `off`. In `manual` mode run `knowledge-sync` when you want to
exchange commits. In `on-write` mode a fact write also requests a sync. A failed delivery
leaves the fact committed locally. Fix the reported cause and run `knowledge-sync` again.

Each sync uses the selected Git remote and branch. Keep the live checkout clean.
A tracked edit, untracked knowledge file, or unfinished Git operation needs attention
before sync can proceed. Each network operation has a bounded timeout.

## Exit codes for sync

| Code | Meaning |
| --- | --- |
| 0 | Sync succeeded or another sync holds the lock. |
| 1 | Managed conflict recovery saved commits for review. Inspect the named Git ref. |
| 2 | Sync could not complete. Read the diagnostic and address the checkout, settings, or remote. |

## The lock

The commands coordinate through `$(git rev-parse --git-dir)/knowledge.lock`.
Fact and proposal writes commit only their own files. When other processes sync this checkout,
keep unrelated changes in a separate worktree.

## Managed review

A plain hosted remote relies on the permissions set by its operator. The optional managed
server checks agent, approver, and owner pushes. An operator configures the relevant identities
and keys separately. See the [server guide](../knowledge-server/README.md).

Managed sync reports server rejections. For an identity or credential rejection, inspect the
local ref that sync prints under `refs/knowledge-sync/conflict/`. It preserves the original
commits while sync sets aside rejected changes.
