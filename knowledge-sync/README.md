---
kind: reference
status: active
last_verified: 2026-11-29
---
# knowledge-sync

These commands live in agent-knowledge. They work on the facts, which stay in the common repo
(`machine-configuration-common`) and are checked out on each machine at `~/.agents/common`.
`knowledge-sync` keeps a machine's checkout of the common repo in step with the knowledge server.
`knowledge-review` lets the owner approve or reject the proposals in `knowledge/inbox/`. It
pushes with `~/.ssh/id_ed25519_knowledge_approver` over a connection kept open for 8 hours when
that key exists, with no prompt, and otherwise with the owner's security key, which asks for a touch.
`knowledge-remember` lets an agent write one fact or one proposal, commit it and push it.

Use the [install manual](../docs/install.md) to set up the client from a release checkout. `install.sh`
configures the common repo named by `KNOWLEDGE_REPO`, else the current target of
`~/.agents/common`, and exits 2 if there is neither. It also links `~/.agents/common` at that repo,
the path the shared agent rules use on every machine. It records the host name and keeps git's
cleanup in the foreground in the repo's git config. It links `knowledge-sync`, `knowledge-review`,
`knowledge-remember` and `knowledge-mcp` into `~/.local/bin`, and records the agent-knowledge
commit and version in `~/.local/state/installed-components/knowledge-sync/`.

## Write with knowledge-remember

Agents write shared knowledge with `knowledge-remember`, not by hand. It writes one file, checks it the way
the server will, commits only that file under the sync lock and runs `knowledge-sync` to push it.
If that push fails, the commit stays local and the timer pushes it later. Set the writer with
`KNOWLEDGE_WRITER`, or `VAULT_WRITER` if that is already set, for example `agent:claude`.

```bash
echo 'dvdauthor 0.7.2-16 is installed at /usr/bin/dvdauthor.' |
  knowledge-remember fact omarchy-main-dvdauthor --source 'pacman -Q dvdauthor'
knowledge-remember fact omarchy-main-dvdauthor --update <new-body.md   # recheck an existing fact
knowledge-remember propose yazi-everywhere --target agents/AGENTS.md --case agents/cases/x.md <sections.md
knowledge-remember search gpu driver                                    # best matches first
knowledge-remember search --all gpu driver                              # ignore the project
knowledge-remember index --project agent-knowledge                      # one project's facts
knowledge-remember show omarchy-main-dvdauthor                          # the whole file
```

A fact gets `kind`, `machine` (this host unless `--machine`), `checked` (today), `writer` and an
optional `source`. An existing slug is refused until you check it and pass `--update`. A proposal
gets its id, `date`, `session` and `writer`; stdin holds the sections listed in the common repo's
`knowledge/README.md`. `knowledge-remember` exits 0 when done, 1 when it refused
and changed nothing, and 2 on bad use.

### Projects

A fact may carry `project: NAME`, the directory name of the repo it is about. Facts without one
stay valid and apply everywhere.

`fact` adds no project by default. Most facts describe a machine, and agents usually run inside
some repo, so a default taken from the folder would tag machine facts with whatever project the
agent happened to be in. The two mistakes cost different amounts: a missing tag only costs ranking,
because search still finds the fact, but a wrong tag adds noise to every session in that project.

- `fact --project NAME` adds the field. `--project .` uses the main checkout of the folder you
  run it from, worktrees included, and exits 2 outside git. `--no-project` leaves it out. With
  `--update`, the fact keeps its project unless you pass one of these.
- `search` and `index` print one line per fact: `SLUG: first body line`, or
  `SLUG [project]: first body line` when the fact has a project.
- `search` defaults to the project of the folder you run it from, so facts about the work in front
  of you come first without a flag. `--project NAME` picks another project. `--all` turns the
  boost off. `--project` with `--all` exits 2. Outside a project, or when the folder name is not a
  valid project name, the search runs with no project and no error.
- A project lifts its tagged facts from the best 40 matches to the top, ahead of the best 20 other
  matches. The boost only reorders, so nothing the plain search prints is hidden.
