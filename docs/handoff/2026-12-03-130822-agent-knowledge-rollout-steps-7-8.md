---
kind: handoff
status: "active"
created: "2026-12-03T13:08:22Z"
created_at: "2026-12-03T13:08:22Z"
owner: "agent:claude"
branch: main
scope: agent-knowledge-rollout
worktree: /mnt/work/projects/agent-practice-shared-knowledge
base_commit: 3cefaef056216638a11186a2138252936fc150aa
supersedes: ""
handoff_reason: stopping
host: claude-code
---
# Agent Knowledge rollout: steps 7 and 8 remain

## Goal

Finish the agent-knowledge rollout in `docs/rollout.md`. Steps 1 to 6 are done. Step 7 (submit the AGENTS.md proposal) and step 8 (backfill `project:` tags) remain. Step 9 (remove backups and superseded worktrees) waits a few days and is not part of this session.

## Done

- Release v0.1.4 cut on branch `release/0.1` (worktree `/mnt/work/projects/agent-knowledge-worktrees/release-0.1`, head 4876ca2). It ports auto-approve, nightly review and owner-ssh (including 061d869) from the common repo onto v0.1.3.
- 0.1.4 installed on all four machines; basement's server hooks and semantic service updated.
- Step 3 and step 6 done on 2026-12-02 with the owner present for YubiKey touches. Common-repo removal commit ad143fd is pushed.
- Proposal text `docs/proposal/agents-md-knowledge-skill.md` finished on `main` with both live case re-runs marked Passed. Case file copied to the common repo as `agents/cases/knowledge-project-scope.md` (commit 73ae7aa).
- Shared facts written as agent:claude, including the new `docgraph-mcp-launcher-orphaned-2026-12-02`.
- The owner approved the agent-knowledge Codex plugin hook with `/hooks` on omarchy-main.

## Not yet done

- Step 7 is blocked on one check: an interactive Codex session must show the SessionStart fact list. The owner has not yet restarted Codex to check. Nothing has been submitted; `knowledge-review list` shows no `agents-md-knowledge-skill` entry and `~/.agents/AGENTS.md` has 0 `using-knowledge` lines.
- Step 8: no project tags backfilled yet. The list is in `docs/backfill.md`.
- `docs/rollout.md` status must be updated on both `main` and `release/0.1` after steps 7 and 8.
- Owner reminder: approve the agent-knowledge Codex hook with `/hooks` on omarchy-basement, legion and asus as well.

## Failed approaches

- Headless `codex exec` in `/mnt/work/projects/agent-practice-docs` answered NONE when asked for the fact list, before and after the `/hooks` approval. Both plugin hooks exit 0 and print the list when run by hand. Five SessionStart hooks run and one fails, unidentified. The `trusted_content_hash` in `~/.codex/config.toml` did not change after approval. Do not conclude from headless runs; use the interactive check.
- `knowledge-remember` has no `--writer` flag in 0.1.4. Set `KNOWLEDGE_WRITER=agent:claude`.
- Running `grok` or `bash` through mise shims has side effects (Grok auto-install, wrapper PATH). Run tests with `mise/shims` stripped from PATH.

## Key decisions

- Release from `release/0.1` built on v0.1.3, not from `main`; `main` is the unreleased 0.2.0 local-first design.
- Grok gets the skill installed with `--trust` (owner's choice).
- Per the runbook: if the interactive Codex session does not show the fact list, stop step 7 and write up the Codex hook problem for the owner. Do not guess an environment variable in code.
- Proposals auto-approve within 5 minutes on omarchy-main, so step 7 is submitted only when every check passes.

## Current state

- `main` clean at 3cefaef apart from this handoff. `release/0.1` worktree clean except an untracked `.env.just` that predates this work.
- Common removal worktree `/home/ntw/machine-configuration-common-knowledge-removal` is clean and pushed. `/home/ntw/machine-configuration-common-agent-knowledge` is kept until step 9.
- `knowledge-review list` also shows an older pending proposal `20261114-omarchy-main-clean-up-build-artifacts-as-you-go`, which auto-approve has not applied. Not investigated.

## Pointers

- `docs/rollout.md` — runbook and "Where the rollout stands"
- `docs/proposal/agents-md-knowledge-skill.md` — step 7 proposal body
- `docs/proposal/knowledge-project-scope.md` — case file
- `docs/backfill.md` — step 8 tag list and the `retag` helper
- `/mnt/work/projects/agent-knowledge-worktrees/release-0.1` — release branch worktree
- `~/.codex/config.toml` — Codex hook trust entries

## Resume steps

1. Ask the owner whether a new interactive `codex --no-daemon` in `/mnt/work/projects/agent-practice-docs` shows "Shared facts for project agent-practice-docs" with the `docgraph-mcp-launcher-orphaned-2026-12-02` line.
2. If yes, run the step 7 submit command from `docs/rollout.md` (writer agent:claude, session `claude-code 8dfd87e3`), confirm with `knowledge-review list`, wait for auto-approve, then check `grep -c using-knowledge ~/.agents/AGENTS.md` on all four machines.
3. If no, stop step 7 and write up the Codex hook findings above for the owner.
4. Step 8: retag each fact in `docs/backfill.md` one at a time, rechecking each; verify with `knowledge-remember index --project <name>`.
5. Update `docs/rollout.md` on both branches and the `agent-knowledge-four-host-client-links` fact.

## Setup & warnings

- Root commands: `pkexec-queued` only, announce the dialog first. A remote-approval request is withdrawn after about 25 s; do not start other owner-key logins while one waits.
- The common repo's `agents/AGENTS.md` is 151 lines and already fails `agents_md_under_120_lines`; the proposal keeps it at 151.
- Follow-ups noted to the owner: auto-approve retries every push failure for about 30 minutes; forward-port the ported tools into `main`'s 0.2.0 design; facts tagged `docgraph-mcp` miss the project boost after the rename.
