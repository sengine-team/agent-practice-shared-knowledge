---
kind: plan
status: active
date: 2026-12-09
last_verified: 2026-12-09
---
# Overnight gardening: agent-practice-shared-knowledge

Repo: `/mnt/work/projects/agent-practice-shared-knowledge`, base `master`. Standing build order
h-20261210-0311-f6e8. The owner is asleep (h-20261210-0312-d65c): never ask the owner; pick the
recommended reversible option, record it, and flag risky items or choices made for the owner in a
`--severity decision` brief titled "Morning review: ..." naming the commit and the exact revert
command. Stop starting work at 02:30 EST. Run gates in the foreground, not in the background.

Branch release/0.1 and its worktree at /mnt/work/projects/agent-knowledge-worktrees/release-0.1
hold the v0.1.5 release waiting for the owner. Do not touch them, and do not tag.

## Run policy

- max_workers: 1
- allow_proposed_research: no
- allow_proposed_up_to_rev: none
- hard_stops: push, tag, release, publish, pkexec, force-push, deleting unmerged branches, live service restarts, release/0.1

## Units

| id | title | modules | depends_on | skeleton | check |
| --- | --- | --- | --- | --- | --- |
| sk-git-clean | Git cleanup with the git-cleanup skill: 21 branches and 6 worktrees today. Reap only fully merged branches and worktrees of finished work, commit unmerged work to its own branch, never delete WIP branches, never touch release/0.1 or its worktree. Evidence: git-cleanup report before and after. | unassigned | - | yes | `just ci` |
| sk-hygiene | Docs hygiene: run agent-practice-docs check and fix its failures; fix any open Sprawl fail; retire stale handoff and plan docs per doc-retirer; fix broken links; trim AGENTS.md and CLAUDE.md bloat with prune-agent-prose. Evidence: agent-practice-docs check and agent-practice-sprawl check output. | unassigned | sk-git-clean | no | `just ci` |

## Complexity budget

| Item | Budget | Planned | Over by | Reason |
|---|---|---|---|---|
| New modules or packages | 0 | 0 | 0 | |
| New external services or daemons | 0 | 0 | 0 | |
| New protocols or wire formats | 0 | 0 | 0 | |
| New abstraction layers or wrappers around a framework | 0 | 0 | 0 | |
| New lines, estimated | 0 | 0 | 0 | cleanup only |

## Library search

not needed: cleanup only, no new code
