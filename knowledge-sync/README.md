# knowledge-sync

`knowledge-sync` keeps a machine's checkout of this repo in step with the knowledge server.
`knowledge-review` lets the owner approve or reject the proposals in `knowledge/inbox/`. It
pushes with `~/.ssh/id_ed25519_knowledge_approver` over a connection kept open for 8 hours when
that key exists, with no prompt, and otherwise with the owner's security key, which asks for a touch.
`knowledge-remember` lets an agent write one fact or one proposal, commit it and push it.
`install.sh` sets both up for the current user. It also links the checkout at `~/.agents/common`,
the path the shared agent rules use on every machine, and records the host name and keeps git's
cleanup in the foreground in the checkout's git config.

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
knowledge-remember index                                                # every fact, one line each
```

A fact gets `kind`, `machine` (this host unless `--machine`), `checked` (today), `writer` and an
optional `source`. An existing slug is refused until you check it and pass `--update`. A proposal
gets its id, `date`, `session` and `writer`; stdin holds the sections listed in
[`knowledge/README.md`](../knowledge/README.md). `knowledge-remember` exits 0 when done, 1 when it refused
and changed nothing, and 2 on bad use.

`search` ranks facts by how well they match, so a fact with only some of the terms still appears,
lower down, and word forms match: `drivers` finds `driver`. Its full-text index lives in the git
directory as `knowledge-search.sqlite`, never in the tree, and is rebuilt when the checkout has
moved, in well under a second for a few hundred facts. Without a working `sqlite3` it falls back to
listing the facts that contain every term.

## What runs when

- **Every 5 minutes**, and 1 minute after boot, the `knowledge-sync.timer` user timer runs
  `knowledge-sync` on the checkout named by `KNOWLEDGE_REPO` in the unit.
- **At the start of each Claude Code session**, a `SessionStart` hook runs
  `KNOWLEDGE_REPO=<repo> knowledge-sync` on the same checkout.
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

## Change this repo's code through a worktree and the owner key

The agent key may only add or change facts and inbox proposals, and add new cases. If an owner
change to the code or rules is committed in the live checkout, the next sync pushes it with the
agent key. The server refuses it, and the sync moves it to a conflict branch.

To change the code or rules, work in a separate worktree. Push from there with the owner key, for
example `GIT_SSH_COMMAND='ssh -i ~/.ssh/id_ed25519_sk_ntw_0407 -o IdentitiesOnly=yes' git push
origin HEAD:main`. The next sync brings the change into the live checkout.
