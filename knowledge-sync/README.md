---
kind: reference
status: active
last_verified: 2026-12-16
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
For a new slug, the CLI warns about up to three likely duplicates based on shared
terms. Use `show SLUG` to inspect the candidates and update the existing fact if
it covers the same observation. Pass `--fail-on-dup` to exit 1 before committing
when the check finds a candidate, or `--no-dedup` to skip the check. Updates bypass
the duplicate check.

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
- Unscoped search returns up to 20 results by default. Scoped search lifts exact
  matches from the best 40 and keeps the original top 20, so it can return more
  than 20. Set `--limit N` to cap the ranked output. An explicit limit also makes
  lower-ranked nonmatching results eligible. Use `--limit 0` for all candidates
  within the 40-result search bound.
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

`search` ranks facts that match any term, and word forms match, so `drivers`
finds `driver`. When the fact files match the current commit, it caches that
commit's index in Git's `knowledge-search.sqlite`. With edits or untracked
facts, it builds an in-memory index from the working files. If SQLite FTS5 fails or is unavailable,
search falls back to facts containing every term. If the configured semantic
service fails, the CLI reports the fallback on stderr and prints keyword
results. Use `--keyword` to skip the semantic request.

## Draft a proposal

Use `--scaffold` to print draft sections without writing a proposal or syncing.
For a file target, give `--from-file` a readable candidate file containing the
desired full contents. The CLI makes a unified diff against the target in the
facts checkout. Relative candidate paths resolve from your current directory.

```sh
knowledge-remember propose clarify-rule --target agents/AGENTS.md \
  --from-file ./AGENTS.revised.md --case agents/cases/rule-check.md \
  --scaffold </dev/null >proposal.md
```

Fill in the placeholders after rerunning the cases. Submit with the same slug,
target and cases, drop `--scaffold` and `--from-file`, and redirect the completed
draft to stdin. Supply the writer the same way as for a fact. Use
`--onboarding` for the case-free onboarding path.

To submit directly with `--from-file`, provide the remaining sections on stdin
or as `--failure TEXT`, `--cause TEXT`, `--risk TEXT`, and
`--case-results TEXT`. A heading on stdin takes precedence over the matching
flag. When you use `--from-file`, omit the `## Change` section from stdin.
A `skill:` target uses prose in `## Change` and needs `## Decision`. You can
scaffold it without `--from-file`.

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

Managed recovery queues a conflict alert in the Git directory before resetting the
branch. If it cannot save the alert, sync exits 2 and names the ref that holds the
original commits. Sync sends queued alerts after releasing its lock. If delivery
fails or sync inherited a review lock, a later managed sync tries again.

### Approve proposals automatically

On the machine with the approver key, `knowledge-auto-approve.timer` runs every five minutes,
two minutes after the sync timer. `knowledge-auto-approve` runs `knowledge-review approve` on
each inbox proposal and pushes with `~/.ssh/id_ed25519_knowledge_approver`, or with
`KNOWLEDGE_OWNER_SSH` when set.

A proposal that cannot be applied stays in the inbox and raises one alert. It is retried when the
proposal or its target file changes. A busy lock, a failed sync, or a failed push ends the run,
and the next run tries again. After six consecutive transient failures, the job checks
the remote before marking the proposal refused. If it cannot reach the remote, it tries
again on the next run. The refusal alert asks for manual review. The proposal becomes
eligible for another automatic attempt after 24 hours.
The Git directory tracks refusals in `knowledge-auto-approve.failed` and transient failures
in `knowledge-auto-approve.transient`.

For each pending proposal, the job checks the remote for `Approve <id>` commits after
the Git commit recorded before the attempt. It sends one alert per approval commit,
oldest first. Each alert names the commit, the changed files, and the `git revert`
command. File lists longer than 2,000 characters end with "and more" after that limit.
If an approval commit is dated after the attempt ended, the alert says "Approved,
by hand or automatically". A clock can step back and a rebase can redate a commit.

The job keeps the record in `knowledge-auto-approve.pending` if delivery fails, Git
cannot read the history, or an approval may still reach the remote. That includes a
sixth failed attempt if the push may have landed or the commit is still local.

### Review the day's changes at night

`knowledge-nightly-review.timer` runs `knowledge-nightly-review` at 23:30 local time. It reviews every
commit since the last reviewed one, so the next run covers a late commit or a missed night. The
agent is the one `agent-quota pick --task knowledge-review` names, or Claude without
`agent-quota`. If an agent fails or gives no verdict, the next usable one tries.

The agent has read-only access and works from a change list and a snapshot, never the live
checkout. The report is `~/.local/state/knowledge-review/nightly/<date>.md`. Its first line is
`VERDICT: OK`, `CHECK`, or `REVERT`. The script adds the changed rule and decision files as Git
lists them. The alert carries the verdict and that list. If every agent fails, the command exits
1, raises a critical alert, and keeps the marker, so the next run covers the same commits. The
reasons are in `<date>.err` beside the report.

The job waits up to 120 seconds (`KNOWLEDGE_LOCK_WAIT`) for another sync or review to finish. If the
wait runs out or the sync fails, the verdict is never `OK`. A change that widens what agents may do or
weakens a safety rule is at least `CHECK`, even if it cites an approval the reviewer cannot read.
The reviewer also assigns at least `CHECK` to any flagged change to a rule or decision file. An
unreadable approval for work outside this repo, such as an install, is listed under "Could not check"
and does not change the verdict.

Use `--date YYYY-MM-DD` to review one calendar day without moving the marker. Use `--dry-run` to
write the change list and prompt without running an agent.

Both commands raise alerts through the checkout's
[alert command](../knowledge-server/README.md#configure-managed-sync-and-alerts), then `notify-send`.

### Prefilter changes before review

Run `knowledge-review prefilter --no-sync --keyword --range A..B --json` to
inspect local commits with no sync or semantic request. Choose one of
`--range A..B`, `--since Nd` or `--since REF`, or `--date YYYY-MM-DD` (local
calendar day). The default is `--since 1d`. Without `--no-sync`, the command
runs the normal review sync first. `--top-k N` sets the number of related
facts to look up per changed fact in each search mode. It defaults to 3.
Use 0 to disable related-fact lookup.

The report flags malformed facts, missing sources or cases, possible
conflicts, and supported credential and personal-data patterns. JSON includes
`verdict`, `skip_llm`, changed paths under `categories`, `findings`, and
`related`. Exit 0 means an empty review window or clean fact-only changes.
Exit 1 means findings or non-fact changes need review. Exit 2 means invalid
usage or unavailable settings. Use the report to decide what to inspect.