- The boost happens after the keyword and semantic results are merged. `search` never sends the
  project to the semantic service, because the service's boosted list is longer and reordered,
  and merging it would push untagged facts out of the best 20.
- A `project:` value reads the same with or without spaces around it, as the server's check
  reads it: `project:se-llm` and `project:  se-llm ` both mean `se-llm`.
- `index --project NAME` lists only that project's facts. `index` alone lists every fact.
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

- **Every 5 minutes**, and 1 minute after boot, the `knowledge-sync.timer` user timer runs
  `knowledge-sync` on the checkout named by `KNOWLEDGE_REPO` in the unit.
- **At the start of each Claude Code, Codex and Grok session**, a `SessionStart` hook runs
  `KNOWLEDGE_REPO=<repo> setsid -f timeout 60 knowledge-sync` on the same checkout. Codex runs it
  only after you approve the hook once in `/hooks`. The hook is detached and bounded: the session
  never waits on the network, a hung sync is stopped after 60 seconds, and the timer keeps the
  facts fresh.
- **`knowledge-review approve` and `reject`** run `knowledge-sync` first, then commit and push
  under the owner key. `list` and `facts` also sync first.

Each sync fetches, rebases local commits onto `origin/main` and pushes them with the agent key.
When the shared rules, this machine's file or `knowledge/decisions/` changed, it reruns
`install-agent-instructions`. Each fetch or push gets at most `KNOWLEDGE_NET_TIMEOUT` seconds,
120 by default.

## Exit codes

| Code | Meaning |
| --- | --- |
| 0 | In sync, or skipped because another sync or review holds the lock. |
| 1 | A conflict was recovered: local commits went to a `conflict/<host>/<time>` branch on the server and an alert was raised. The timer unit counts this as success. |
| 2 | Could not run, and nothing was lost: offline, a dirty tree, not on `main`, or a file appeared mid-sync. |

The count of exit-2 runs in a row is kept in `knowledge-sync.fail-count` in the git directory.
The 3rd and every 3rd after raise a `knowledge:sync-stuck` alert. Exit 0 or 1 resets the count to 0.

## Where alerts go

An alert goes to the update-rollout alert store when the rollout checkout is known. The store keeps
one open alert per id, so a repeated sync does not repeat the notification, and the rollout
notifier's click starts an agent for it. The checkout is `ROLLOUT_DIR`, else the repo's git config
`knowledge.rolloutDir`. The timer and the SessionStart hook pass no environment, so set the git
config: run `install.sh` with `KNOWLEDGE_ROLLOUT_DIR`, or once by hand:

```bash
git -C ~/.agents/common config --local knowledge.rolloutDir \
  /mnt/work/projects/machine-configuration-omarchy-main/update-rollout
```

Without a checkout, each alert is a new `notify-send`, every time the sync runs.

## The lock

`knowledge-sync` and `knowledge-review` share one lock, `$(git rev-parse --git-dir)/knowledge.lock`.
A sync that finds the lock taken logs a line and exits 0 without touching anything.
`approve` and `reject` hold the lock from their sync through their push, waiting up to
`KNOWLEDGE_LOCK_WAIT` seconds (30 by default) to get it. A background `git maintenance` started by
one of these runs can hold the lock for a short while after the run ends.

## Keep the live checkout clean

A sync runs only when the checkout is on `main`, has no uncommitted changes to tracked files and
no untracked files under `knowledge/` or `agents/`. Otherwise it exits 2 and changes nothing.
It never resets with `--hard`. If an untracked file anywhere would be overwritten by
`origin/main`, it also exits 2.

## Change the common repo's rules through a worktree and the owner key

The agent key may only add or change facts and inbox proposals, and add new cases. If an owner
change to the rules or decisions is committed in the live checkout of the common repo, the next
sync pushes it with the agent key. The server refuses it, and the sync moves it to a conflict branch.

To change the rules, work in a separate worktree. Push from there with the owner key, for
example `GIT_SSH_COMMAND='ssh -i ~/.ssh/id_ed25519_sk_ntw_0407 -o IdentitiesOnly=yes' git push
origin HEAD:main`. The next sync brings the change into the live checkout.
