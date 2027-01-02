#!/usr/bin/env bash
# shellcheck disable=SC2016 # literal backticks and $1 in expected text
# Behaviour tests for knowledge-sync/bin/knowledge-remember. Each push goes through the real pre-receive hook
# as the agent role, so a file knowledge-remember writes is one the server accepts.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REMEMBER="$ROOT/knowledge-sync/bin/knowledge-remember"

# shellcheck source=tests/test-lib.bash
source "$ROOT/tests/test-lib.bash"
failures=0
new_test_scratch

isolated_git_home
disable_git_maintenance
OWNER_EMAIL='owner@example.invalid'
export GIT_AUTHOR_NAME="Fixture Author" GIT_AUTHOR_EMAIL="$OWNER_EMAIL"
export GIT_COMMITTER_NAME="Fixture Committer" GIT_COMMITTER_EMAIL="$OWNER_EMAIL"
export KNOWLEDGE_HOSTNAME=testhost KNOWLEDGE_HOST=testhost KNOWLEDGE_WRITER=agent:claude
unset KNOWLEDGE_CONFIG KNOWLEDGE_REPO VAULT_WRITER
export XDG_CONFIG_HOME="$HOME/.config" GIT_ALLOW_PROTOCOL=file
# No test reaches the real semantic service; semantic_merges_results uses a fake curl.
export KNOWLEDGE_SEMANTIC_URL=''

server="$scratch/server.git"
A="$scratch/A"
code=0
out=""
today="$(date +%F)"
stamp="$(date +%Y%m%d)"

fresh() {
  if [ ! -d "$scratch/tpl-server.git" ]; then
    reset_managed_fixture "$ROOT" "$server" "$A" "$OWNER_EMAIL"
    git -C "$A" config user.name 'Configured Writer'
    git -C "$A" config user.email "$OWNER_EMAIL"
    mkdir -p "$A/knowledge/facts" "$A/knowledge/inbox" "$A/agents/cases"
    printf -- '---\nkind: fact\nmachine: m1\nchecked: 2026-01-01\n---\nOld fact text.\n' >"$A/knowledge/facts/old-fact.md"
    printf 'case\n' >"$A/agents/cases/a-case.md"
    echo rules >"$A/agents/AGENTS.md"
    commit_fixture "$A" seed
    KNOWLEDGE_ROLE=owner git -C "$A" push -q -u origin main >/dev/null 2>&1
    cp -a "$server" "$scratch/tpl-server.git" && cp -a "$A" "$scratch/tpl-A"
    return
  fi
  rm -rf "$server" "$A" && cp -a "$scratch/tpl-server.git" "$server" && cp -a "$scratch/tpl-A" "$A"
}

run() { # run ARGS... (stdin passes through) -> sets code, out
  capture_cli "$scratch/err" "$REMEMBER" --repo "$A" "$@"
}
agent_push() { KNOWLEDGE_ROLE=agent git -C "$A" push -q origin main >/dev/null 2>&1; }
clean() { [ -z "$(git -C "$A" status --porcelain)" ]; }
commits() { git -C "$A" rev-list --count HEAD; }
fm() { awk -v k="$2" 'NR>1 && $0=="---"{exit} index($0, k": ")==1{print substr($0, length(k)+3)}' "$1"; }
proposal_body() {
  printf '## Change\n```diff\n--- a/agents/AGENTS.md\n+++ b/agents/AGENTS.md\n@@ -1 +1 @@\n-rules\n+better rules\n```\n'
  printf '## Failure\nf\n## Cause\nc\n## Risk\nr\n## Case results\nn\n'
}

fact_new_is_written_committed_and_accepted() {
  run fact new-tool --source 'pacman -Q tool' --no-sync <<<"Tool 1.2 is installed."
  local f="$A/knowledge/facts/new-tool.md"
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} prints path" test "$out" = knowledge/facts/new-tool.md
  check "${FUNCNAME[0]} machine" test "$(fm "$f" machine)" = testhost
  check "${FUNCNAME[0]} checked today" test "$(fm "$f" checked)" = "$today"
  check "${FUNCNAME[0]} writer" test "$(fm "$f" writer)" = agent:claude
  check "${FUNCNAME[0]} source" test "$(fm "$f" source)" = 'pacman -Q tool'
  check "${FUNCNAME[0]} body" grep -qx 'Tool 1.2 is installed.' "$f"
  check "${FUNCNAME[0]} mode 0644" test "$(stat -c %a "$f")" = 644
  check "${FUNCNAME[0]} committed" clean
  check "${FUNCNAME[0]} message" test "$(git -C "$A" log -1 --format=%s)" = 'Fact: Tool 1.2 is installed.'
  check "${FUNCNAME[0]} server accepts" agent_push
}

fact_existing_needs_update() {
  run fact old-fact --no-sync <<<"New text."
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} says exists" grep -q 'Old fact text' "$scratch/err"
  check "${FUNCNAME[0]} unchanged" grep -qx 'Old fact text.' "$A/knowledge/facts/old-fact.md"
  check "${FUNCNAME[0]} no commit" test "$(commits)" -eq 1
}

fact_update_replaces_and_redates() {
  run fact old-fact --update --machine m2 --no-sync <<<"New text."
  local f="$A/knowledge/facts/old-fact.md"
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} body" grep -qx 'New text.' "$f"
  check "${FUNCNAME[0]} old body gone" bash -c '! grep -q "Old fact" "$1"' _ "$f"
  check "${FUNCNAME[0]} redated" test "$(fm "$f" checked)" = "$today"
  check "${FUNCNAME[0]} machine" test "$(fm "$f" machine)" = m2
  check "${FUNCNAME[0]} server accepts" agent_push
}

fact_update_of_missing_refused() {
  run fact nope --update --no-sync <<<"x"
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} no file" test ! -e "$A/knowledge/facts/nope.md"
}

fact_update_preserves_ignored_draft() {
  local path=knowledge/facts/draft.md
  printf '%s\n' "$path" >>"$A/.git/info/exclude"
  printf 'Unpublished draft.\n' >"$A/$path"
  chmod 600 "$A/$path"
  cp "$A/$path" "$scratch/draft-original"
  check "${FUNCNAME[0]} draft is ignored" git -C "$A" check-ignore -q "$path"

  run fact draft --update --no-sync <<<"Replacement text."
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} explains untracked file" grep -q 'not tracked' "$scratch/err"
  check "${FUNCNAME[0]} draft contents preserved" cmp -s "$A/$path" "$scratch/draft-original"
  check "${FUNCNAME[0]} draft mode preserved" test "$(stat -c %a "$A/$path")" = 600
  check "${FUNCNAME[0]} no commit" test "$(commits)" -eq 1
}

fact_update_preserves_tracked_edits() {
  local path=knowledge/facts/old-fact.md
  printf 'Local edit.\n' >>"$A/$path"
  cp "$A/$path" "$scratch/edited-fact"

  run fact old-fact --update --no-sync <<<"Replacement text."
  check "${FUNCNAME[0]} refuses unstaged edit" test "$code" -eq 1
  check "${FUNCNAME[0]} unstaged edit preserved" cmp -s "$A/$path" "$scratch/edited-fact"

  git -C "$A" update-index --assume-unchanged "$path"
  run fact old-fact --update --no-sync <<<"Replacement text."
  check "${FUNCNAME[0]} refuses assume-unchanged edit" test "$code" -eq 1
  check "${FUNCNAME[0]} assume-unchanged edit preserved" cmp -s "$A/$path" "$scratch/edited-fact"

  git -C "$A" update-index --no-assume-unchanged "$path"
  git -C "$A" add -- "$path"
  run fact old-fact --update --no-sync <<<"Replacement text."
  check "${FUNCNAME[0]} refuses staged edit" test "$code" -eq 1
  check "${FUNCNAME[0]} staged edit preserved" test "$(git -C "$A" show ":$path")" = "$(<"$scratch/edited-fact")"
  check "${FUNCNAME[0]} working edit preserved" cmp -s "$A/$path" "$scratch/edited-fact"
  check "${FUNCNAME[0]} no commit" test "$(commits)" -eq 1
}

fact_too_long_leaves_checkout_clean() {
  run fact long --no-sync < <(seq 1 21)
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} names the limit" grep -q 'at most 20' "$scratch/err"
  check "${FUNCNAME[0]} clean, no temp file" clean
  check "${FUNCNAME[0]} no commit" test "$(commits)" -eq 1
}

fact_imperative_body_refused() {
  run fact imperative --no-sync <<<'Do not replay this request.'
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} names the sentence" grep -q 'reader-directed sentence' "$scratch/err"
  check "${FUNCNAME[0]} clean, no temp file" clean
  check "${FUNCNAME[0]} no commit" test "$(commits)" -eq 1
}

fact_descriptive_must_run_use_accepted() {
  run fact descriptive --no-sync <<<'The hook must reject a short token. Agents can run the checker. Use of the old path failed. Run 20261209T063309Z passed.'
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} committed" clean
}

fact_leading_blank_lines_trimmed() {
  run fact trimmed --no-sync < <(printf '\n\n  \nBody line.\n\n\n')
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} body follows frontmatter" \
    test "$(sed -n '7p' "$A/knowledge/facts/trimmed.md")" = 'Body line.'
  check "${FUNCNAME[0]} no trailing blank" test "$(tail -n1 "$A/knowledge/facts/trimmed.md")" = 'Body line.'
}

fact_empty_body_refused() {
  run fact empty --no-sync </dev/null
  check "${FUNCNAME[0]} exit 2" test "$code" -eq 2
}

fact_needs_writer() {
  code=0
  KNOWLEDGE_WRITER='' "$REMEMBER" --repo "$A" fact w1 --no-sync <<<"x" 2>"$scratch/err" || code=$?
  check "${FUNCNAME[0]} exit 2" test "$code" -eq 2
  code=0
  KNOWLEDGE_WRITER='' VAULT_WRITER=agent:codex "$REMEMBER" --repo "$A" fact w2 --no-sync <<<"x" >/dev/null 2>&1 || code=$?
  check "${FUNCNAME[0]} VAULT_WRITER fallback" test "$(fm "$A/knowledge/facts/w2.md" writer)" = agent:codex
  code=0
  KNOWLEDGE_WRITER=me "$REMEMBER" --repo "$A" fact w3 --no-sync <<<"x" 2>/dev/null || code=$?
  check "${FUNCNAME[0]} me refused" test "$code" -eq 2
}

fact_bad_slug_refused() {
  run fact '../agents/AGENTS' --no-sync <<<"x"
  check "${FUNCNAME[0]} exit 2" test "$code" -eq 2
  check "${FUNCNAME[0]} rules untouched" test "$(cat "$A/agents/AGENTS.md")" = rules
}

fact_commits_only_its_file() {
  echo "draft" >"$A/agents/AGENTS.md"
  echo "loose" >"$A/notes.txt"
  run fact only-mine --no-sync <<<"Mine."
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} commit has one file" \
    test "$(git -C "$A" show --name-only --format= HEAD)" = knowledge/facts/only-mine.md
  check "${FUNCNAME[0]} other edits left" test "$(cat "$A/agents/AGENTS.md")" = draft
}

fact_failed_commit_restores_checkout() {
  printf 'staged separately\n' >"$A/notes.txt"
  git -C "$A" add notes.txt
  printf '#!/bin/sh\nexit 1\n' >"$A/.git/hooks/pre-commit"
  chmod +x "$A/.git/hooks/pre-commit"
  local status_before
  status_before="$(git -C "$A" status --porcelain)"

  run fact new-fact --no-sync <<<"New fact text."
  check "${FUNCNAME[0]} creation exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} new file removed" test ! -e "$A/knowledge/facts/new-fact.md"

  run fact old-fact --update --no-sync <<<"Updated text."
  check "${FUNCNAME[0]} update exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} old file restored" grep -qx 'Old fact text.' "$A/knowledge/facts/old-fact.md"
  check "${FUNCNAME[0]} status preserved" test "$(git -C "$A" status --porcelain)" = "$status_before"
  check "${FUNCNAME[0]} no commit" test "$(commits)" -eq 1
}

fact_off_main_refused() {
  git -C "$A" checkout -q -b side
  run fact side-fact --no-sync <<<"x"
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} no file" test ! -e "$A/knowledge/facts/side-fact.md"
}

writes_use_configured_git_identity() {
  local expected="Configured Writer <$OWNER_EMAIL>"
  run fact configured --no-sync <<<"A fact."
  check "fact uses configured identity" test "$(git -C "$A" log -1 --format='%an <%ae>%n%cn <%ce>')" = "$expected"$'\n'"$expected"
  run propose configured --target agents/AGENTS.md --case agents/cases/a-case.md \
    --no-sync < <(proposal_body)
  check "proposal uses configured identity" test "$(git -C "$A" log -1 --format='%an <%ae>%n%cn <%ce>')" = "$expected"$'\n'"$expected"
}

writes_require_configured_git_identity() {
  git -C "$A" config --unset user.email
  run fact missing-identity --no-sync <<<"A fact."
  check "fact refuses environment-only identity" test "$code" -eq 1
  run propose missing-identity --target agents/AGENTS.md --case agents/cases/a-case.md \
    --no-sync < <(proposal_body)
  check "proposal refuses environment-only identity" test "$code" -eq 1
  check "missing identity leaves no commits" test "$(commits)" -eq 1
  check "missing identity leaves clean checkout" clean
}

writes_respect_sync_lock() {
  local lock_fd
  exec {lock_fd}>>"$A/.git/knowledge.lock"
  flock -n "$lock_fd"
  KNOWLEDGE_LOCK_WAIT=0 run fact locked-fact --no-sync <<<"Locked fact text."
  check "${FUNCNAME[0]} fact exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} fact reports busy lock" grep -q 'sync lock is busy' "$scratch/err"
  KNOWLEDGE_LOCK_WAIT=0 run propose locked-proposal --target agents/AGENTS.md --onboarding --no-sync < <(proposal_body)
  check "${FUNCNAME[0]} proposal exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} proposal reports busy lock" grep -q 'sync lock is busy' "$scratch/err"
  exec {lock_fd}>&-
  check "${FUNCNAME[0]} no worktree or index changes" clean
  check "${FUNCNAME[0]} no commit" test "$(commits)" -eq 1
}

writes_preserve_active_merge() {
  local merge_head staged
  git -C "$A" switch -qc side
  printf 'changes from side\n' >"$A/merge-me.txt"
  git -C "$A" add merge-me.txt
  git -C "$A" commit -qm side
  git -C "$A" switch -q main
  git -C "$A" merge -q --no-ff --no-commit side 2>/dev/null
  merge_head="$(<"$A/.git/MERGE_HEAD")"
  staged="$(git -C "$A" diff --cached)"

  run fact merge-fact --no-sync <<<"Text during a merge."
  check "${FUNCNAME[0]} fact exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} fact reports active Git operation" grep -q 'Git operation is already in progress' "$scratch/err"
  check "${FUNCNAME[0]} fact not written" test ! -e "$A/knowledge/facts/merge-fact.md"

  run propose merge-proposal --target agents/AGENTS.md --onboarding --no-sync < <(proposal_body)
  check "${FUNCNAME[0]} proposal exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} proposal reports active Git operation" grep -q 'Git operation is already in progress' "$scratch/err"
  check "${FUNCNAME[0]} proposal not written" test ! -e "$A/knowledge/inbox/$stamp-testhost-merge-proposal.md"
  check "${FUNCNAME[0]} merge metadata preserved" grep -qx "$merge_head" "$A/.git/MERGE_HEAD"
  check "${FUNCNAME[0]} merge staging preserved" test "$(git -C "$A" diff --cached)" = "$staged"
  check "${FUNCNAME[0]} no commit" test "$(commits)" -eq 1
}

propose_writes_inbox_and_is_accepted() {
  run propose better-rules --target agents/AGENTS.md --case agents/cases/a-case.md \
    --session 'claude s1' --no-sync < <(proposal_body)
  local f="$A/knowledge/inbox/$stamp-testhost-better-rules.md"
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} file" test -f "$f"
  check "${FUNCNAME[0]} id" test "$(fm "$f" id)" = "$stamp-testhost-better-rules"
  check "${FUNCNAME[0]} target" test "$(fm "$f" target)" = agents/AGENTS.md
  check "${FUNCNAME[0]} cases" test "$(fm "$f" cases)" = '[agents/cases/a-case.md]'
  check "${FUNCNAME[0]} session" test "$(fm "$f" session)" = 'claude s1'
  check "${FUNCNAME[0]} onboarding" test "$(fm "$f" onboarding)" = false
  check "${FUNCNAME[0]} diff kept" grep -qx '+better rules' "$f"
  check "${FUNCNAME[0]} server accepts" agent_push
}

propose_commits_new_cases_only() {
  printf 'new case\n' >"$A/agents/cases/new-case.md"
  printf 'second case\n' >"$A/agents/cases/second-case.md"
  printf 'other case\n' >"$A/agents/cases/other-case.md"
  printf 'unrelated\n' >"$A/notes.txt"
  git -C "$A" add notes.txt
  run propose with-case --target agents/AGENTS.md --case agents/cases/new-case.md \
    --case agents/cases/a-case.md --case agents/cases/second-case.md --no-sync < <(proposal_body)
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} exact commit paths" test "$(git -C "$A" show --name-only --format= HEAD)" = \
    "$(printf 'agents/cases/new-case.md\nagents/cases/second-case.md\nknowledge/inbox/%s-testhost-with-case.md' "$stamp")"
  check "${FUNCNAME[0]} unrelated staging preserved" test "$(git -C "$A" diff --cached --name-only)" = notes.txt
  check "${FUNCNAME[0]} unrelated case left untracked" test "$(git -C "$A" ls-files --others --exclude-standard)" = agents/cases/other-case.md
  check "${FUNCNAME[0]} server accepts" agent_push
}

propose_refuses_bad_case_paths() {
  local path
  for path in agents/AGENTS.md agents/cases/../AGENTS.md; do
    run propose bad-case --target agents/AGENTS.md --case "$path" --no-sync < <(proposal_body)
    check "${FUNCNAME[0]} $path exit 2" test "$code" -eq 2
  done
  ln -s ../AGENTS.md "$A/agents/cases/link.md"
  run propose bad-case --target agents/AGENTS.md --case agents/cases/link.md --no-sync < <(proposal_body)
  check "${FUNCNAME[0]} symlink exit 2" test "$code" -eq 2
  check "${FUNCNAME[0]} no commit" test "$(commits)" -eq 1
}

propose_refuses_modified_case() {
  printf 'edited case\n' >"$A/agents/cases/a-case.md"
  run propose bad-case --target agents/AGENTS.md --case agents/cases/a-case.md --no-sync < <(proposal_body)
  check "${FUNCNAME[0]} exit 2" test "$code" -eq 2
  check "${FUNCNAME[0]} no commit" test "$(commits)" -eq 1
}

propose_accepts_private_case_permissions() {
  printf 'private case\n' >"$A/agents/cases/private-case.md"
  chmod 600 "$A/agents/cases/private-case.md"
  run propose private-case --target agents/AGENTS.md --case agents/cases/private-case.md --no-sync < <(proposal_body)
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} local permissions preserved" test "$(stat -c %a "$A/agents/cases/private-case.md")" = 600
  check "${FUNCNAME[0]} server accepts" agent_push
}

propose_refuses_executable_case() {
  printf 'executable case\n' >"$A/agents/cases/executable-case.md"
  chmod 755 "$A/agents/cases/executable-case.md"
  run propose executable-case --target agents/AGENTS.md --case agents/cases/executable-case.md --no-sync < <(proposal_body)
  check "${FUNCNAME[0]} exit 2" test "$code" -eq 2
  check "${FUNCNAME[0]} no commit" test "$(commits)" -eq 1
  check "${FUNCNAME[0]} proposal removed" test ! -e "$A/knowledge/inbox/$stamp-testhost-executable-case.md"
  check "${FUNCNAME[0]} case left untracked" test "$(git -C "$A" ls-files --others --exclude-standard)" = agents/cases/executable-case.md
}

propose_failed_commit_preserves_cases_and_staging() {
  printf 'new case\n' >"$A/agents/cases/new-case.md"
  printf 'unrelated\n' >"$A/notes.txt"
  git -C "$A" add agents/cases/new-case.md notes.txt
  local before
  before="$(git -C "$A" status --porcelain)"
  printf '#!/bin/sh\nexit 1\n' >"$A/.git/hooks/pre-commit"
  chmod +x "$A/.git/hooks/pre-commit"
  run propose failed --target agents/AGENTS.md --case agents/cases/new-case.md --no-sync < <(proposal_body)
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} status preserved" test "$(git -C "$A" status --porcelain)" = "$before"
  check "${FUNCNAME[0]} case preserved" test "$(cat "$A/agents/cases/new-case.md")" = 'new case'
  check "${FUNCNAME[0]} no commit" test "$(commits)" -eq 1
  check "${FUNCNAME[0]} no index debris" not compgen -G "$A/.git/knowledge-proposal-index.*"
}

propose_refuses_invalid_change() {
  local body kind
  for kind in prose stale other multiple empty unclosed; do
    case "$kind" in
      prose) body="$(proposal_body | sed '/^```diff$/,/^```$/c\Use better rules.')" ;;
      stale) body="$(proposal_body | sed 's/^-rules$/-old rules/')" ;;
      other) body="$(proposal_body | sed 's@agents/AGENTS.md@agents/cases/a-case.md@g; s/^-rules$/-case/')" ;;
      multiple) body="$(proposal_body | sed '/^```$/i\--- a/agents/cases/a-case.md\n+++ b/agents/cases/a-case.md\n@@ -1 +1 @@\n-case\n+changed')" ;;
      empty) body="$(proposal_body | sed '/^--- a\//,/^+better rules$/d')" ;;
      unclosed) body="$(proposal_body | sed '/^```$/d')" ;;
    esac
    run propose invalid --target agents/AGENTS.md --onboarding --no-sync <<<"$body"
    check "${FUNCNAME[0]} $kind exit 2" test "$code" -eq 2
    check "${FUNCNAME[0]} $kind checkout clean" clean
  done
}

propose_skill_allows_prose() {
  run propose skill-change --target skill:repo:SKILL.md --onboarding --no-sync \
    < <(proposal_body | sed '/^```diff$/,/^```$/c\Use better rules.'; printf '## Decision\nUse better rules.\n')
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} server accepts" agent_push
}

propose_skill_refuses_empty_decision() {
  run propose empty-decision --target skill:repo:SKILL.md --onboarding --no-sync \
    < <(proposal_body; printf '## Decision\n\n')
  check "${FUNCNAME[0]} exit 2" test "$code" -eq 2
  check "${FUNCNAME[0]} checkout clean" clean
}

propose_needs_sections_and_cases() {
  run propose p1 --target agents/AGENTS.md --onboarding --no-sync <<<"## Change"
  check "${FUNCNAME[0]} missing sections exit 1" test "$code" -eq 1
  run propose p2 --target agents/AGENTS.md --no-sync < <(proposal_body)
  check "${FUNCNAME[0]} no case exit 2" test "$code" -eq 2
  run propose p3 --target agents/AGENTS.md --case agents/cases/missing.md --no-sync < <(proposal_body)
  check "${FUNCNAME[0]} missing case exit 1" test "$code" -eq 1
  run propose p4 --target README.md --onboarding --no-sync < <(proposal_body)
  check "${FUNCNAME[0]} bad target exit 2" test "$code" -eq 2
  run propose p5 --target skill:repo:SKILL.md --onboarding --no-sync < <(proposal_body)
  check "${FUNCNAME[0]} skill needs Decision" test "$code" -eq 1
  check "${FUNCNAME[0]} nothing written" clean
}

search_and_index() {
  "$REMEMBER" --repo "$A" fact gpu-card --no-sync <<<"The GPU is an RTX 5070 Ti." >/dev/null 2>&1
  "$REMEMBER" --repo "$A" fact gpu-driver --no-sync <<<"The GPU driver is nvidia-open." >/dev/null 2>&1
  run search gpu rtx
  check "${FUNCNAME[0]} best match first" test "$(head -n1 <<<"$out")" = 'gpu-card: The GPU is an RTX 5070 Ti.'
  check "${FUNCNAME[0]} partial match listed" grep -qx 'gpu-driver: The GPU driver is nvidia-open.' <<<"$out"
  run search drivers
  check "${FUNCNAME[0]} stemming" test "$out" = 'gpu-driver: The GPU driver is nvidia-open.'
  run search 'say "hi"' "it's"
  check "${FUNCNAME[0]} quotes in terms are safe" test "$code" -eq 0
  run search nothing-like-this
  check "${FUNCNAME[0]} no match exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} index kept out of git" clean
  check "${FUNCNAME[0]} index in git dir" test -s "$A/.git/knowledge-search.sqlite"
  "$REMEMBER" --repo "$A" fact zebra-tool --no-sync <<<"Zebra 2 is installed." >/dev/null 2>&1
  run search zebra
  check "${FUNCNAME[0]} index rebuilt after a new fact" test "$out" = 'zebra-tool: Zebra 2 is installed.'
  run index
  check "${FUNCNAME[0]} index lists all" test "$(wc -l <<<"$out")" -eq 4
  mkdir -p "$scratch/nosql"
  printf '#!/bin/sh\nexit 1\n' >"$scratch/nosql/sqlite3"
  chmod +x "$scratch/nosql/sqlite3"
  PATH="$scratch/nosql:$PATH" capture_cli /dev/null "$REMEMBER" --repo "$A" search gpu rtx
  check "${FUNCNAME[0]} grep fallback needs every term" test "$out" = 'gpu-card: The GPU is an RTX 5070 Ti.'
}

semantic_merges_results() {
  "$REMEMBER" --repo "$A" fact gpu-card --no-sync <<<"The GPU is an RTX 5070 Ti with 16 GB." >/dev/null 2>&1
  "$REMEMBER" --repo "$A" fact zebra-tool --no-sync <<<"Zebra 2 is installed." >/dev/null 2>&1
  local bin="$scratch/fakecurl"
  mkdir -p "$bin"
  # The fake service finds gpu-card for a query no keyword matches, plus a weak hit below the minimum.
  cat >"$bin/curl" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_CURL_LOG"
printf '{"commit":"x","model":"m","results":[{"slug":"gpu-card","first":"The GPU is an RTX 5070 Ti with 16 GB.","score":0.71},{"slug":"zebra-tool","first":"Zebra 2 is installed.","score":0.31}]}\n'
FAKE
  chmod +x "$bin/curl"
  export FAKE_CURL_LOG="$scratch/curl.log"
  : >"$FAKE_CURL_LOG"
  PATH="$bin:$PATH" KNOWLEDGE_SEMANTIC_URL=http://fake:1 \
    capture_cli /dev/null "$REMEMBER" --repo "$A" search graphics card memory
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} semantic hit listed" test "$(head -n1 <<<"$out")" = 'gpu-card: The GPU is an RTX 5070 Ti with 16 GB.'
  # shellcheck disable=SC2016 # $1 expands in the child shell
  check "${FUNCNAME[0]} weak hit dropped" bash -c '! grep -q zebra <<<"$1"' _ "$out"
  check "${FUNCNAME[0]} query sent url-encoded" grep -q -- '--data-urlencode q=graphics card memory' "$FAKE_CURL_LOG"
  # A fact found by both searches is listed once.
  out="$(PATH="$bin:$PATH" KNOWLEDGE_SEMANTIC_URL=http://fake:1 "$REMEMBER" --repo "$A" search gpu 2>/dev/null)"
  check "${FUNCNAME[0]} no duplicates" test "$(grep -c '^gpu-card:' <<<"$out")" -eq 1
  : >"$FAKE_CURL_LOG"
  out="$(PATH="$bin:$PATH" KNOWLEDGE_SEMANTIC_URL=http://fake:1 "$REMEMBER" --repo "$A" search --keyword graphics 2>/dev/null)"
  check "${FUNCNAME[0]} --keyword skips the service" test ! -s "$FAKE_CURL_LOG"
  # An unreachable service falls back to keyword results.
  printf '#!/usr/bin/env bash\nexit 7\n' >"$bin/curl"
  out="$(PATH="$bin:$PATH" KNOWLEDGE_SEMANTIC_URL=http://fake:1 "$REMEMBER" --repo "$A" search zebra 2>/dev/null)"
  check "${FUNCNAME[0]} falls back to keywords" test "$out" = 'zebra-tool: Zebra 2 is installed.'
}

help_prints_whole_header() {
  run --help
  check "${FUNCNAME[0]} usage" grep -q '^Usage: knowledge-remember' <<<"$out"
  check "${FUNCNAME[0]} environment" grep -q '^Environment:' <<<"$out"
  check "${FUNCNAME[0]} no code" bash -c '! grep -q "set -euo" <<<"$1"' _ "$out"
}

fake_xai="xa""i-$(printf 'b%.0s' {1..44})"
fact_with_secret_refused() {
  run fact leaky --no-sync <<<"The key is $fake_xai."
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} names the kind" grep -q 'looks like a xAI key' "$scratch/err"
  # shellcheck disable=SC2016 # $1 and $2 expand in the child shell
  check "${FUNCNAME[0]} does not echo it" bash -c '! grep -qF -- "$1" "$2"' _ "$fake_xai" "$scratch/err"
  check "${FUNCNAME[0]} clean" clean
}

propose_with_secret_refused() {
  run propose leaky --target agents/AGENTS.md --onboarding --no-sync < <(proposal_body; echo "api_key=$fake_xai")
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} clean" clean
}

run_in() { # run_in DIR ARGS... (stdin passes through) -> run from DIR
  local d="$1"
  shift
  code=0
  out="$(cd "$d" && "$REMEMBER" --repo "$A" "$@" 2>"$scratch/err")" || code=$?
}
caller_repo() { # caller_repo -> creates $scratch/demo-proj (a git repo with one commit)
  if [ ! -d "$scratch/tpl-demo" ]; then
    git init -q -b main "$scratch/tpl-demo" && git -C "$scratch/tpl-demo" commit -q --allow-empty -m init
  fi
  rm -rf "$scratch/demo-proj" "$scratch/wt-other" "$scratch/plain" && cp -a "$scratch/tpl-demo" "$scratch/demo-proj" && mkdir -p "$scratch/plain"
}

fact_no_flag_has_no_project() {
  run fact no-proj --no-sync <<<"Plain."
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} no project line" bash -c '! grep -q "^scope:" "$1"' _ "$A/knowledge/facts/no-proj.md"
}

fact_project_name() {
  run fact has-proj --project demo-proj --no-sync <<<"Tagged."
  local f="$A/knowledge/facts/has-proj.md"
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} project" test "$(fm "$f" scope)" = project:demo-proj
  check "${FUNCNAME[0]} after writer, before source" bash -c \
    'grep -n "^writer:\|^scope:" "$1" | cut -d: -f2 | paste -sd, | grep -qx "writer,scope"' _ "$f"
  check "${FUNCNAME[0]} server accepts" agent_push
}

fact_project_with_source_orders_keys() {
  run fact ordered --project demo-proj --source 'cmd' --no-sync <<<"Tagged."
  local f="$A/knowledge/facts/ordered.md"
  check "${FUNCNAME[0]} order" test "$(grep -n '^scope:\|^source:' "$f" | cut -d: -f2 | paste -sd,)" = scope,source
  check "${FUNCNAME[0]} server accepts" agent_push
}

fact_project_dot() {
  caller_repo
  run_in "$scratch/demo-proj" fact dot-proj --project . --no-sync <<<"Dot."
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} project" test "$(fm "$A/knowledge/facts/dot-proj.md" scope)" = project:demo-proj
  check "${FUNCNAME[0]} server accepts" agent_push
}

fact_project_dot_in_worktree() {
  caller_repo
  git -C "$scratch/demo-proj" worktree add -q -b other "$scratch/wt-other"
  run_in "$scratch/wt-other" fact wt-proj --project . --no-sync <<<"Worktree."
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} project" test "$(fm "$A/knowledge/facts/wt-proj.md" scope)" = project:demo-proj
  check "${FUNCNAME[0]} server accepts" agent_push
}

fact_project_dot_outside_git() {
  caller_repo
  run_in "$scratch/plain" fact out-proj --project . --no-sync <<<"Outside."
  check "${FUNCNAME[0]} exit 2" test "$code" -eq 2
  check "${FUNCNAME[0]} no file" test ! -e "$A/knowledge/facts/out-proj.md"
}

fact_project_bad_name() {
  local bad
  for bad in 'a b' '-x' '../x' 'a/b' ''; do
    run fact bad-proj --project "$bad" --no-sync <<<"Bad."
    check "${FUNCNAME[0]} exit 2 for '$bad'" test "$code" -eq 2
  done
  check "${FUNCNAME[0]} no file" test ! -e "$A/knowledge/facts/bad-proj.md"
  run fact bad-proj --project "$(printf 'a%.0s' {1..101})" --no-sync <<<"Bad."
  check "${FUNCNAME[0]} exit 2 for 101 chars" test "$code" -eq 2
  run fact under-proj --project _dc-foo --no-sync <<<"Underscore."
  check "${FUNCNAME[0]} leading underscore ok" test "$code" -eq 0
  check "${FUNCNAME[0]} clean" clean
}

fact_project_and_no_project() {
  run fact both-proj --project demo-proj --no-project --no-sync <<<"Both."
  check "${FUNCNAME[0]} exit 2" test "$code" -eq 2
  run fact both-proj --no-project --project demo-proj --no-sync <<<"Both."
  check "${FUNCNAME[0]} exit 2 reversed" test "$code" -eq 2
  check "${FUNCNAME[0]} no file" test ! -e "$A/knowledge/facts/both-proj.md"
}

typed_scope_lifecycle() {
  local path="$A/knowledge/facts/tagged.md"
  run fact tagged --scope team:Demo --no-sync <<<"Widget."
  check "typed scope written" grep -Fxq 'scope: team:Demo' "$path"
  run fact tagged --update --no-project --no-sync <<<"Updated widget."
  check "project-only clear keeps team" grep -Fxq 'scope: team:Demo' "$path"
  run fact same-name --project Demo --no-sync <<<"Other widget."
  run index --scope team:Demo
  check "index matches both kind and name" test "$out" = 'tagged [team:Demo]: Updated widget.'
  run index --scope team:demo
  check "scope case matters" test -z "$out"
  run search --scope team:Demo widget
  check "typed scope leads" test "$(first_slug)" = tagged
  check "project result retained" grep -Fqx 'same-name [Demo]: Other widget.' <<<"$out"
  run fact tagged --update --scope topic:Backups --no-sync <<<"Retagged."
  check "scope replaced" grep -Fxq 'scope: topic:Backups' "$path"
  run fact tagged --update --no-scope --no-sync <<<"Cleared."
  check "scope cleared" test -z "$(fm "$path" scope)"
}

scope_selector_conflicts() {
  local selector args=()
  for selector in '--scope team:x --project x' '--scope team:x --scope team:x' \
    '--no-project --no-scope' '--no-scope --no-scope' '--project x --project y'; do
    read -ra args <<<"$selector"
    run fact bad "${args[@]}" --no-sync <<<"Conflict."
    check "reject $selector on fact" test "$code" -eq 2
  done
  for selector in '--scope team:x --project x' '--scope team:x --scope team:x'; do
    read -ra args <<<"$selector"
    run index "${args[@]}"
    check "reject $selector on index" test "$code" -eq 2
    run search "${args[@]}" widget
    check "reject $selector on search" test "$code" -eq 2
  done
  run search --scope team:x --all widget
  check "reject scope with all" test "$code" -eq 2
}

update_setup() { # update_setup -> upd fact tagged demo-proj, pushed
  run fact upd --project demo-proj --no-sync <<<"First."
  agent_push
}

update_keeps_project() {
  update_setup
  run fact upd --update --no-sync <<<"Second."
  local f="$A/knowledge/facts/upd.md"
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} kept" test "$(fm "$f" scope)" = project:demo-proj
  check "${FUNCNAME[0]} body" grep -qx 'Second.' "$f"
  check "${FUNCNAME[0]} server accepts" agent_push
}

update_no_project_drops_it() {
  update_setup
  run fact upd --update --no-project --no-sync <<<"Second."
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} dropped" bash -c '! grep -q "^scope:" "$1"' _ "$A/knowledge/facts/upd.md"
  check "${FUNCNAME[0]} server accepts" agent_push
}

update_project_replaces_it() {
  update_setup
  run fact upd --update --project other-proj --no-sync <<<"Second."
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} replaced" test "$(fm "$A/knowledge/facts/upd.md" scope)" = project:other-proj
  check "${FUNCNAME[0]} one line" test "$(grep -c '^scope:' "$A/knowledge/facts/upd.md")" -eq 1
  check "${FUNCNAME[0]} server accepts" agent_push
}

mkf_file() { # mkf_file SLUG PROJECT|- TEXT -> write a valid fact file without committing
  local scope=""
  [ "$2" = - ] || scope=$'\n'"scope: project:$2"
  printf -- '---\nkind: fact\nmachine: testhost\nchecked: %s\nwriter: agent:claude%s\n---\n%s\n' "$today" "$scope" "$3" >"$A/knowledge/facts/$1.md"
}
mkf() { mkf_file "$@" && commit_fixture "$A" "Fact: $1"; }

first_slug() { head -n1 <<<"$out" | sed 's/[ :].*//'; }

boost_pair() {
  mkf_file widget-alpha - "Widget alpha is the plain one."
  mkf_file zeta-note p "A longer note that mentions widget once among many other words here."
  commit_fixture "$A" facts
}

# grep_order -> a directory whose sqlite3 always fails, so keyword search falls back to grep in
# name order. Tests that assert an order use it, so they do not depend on FTS5 ranking:
# widget-alpha sorts before wt-note and zeta-note.
grep_order() {
  mkdir -p "$scratch/grep-order"
  printf '#!/bin/sh\nexit 1\n' >"$scratch/grep-order/sqlite3"
  chmod +x "$scratch/grep-order/sqlite3"
  printf '%s\n' "$scratch/grep-order"
}

search_boost_first() {
  local PATH="$PATH"
  PATH="$(grep_order):$PATH"
  boost_pair
  run search --project p widget
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} tagged first" test "$(head -n1 <<<"$out")" = 'zeta-note [p]: A longer note that mentions widget once among many other words here.'
  check "${FUNCNAME[0]} untagged still listed" grep -qx 'widget-alpha: Widget alpha is the plain one.' <<<"$out"
}

search_all_no_boost() {
  local PATH="$PATH"
  PATH="$(grep_order):$PATH"
  boost_pair
  run search --all widget
  check "${FUNCNAME[0]} order unchanged" test "$(head -n1 <<<"$out")" = 'widget-alpha: Widget alpha is the plain one.'
  check "${FUNCNAME[0]} tag still shown" grep -q '^zeta-note \[p\]: ' <<<"$out"
  mkdir -p "$scratch/plain"
  run_in "$scratch/plain" search widget
  check "${FUNCNAME[0]} no project means no boost" test "$(head -n1 <<<"$out")" = 'widget-alpha: Widget alpha is the plain one.'
}

search_boost_never_hides() {
  local i n
  for i in $(seq -w 1 25); do mkf_file "gizmo-$i" - "Gizmo gizmo number $i."; done
  mkf_file tag-one p "Tagged note one with a gizmo among many many other words in it."
  mkf_file tag-two p "Tagged note two with a gizmo among many many other words in it."
  commit_fixture "$A" facts
  run search --all gizmo
  check "${FUNCNAME[0]} unboosted prints 20" test "$(wc -l <<<"$out")" -eq 20
  cp /dev/null "$scratch/all20"
  printf '%s\n' "$out" >"$scratch/all20"
  run search --project p gizmo
  n="$(wc -l <<<"$out")"
  check "${FUNCNAME[0]} boosted prints 22" test "$n" -eq 22
  check "${FUNCNAME[0]} tagged first" test "$(head -n2 <<<"$out" | cut -d' ' -f1 | paste -sd,)" = tag-one,tag-two
  check "${FUNCNAME[0]} every unboosted line still printed" bash -c '! grep -vxFf <(printf "%s\n" "$1") "$2" | grep -q .' _ "$out" "$scratch/all20"
}

search_default_project_from_cwd() {
  local PATH="$PATH"
  PATH="$(grep_order):$PATH"
  boost_pair
  caller_repo
  git -C "$scratch/demo-proj" worktree add -q -b wtb "$scratch/wt-other"
  mkf wt-note demo-proj "Widget mentioned in a tagged note, longer, with many other words here too, and then some more words."
  run_in "$scratch/demo-proj" search widget
  check "${FUNCNAME[0]} boosted by cwd project" test "$(first_slug)" = wt-note
  run_in "$scratch/wt-other" search widget
  check "${FUNCNAME[0]} worktree resolves to main checkout" test "$(first_slug)" = wt-note
  run_in "$scratch/demo-proj" search --all widget
  check "${FUNCNAME[0]} --all turns it off" test "$(first_slug)" = widget-alpha
}

search_bad_project_name() {
  local PATH="$PATH"
  PATH="$(grep_order):$PATH"
  boost_pair
  run search --project 'a b' widget
  check "${FUNCNAME[0]} --project bad exit 2" test "$code" -eq 2
  mkdir -p "$scratch/bad dir"
  git init -q -b main "$scratch/bad dir/x y"
  run_in "$scratch/bad dir/x y" search widget
  check "${FUNCNAME[0]} bad cwd project: no error" test "$code" -eq 0
  check "${FUNCNAME[0]} bad cwd project: no boost" test "$(first_slug)" = widget-alpha
}

search_shows_project_tag() {
  mkf tagged-one p "Tagged marker text."
  mkf plain-one - "Plain marker text."
  run search marker
  check "${FUNCNAME[0]} tag" grep -qx 'tagged-one \[p\]: Tagged marker text.' <<<"$out"
  check "${FUNCNAME[0]} no tag" grep -qx 'plain-one: Plain marker text.' <<<"$out"
}

search_line_with_colon_and_bracket() {
  mkf odd-one p "Note: see [1]: the thing."
  run search --project p thing
  check "${FUNCNAME[0]} line intact" test "$out" = 'odd-one [p]: Note: see [1]: the thing.'
}

fake_semantic_curl() { # fake_semantic_curl DIR -> a curl in DIR that logs its arguments and mimics the service
  # Unboosted: u21..u30. With project=p the service puts p01..p10 first, as index.search does.
  mkdir -p "$1"
  cat >"$1/curl" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_CURL_LOG"
u="" p=""
for i in $(seq -w 21 30); do u="$u{\"slug\":\"u$i\",\"first\":\"Semantic only fact $i.\",\"score\":0.9},"; done
for i in $(seq -w 1 10); do p="$p{\"slug\":\"p$i\",\"first\":\"Project fact $i.\",\"score\":0.8},"; done
if [[ "$*" == *project=p* ]]; then r="$p$u"; else r="$u"; fi
printf '{"results":[%s]}\n' "${r%,}"
FAKE
  chmod +x "$1/curl"
}

run_semantic() { # run_semantic ARGS... -> like run, with the fake semantic curl on PATH
  PATH="$scratch/fakesem:$PATH" KNOWLEDGE_SEMANTIC_URL=http://fake:1 run "$@"
}

semantic_never_gets_project_param() {
  boost_pair
  fake_semantic_curl "$scratch/fakesem"
  export FAKE_CURL_LOG="$scratch/curl2.log"
  : >"$FAKE_CURL_LOG"
  run_semantic search --project p widget
  check "${FUNCNAME[0]} service called" grep -q -- 'q=widget' "$FAKE_CURL_LOG"
  run_semantic search --scope team:p widget
  run_semantic search --all widget
  caller_repo
  PATH="$scratch/fakesem:$PATH" KNOWLEDGE_SEMANTIC_URL=http://fake:1 run_in "$scratch/demo-proj" search widget
  check "${FUNCNAME[0]} four calls" test "$(grep -c 'q=widget' "$FAKE_CURL_LOG")" -eq 4
  check "${FUNCNAME[0]} scope selectors never sent" bash -c '! grep -Eq "(project|scope)=" "$1"' _ "$FAKE_CURL_LOG"
}

search_boost_never_hides_with_semantic() {
  local i n
  # Keyword matches: ten untagged and three p-tagged. Semantic-only: ten untagged and three
  # p-tagged facts that do not contain the term, which only the fake service returns.
  for i in $(seq -w 1 10); do mkf_file "u$i" - "Zeta keyword fact $i."; done
  for i in $(seq -w 1 3); do mkf_file "p$i" p "Zeta project fact $i."; done
  for i in $(seq -w 21 30); do mkf_file "u$i" - "Semantic only fact $i."; done
  for i in $(seq -w 21 23); do mkf_file "p$i" p "Semantic project fact $i."; done
  commit_fixture "$A" facts
  mkdir -p "$scratch/fakesem2"
  cat >"$scratch/fakesem2/curl" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_CURL_LOG"
r=""
for i in $(seq -w 21 30); do r="$r{\"slug\":\"u$i\",\"first\":\"Semantic only fact $i.\",\"score\":0.9},"; done
for i in $(seq -w 21 23); do r="$r{\"slug\":\"p$i\",\"first\":\"Semantic project fact $i.\",\"score\":0.8},"; done
printf '{"results":[%s]}\n' "${r%,}"
FAKE
  chmod +x "$scratch/fakesem2/curl"
  export FAKE_CURL_LOG="$scratch/curl3.log"
  : >"$FAKE_CURL_LOG"
  PATH="$scratch/fakesem2:$PATH" KNOWLEDGE_SEMANTIC_URL=http://fake:1 run search --all zeta
  check "${FUNCNAME[0]} --all exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} --all has semantic-only facts" grep -qx 'u21: Semantic only fact 21.' <<<"$out"
  printf '%s\n' "$out" >"$scratch/all-sem"
  PATH="$scratch/fakesem2:$PATH" KNOWLEDGE_SEMANTIC_URL=http://fake:1 run search --project p zeta
  check "${FUNCNAME[0]} --project exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} every --all line still printed" \
    bash -c '! grep -vxFf <(printf "%s\n" "$1") "$2" | grep -q .' _ "$out" "$scratch/all-sem"
  n="$(count_matches ' \[p\]: ' <<<"$out")"
  check "${FUNCNAME[0]} p-tagged lines present" test "$n" -ge 1
  check "${FUNCNAME[0]} semantic-only p fact present" grep -q '^p21 \[p\]: ' <<<"$out"
  check "${FUNCNAME[0]} p-tagged lines come first" test "$(head -n "$n" <<<"$out" | grep -c ' \[p\]: ')" -eq "$n"
  check "${FUNCNAME[0]} service never got project=" bash -c '! grep -q project= "$1"' _ "$FAKE_CURL_LOG"
  check "${FUNCNAME[0]} service was called" grep -q 'q=zeta' "$FAKE_CURL_LOG"
}

# The boost on the FTS5 path (no grep_order), asserted without relying on ranking.
fts5_available() {
  command -v sqlite3 >/dev/null 2>&1 &&
    sqlite3 :memory: 'create virtual table t using fts5(x);' >/dev/null 2>&1
}

search_discards_restored_fact_edits() {
  if ! fts5_available; then
    printf 'skip - %s: sqlite3 with FTS5 is not available\n' "${FUNCNAME[0]}"
    return 0
  fi
  run search --keyword old unmatched
  check "${FUNCNAME[0]} initial FTS match" test "$out" = 'old-fact: Old fact text.'
  cp "$A/.git/knowledge-search.sqlite" "$scratch/clean-index"
  printf 'Discarded draft.\n' >"$A/knowledge/facts/old-fact.md"

  run search --keyword discarded unmatched
  check "${FUNCNAME[0]} dirty FTS match" test "$out" = 'old-fact: Discarded draft.'
  check "${FUNCNAME[0]} clean cache preserved" cmp -s "$A/.git/knowledge-search.sqlite" "$scratch/clean-index"
  git -C "$A" restore -- knowledge/facts/old-fact.md
  run search --keyword discarded
  check "${FUNCNAME[0]} discarded text gone" test -z "$out"
  run search --keyword old unmatched
  check "${FUNCNAME[0]} restored text returns" test "$out" = 'old-fact: Old fact text.'
}

search_includes_ignored_draft_until_removed() {
  if ! fts5_available; then
    printf 'skip - %s: sqlite3 with FTS5 is not available\n' "${FUNCNAME[0]}"
    return 0
  fi
  run search --keyword old
  local path=knowledge/facts/draft.md
  printf '%s\n' "$path" >>"$A/.git/info/exclude"
  printf 'Untracked draft.\n' >"$A/$path"

  run search --keyword untracked unmatched
  check "${FUNCNAME[0]} ignored FTS match" test "$out" = 'draft: Untracked draft.'
  rm -- "$A/$path"
  run search --keyword untracked
  check "${FUNCNAME[0]} removed draft gone" test -z "$out"
}

search_rebuilds_legacy_fts_cache() {
  if ! fts5_available; then
    printf 'skip - %s: sqlite3 with FTS5 is not available\n' "${FUNCNAME[0]}"
    return 0
  fi
  local head
  head="$(git -C "$A" rev-parse HEAD)"
  sqlite3 "$A/.git/knowledge-search.sqlite" <<SQL
create virtual table facts using fts5(slug, body, first unindexed, tokenize='porter unicode61');
create table meta (key text primary key, value text);
insert into meta values ('commit', '$head');
insert into facts values ('old fact', 'Discarded draft.', 'old-fact: Discarded draft.');
SQL
  run search --keyword discarded
  check "${FUNCNAME[0]} legacy stale text gone" test -z "$out"
  run search --keyword old unmatched
  check "${FUNCNAME[0]} current text indexed" test "$out" = 'old-fact: Old fact text.'
}

search_boost_on_fts5_path() {
  local i n
  if ! fts5_available; then
    printf 'skip - %s: sqlite3 with FTS5 is not available\n' "${FUNCNAME[0]}"
    return 0
  fi
  for i in $(seq -w 1 12); do mkf_file "plain-$i" - "Quartz note $i."; done
  for i in $(seq -w 1 3); do mkf_file "tagged-$i" p "Quartz tagged note $i with a good deal of extra filler words in the body."; done
  commit_fixture "$A" facts
  run search --all quartz
  check "${FUNCNAME[0]} --all exit 0" test "$code" -eq 0
  printf '%s\n' "$out" >"$scratch/fts-all"
  run search --project p quartz
  check "${FUNCNAME[0]} --project exit 0" test "$code" -eq 0
  n="$(count_matches ' \[p\]: ' <<<"$out")"
  check "${FUNCNAME[0]} p-tagged lines present" test "$n" -ge 1
  check "${FUNCNAME[0]} p-tagged lines come first" test "$(head -n "$n" <<<"$out" | grep -c ' \[p\]: ')" -eq "$n"
  check "${FUNCNAME[0]} every --all line still printed" \
    bash -c '! grep -vxFf <(printf "%s\n" "$1") "$2" | grep -q .' _ "$out" "$scratch/fts-all"
}

semantic_slug_traversal_skipped() {
  mkf good-one - "Good one marker."
  mkdir -p "$scratch/fakebad"
  cat >"$scratch/fakebad/curl" <<'FAKE'
#!/usr/bin/env bash
printf '{"results":[{"slug":"../../etc/x","first":"evil","score":0.9},{"slug":"good-one","first":"Good one marker.","score":0.8}]}\n'
FAKE
  chmod +x "$scratch/fakebad/curl"
  PATH="$scratch/fakebad:$PATH" KNOWLEDGE_SEMANTIC_URL=http://fake:1 run search --all marker
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} valid one printed" grep -qx 'good-one: Good one marker.' <<<"$out"
  check "${FUNCNAME[0]} bad slug not printed" bash -c '! grep -q evil <<<"$1"' _ "$out"
  check "${FUNCNAME[0]} only one line" test "$(wc -l <<<"$out")" -eq 1
}

project_value_trimmed_like_fact_check() {
  printf -- '---\nkind: fact\nmachine: m1\nchecked: 2026-01-01\nproject:p\n---\nTight marker.\n' \
    >"$A/knowledge/facts/tight.md"
  printf -- '---\nkind: fact\nmachine: m1\nchecked: 2026-01-01\nproject:   p  \n---\nPadded marker.\n' \
    >"$A/knowledge/facts/padded.md"
  git -C "$A" add -A
  git -C "$A" commit -q -m odd-spacing
  check "${FUNCNAME[0]} server accepts both" agent_push
  run index --project p
  check "${FUNCNAME[0]} index finds both" test "$(wc -l <<<"$out")" -eq 2
  check "${FUNCNAME[0]} tight tag" grep -qx 'tight \[p\]: Tight marker.' <<<"$out"
  check "${FUNCNAME[0]} padded tag" grep -qx 'padded \[p\]: Padded marker.' <<<"$out"
  run search --project p marker
  check "${FUNCNAME[0]} search tags both" test "$(grep -c ' \[p\]: ' <<<"$out")" -eq 2
  run fact padded --update --no-sync <<<"Padded again."
  check "${FUNCNAME[0]} update exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} update keeps trimmed project" test "$(fm "$A/knowledge/facts/padded.md" scope)" = project:p
}

index_project_filter() {
  mkf in-p p "In project."
  mkf not-p - "Not in project."
  run index --project p
  check "${FUNCNAME[0]} only that project" test "$out" = 'in-p [p]: In project.'
  run index
  check "${FUNCNAME[0]} no filter lists all" test "$(wc -l <<<"$out")" -eq 3
  check "${FUNCNAME[0]} no filter tags tagged facts" grep -qx 'in-p \[p\]: In project.' <<<"$out"
  check "${FUNCNAME[0]} no filter leaves untagged alone" grep -qx 'not-p: Not in project.' <<<"$out"
  run index --project 'a b'
  check "${FUNCNAME[0]} bad project exit 2" test "$code" -eq 2
}

index_bounded_default_and_flags() {
  local i long_body
  for i in $(seq -w 1 6); do mkf_file "idx-$i" p "Scoped index fact $i."; done
  for i in $(seq -w 7 30); do mkf_file "idx-$i" - "Plain index fact $i."; done
  long_body="$(printf 'L%.0s' $(seq 1 250))"
  mkf_file aaa-long - "$long_body"
  commit_fixture "$A" facts
  printf 'Not a fact.\n' >"$A/knowledge/facts/README.md"
  run index
  check "${FUNCNAME[0]} default exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} default prints 25 facts plus footer" test "$(wc -l <<<"$out")" -eq 26
  check "${FUNCNAME[0]} non-slug README skipped from total" \
    grep -Fq '... showing 25 of 32 facts (filter with --project NAME or --scope KIND:NAME, or pass --all / --limit 0)' <<<"$(tail -n1 <<<"$out")"
  check "${FUNCNAME[0]} long line capped at 200 chars" test "$(head -n1 <<<"$out" | wc -m)" -eq 201
  check "${FUNCNAME[0]} long line ends with ellipsis" grep -Eq '\.\.\.$' <<<"$(head -n1 <<<"$out")"
  run index --limit 5
  check "${FUNCNAME[0]} explicit limit prints 5 plus footer" test "$(wc -l <<<"$out")" -eq 6
  check "${FUNCNAME[0]} explicit limit footer" grep -Fq '... showing 5 of 32 facts' <<<"$(tail -n1 <<<"$out")"
  run index --all
  check "${FUNCNAME[0]} --all prints all 32 without footer" test "$(wc -l <<<"$out")" -eq 32
  check "${FUNCNAME[0]} --all has no footer" bash -c '! grep -q "^\\.\\.\\. showing" <<<"$1"' _ "$out"
  run index --limit 0
  check "${FUNCNAME[0]} --limit 0 prints all 32 without footer" test "$(wc -l <<<"$out")" -eq 32
  run index --project p --limit 3
  check "${FUNCNAME[0]} scoped limit prints 3 plus footer" test "$(wc -l <<<"$out")" -eq 4
  check "${FUNCNAME[0]} scoped footer names scope" grep -Fq '... showing 3 of 6 facts in project:p' <<<"$(tail -n1 <<<"$out")"
  run index --project p --all
  check "${FUNCNAME[0]} scoped --all prints all 6" test "$(wc -l <<<"$out")" -eq 6
  run index --all --limit 5
  check "${FUNCNAME[0]} --all with --limit exit 2" test "$code" -eq 2
  run index --limit -1
  check "${FUNCNAME[0]} negative limit exit 2" test "$code" -eq 2
  run index --limit nope
  check "${FUNCNAME[0]} non-numeric limit exit 2" test "$code" -eq 2
  run index --limit 18446744073709551617
  check "${FUNCNAME[0]} overflowing limit exit 2" test "$code" -eq 2
  run index --limit '٢'
  check "${FUNCNAME[0]} non-ASCII digit limit exit 2" test "$code" -eq 2
}

search_limit_and_line_truncation() {
  local i long_body
  for i in $(seq -w 1 10); do mkf_file "lim-$i" - "Limitword entry $i."; done
  mkf_file lim-p p "Limitword scoped entry."
  long_body="Limitword $(printf 'x%.0s' $(seq 1 250))"
  mkf_file lim-long - "$long_body"
  commit_fixture "$A" facts
  run search --all --limit 3 limitword
  check "${FUNCNAME[0]} --limit 3 exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} --limit 3 prints 3" test "$(wc -l <<<"$out")" -eq 3
  run search --project p --limit 3 limitword
  check "${FUNCNAME[0]} scoped --limit 3 prints 3" test "$(wc -l <<<"$out")" -eq 3
  check "${FUNCNAME[0]} scoped --limit 3 puts tagged first" test "$(first_slug)" = lim-p
  run search --all --limit 0 limitword
  check "${FUNCNAME[0]} --limit 0 prints all 12" test "$(wc -l <<<"$out")" -eq 12
  check "${FUNCNAME[0]} long search line capped at 200" \
    test "$(grep '^lim-long:' <<<"$out" | wc -m)" -eq 201
  check "${FUNCNAME[0]} long search line ends with ellipsis" \
    grep -Eq '^lim-long: .*\.\.\.$' <<<"$out"
  run search --all --limit -1 limitword
  check "${FUNCNAME[0]} bad limit exit 2" test "$code" -eq 2
  run search --all --limit 2 --limit 3 limitword
  check "${FUNCNAME[0]} repeated limit exit 2" test "$code" -eq 2
}

search_grep_fallback_many_matches() {
  local i
  for i in $(seq -w 1 45); do mkf_file "bulk-$i" - "Bulk fact $i."; done
  commit_fixture "$A" facts
  mkdir -p "$scratch/nosql2"
  printf '#!/bin/sh\nexit 1\n' >"$scratch/nosql2/sqlite3"
  chmod +x "$scratch/nosql2/sqlite3"
  PATH="$scratch/nosql2:$PATH" capture_cli /dev/null "$REMEMBER" --repo "$A" search --all bulk
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} prints 20" test "$(wc -l <<<"$out")" -eq 20
}

search_project_and_all_refused() {
  run search --project p --all widget
  check "${FUNCNAME[0]} exit 2" test "$code" -eq 2
  check "${FUNCNAME[0]} says why" grep -q 'one scope selector' "$scratch/err"
  run search --all --project p widget
  check "${FUNCNAME[0]} reversed exit 2" test "$code" -eq 2
}

show_prints_file() {
  mkf shown p "Shown text."
  run show shown
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} verbatim" test "$out" = "$(cat "$A/knowledge/facts/shown.md")"
  run show 'Bad/Slug'
  check "${FUNCNAME[0]} bad slug exit 2" test "$code" -eq 2
}

show_missing_exits_1() {
  run show no-such-fact
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
}

project_prints_main_checkout_name() {
  caller_repo
  run_in "$scratch/demo-proj" project
  check "${FUNCNAME[0]} cwd exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} cwd name" test "$out" = demo-proj
  run project "$scratch/demo-proj"
  check "${FUNCNAME[0]} DIR name" test "$out" = demo-proj
  run_in "$scratch" project demo-proj
  check "${FUNCNAME[0]} relative DIR is the caller's" test "$out" = demo-proj
  mkdir -p "$scratch/demo-proj/sub"
  run project "$scratch/demo-proj/sub"
  check "${FUNCNAME[0]} subfolder name" test "$out" = demo-proj
  git -C "$scratch/demo-proj" worktree add -q -b other "$scratch/wt-other"
  run project "$scratch/wt-other"
  check "${FUNCNAME[0]} worktree name" test "$out" = demo-proj
  # It needs no data repo.
  capture_cli "$scratch/err" "$REMEMBER" --repo "$scratch/no-such-repo" project "$scratch/demo-proj"
  check "${FUNCNAME[0]} without a data repo exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} without a data repo name" test "$out" = demo-proj
}

project_needs_no_libs() {
  caller_repo
  # A copy with no knowledge-server/lib or lib/ beside it: the other commands exit 1 there.
  local lonely="$scratch/lonely/bin"
  rm -rf "$scratch/lonely"
  mkdir -p "$lonely"
  cp "$REMEMBER" "$lonely/knowledge-remember"
  capture_cli "$scratch/err" "$lonely/knowledge-remember" project "$scratch/demo-proj"
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} name" test "$out" = demo-proj
  check "${FUNCNAME[0]} no error" test ! -s "$scratch/err"
  code=0
  "$lonely/knowledge-remember" --repo "$A" index >/dev/null 2>&1 || code=$?
  check "${FUNCNAME[0]} index there still needs the libs" test "$code" -eq 1
}

reads_need_no_write_libs() {
  local bundle="$scratch/read-only" command expected
  mkdir -p "$bundle/bin" "$bundle/lib"
  cp "$REMEMBER" "$bundle/bin/knowledge-remember"
  cp "$ROOT/knowledge-sync/lib/"{config.sh,config.jq,knowledge-remember-read.sh} "$bundle/lib/"
  for command in index search show; do
    local args=("$command")
    case "$command" in
      index) expected='old-fact: Old fact text.' ;;
      search) args+=(--keyword Old); expected='old-fact: Old fact text.' ;;
      show) args+=(old-fact); expected="$(<"$A/knowledge/facts/old-fact.md")" ;;
    esac
    capture_cli "$scratch/err" "$bundle/bin/knowledge-remember" --repo "$A" "${args[@]}"
    check "${FUNCNAME[0]} $command exit 0" test "$code" -eq 0
    check "${FUNCNAME[0]} $command output" test "$out" = "$expected"
    check "${FUNCNAME[0]} $command no error" test ! -s "$scratch/err"
  done
}

project_prints_nothing_otherwise() {
  caller_repo
  local d
  rm -rf "$scratch/bad name"
  git init -q -b main "$scratch/bad name"
  for d in "$scratch/plain" "$scratch/missing-dir" "$scratch/bad name"; do
    run project "$d"
    check "${FUNCNAME[0]} ${d##*/} exit 0" test "$code" -eq 0
    check "${FUNCNAME[0]} ${d##*/} prints nothing" test -z "$out"
    check "${FUNCNAME[0]} ${d##*/} no error" test ! -s "$scratch/err"
  done
}

project_bad_use_exits_2() {
  caller_repo
  run project "$scratch/demo-proj" "$scratch/plain"
  check "${FUNCNAME[0]} two DIRs exit 2" test "$code" -eq 2
  run project --bogus
  check "${FUNCNAME[0]} unknown option exit 2" test "$code" -eq 2
  rm -rf "$scratch/-x"
  git init -q -b main "$scratch/-x"
  run_in "$scratch" project -- -x
  check "${FUNCNAME[0]} -- then a dashed DIR exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} -- then a dashed DIR prints nothing for an invalid name" test -z "$out"
}

project_of_bare_and_separate_git_dir() {
  caller_repo
  # A linked worktree of a bare repo has no main checkout beside the common dir: no project.
  rm -rf "$scratch/bare.git" "$scratch/wt-bare" "$scratch/sep-proj" "$scratch/sep-git" "$scratch/wt-sep"
  git clone -q --bare "$scratch/demo-proj" "$scratch/bare.git"
  git -C "$scratch/bare.git" worktree add -q "$scratch/wt-bare" main
  run project "$scratch/wt-bare"
  check "${FUNCNAME[0]} bare-repo worktree exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} bare-repo worktree prints nothing" test -z "$out"
  # A main checkout with its git dir elsewhere still names its own toplevel.
  git init -q -b main --separate-git-dir "$scratch/sep-git" "$scratch/sep-proj"
  run project "$scratch/sep-proj"
  check "${FUNCNAME[0]} separate-git-dir checkout name" test "$out" = sep-proj
  # Its linked worktree has a git dir of its own, so it names nothing.
  git -C "$scratch/sep-proj" commit -q --allow-empty -m init
  git -C "$scratch/sep-proj" worktree add -q -b sepwt "$scratch/wt-sep"
  run project "$scratch/wt-sep"
  check "${FUNCNAME[0]} separate-git-dir worktree prints nothing" test -z "$out"
}

# Semantic service failures never break search: keyword lines print, in time.
semantic_failure_case() { # semantic_failure_case NAME CURL_BODY [PATH_DIR]
  local name="$1" body="$2" path_dir="${3-}" bin="$scratch/failcurl-$1" start end
  mkdir -p "$bin"
  printf '#!/usr/bin/env bash\n%s\n' "$body" >"$bin/curl"
  chmod +x "$bin/curl"
  start="$(date +%s%N)"
  PATH="${path_dir:-$bin:$PATH}" KNOWLEDGE_SEMANTIC_URL=http://fake:1 \
    KNOWLEDGE_SEMANTIC_TIMEOUT="${KNOWLEDGE_SEMANTIC_TIMEOUT_OVERRIDE:-2}" run search zebra
  end="$(date +%s%N)"
  check "$name exit 0" test "$code" -eq 0
  check "$name keyword line printed" test "$out" = 'zebra-tool: Zebra 2 is installed.'
  check "$name elapsed under timeout + 3 s" test "$(((end - start) / 1000000))" -lt "${MAX_MS:-5000}"
}

semantic_failures_fall_back_to_keywords() {
  "$REMEMBER" --repo "$A" fact zebra-tool --no-sync <<<"Zebra 2 is installed." >/dev/null 2>&1
  # A curl that ignores -m and hangs: the CLI's own timeout must stop it.
  semantic_failure_case "${FUNCNAME[0]} hung curl" 'exec tail -f /dev/null'
  # A fractional limit is honoured: a 0.5 s limit stops the hung curl well under the 3 s default.
  MAX_MS=2500 KNOWLEDGE_SEMANTIC_TIMEOUT_OVERRIDE=0.5 semantic_failure_case "${FUNCNAME[0]} hung curl, fractional limit" 'exec tail -f /dev/null'
  semantic_failure_case "${FUNCNAME[0]} non-JSON reply" 'echo "<html>502 Bad Gateway</html>"'
  # jq is now a required dependency for resolving the config.
  local nojq="$scratch/nojq-path"
  mkdir -p "$nojq"
  for tool in awk bash dirname readlink uname; do ln -s "$(real_command "$tool")" "$nojq/$tool"; done
  code=0
  PATH="$nojq" "$REMEMBER" --repo "$A" search zebra > /dev/null 2>"$scratch/err" || code=$?
  check "${FUNCNAME[0]} missing jq reports configuration error" test "$code" -eq 2
  check "${FUNCNAME[0]} missing jq names dependency" grep -q 'install jq' "$scratch/err"
}

search_converts_msys_sqlite_path() {
  local bin="$scratch/msys-bin" got
  mkdir -p "$bin"
  cat >"$bin/cygpath" <<'EOF'
#!/usr/bin/env bash
[ "$1" = -am ] && [ "$2" = -- ] || exit 1
printf 'C:/converted/%s\n' "$3"
EOF
  chmod +x "$bin/cygpath"
  got="$(bash -c 'source "$1"; OSTYPE=linux-gnu PATH="$2:$PATH" sqlite_db_path ".git/knowledge-search.sqlite"' _ "$ROOT/knowledge-sync/lib/knowledge-remember-read.sh" "$bin")"
  check "${FUNCNAME[0]} posix unchanged" test "$got" = '.git/knowledge-search.sqlite'
  got="$(bash -c 'source "$1"; OSTYPE=msys PATH="$2:$PATH" sqlite_db_path ".git/knowledge-search.sqlite"' _ "$ROOT/knowledge-sync/lib/knowledge-remember-read.sh" "$bin")"
  check "${FUNCNAME[0]} msys converts with cygpath -am" test "$got" = 'C:/converted/.git/knowledge-search.sqlite'
}

fact_near_duplicate_guard() {
  run fact sunshine-port --source 'ss -tlnp' --no-sync <<<"Sunshine listens on port 47989 on workstation."
  check "${FUNCNAME[0]} distinct fact exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} distinct fact no warning" test ! -s "$scratch/err"
  run fact sunshine-stream --source 'ss -tlnp' --fail-on-dup --no-sync <<<"Sunshine listens on port 47989 on workstation for Moonlight."
  check "${FUNCNAME[0]} fail-on-dup exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} fail-on-dup warns slug" grep -q 'sunshine-port' "$scratch/err"
  check "${FUNCNAME[0]} fail-on-dup no file" test ! -e "$A/knowledge/facts/sunshine-stream.md"
  run fact sunshine-stream --source 'ss -tlnp' --no-sync <<<"Sunshine listens on port 47989 on workstation for Moonlight."
  check "${FUNCNAME[0]} default warns and writes" test "$code" -eq 0
  check "${FUNCNAME[0]} default warning printed" grep -q 'possible near-duplicate' "$scratch/err"
  run fact sunshine-extra --source 'ss -tlnp' --no-dedup --no-sync <<<"Sunshine listens on port 47989 on workstation extra."
  check "${FUNCNAME[0]} no-dedup silent" test "$code" -eq 0 -a ! -s "$scratch/err"
  run fact sunshine-port --update --no-sync <<<"Sunshine listens on port 47989 on workstation updated."
  check "${FUNCNAME[0]} update skips dedup" test "$code" -eq 0 -a ! -s "$scratch/err"
}

propose_from_file_scaffolder() {
  local proposed="$scratch/proposed-agents.md" new_proj="$scratch/new-proj.md"
  printf 'better rules\n' >"$proposed"
  printf 'project guidance\n' >"$new_proj"
  local before
  before="$(commits)"
  run propose scaf --target agents/AGENTS.md --from-file "$proposed" --case agents/cases/a-case.md --scaffold </dev/null
  check "${FUNCNAME[0]} scaffold exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} scaffold has diff" grep -q '^+better rules$' <<<"$out"
  check "${FUNCNAME[0]} scaffold has sections" grep -q '^## Case results$' <<<"$out"
  check "${FUNCNAME[0]} scaffold makes no commit" test "$(commits)" -eq "$before"

  run propose from-stdin --target agents/AGENTS.md --from-file "$proposed" --case agents/cases/a-case.md --no-sync <<'EOF'
## Failure
Old rule failed.
## Cause
Missing detail.
## Risk
Low risk.
## Case results
Re-ran a-case: pass.
EOF
  check "${FUNCNAME[0]} from-file+stdin exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} from-file+stdin accepted by server" agent_push
  check "${FUNCNAME[0]} from-file+stdin has diff" grep -q '^+better rules$' "$A/$out"

  run propose from-flags --target agents/projects/demo.md --from-file "$new_proj" --case agents/cases/a-case.md \
    --failure 'Missing project note.' --cause 'Not yet added.' --risk 'Low.' --case-results 'a-case pass.' --no-sync </dev/null
  check "${FUNCNAME[0]} new-file+flags exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} new-file uses /dev/null" grep -q '^--- /dev/null$' "$A/$out"
  check "${FUNCNAME[0]} new-file accepted by server" agent_push

  printf 'rules\n' >"$scratch/same.md"
  run propose same --target agents/AGENTS.md --from-file "$scratch/same.md" --case agents/cases/a-case.md --scaffold </dev/null
  check "${FUNCNAME[0]} identical file exits 2" test "$code" -eq 2
  run propose bad --target agents/AGENTS.md --from-file "$scratch/missing.md" --case agents/cases/a-case.md --scaffold </dev/null
  check "${FUNCNAME[0]} missing file exits 2" test "$code" -eq 2
  run propose dup-change --target agents/AGENTS.md --from-file "$proposed" --case agents/cases/a-case.md --no-sync <<<"$(proposal_body)"
  check "${FUNCNAME[0]} duplicate ## Change exits 2" test "$code" -eq 2
}

for test_fn in typed_scope_lifecycle scope_selector_conflicts \
  fact_near_duplicate_guard propose_from_file_scaffolder \
  fact_new_is_written_committed_and_accepted fact_existing_needs_update \
  fact_update_replaces_and_redates fact_update_of_missing_refused \
  fact_update_preserves_ignored_draft fact_update_preserves_tracked_edits \
  fact_too_long_leaves_checkout_clean fact_imperative_body_refused fact_descriptive_must_run_use_accepted \
  fact_leading_blank_lines_trimmed fact_empty_body_refused \
  fact_needs_writer fact_bad_slug_refused fact_commits_only_its_file fact_failed_commit_restores_checkout \
  fact_off_main_refused writes_use_configured_git_identity writes_require_configured_git_identity \
  writes_respect_sync_lock writes_preserve_active_merge \
  propose_writes_inbox_and_is_accepted propose_needs_sections_and_cases \
  propose_commits_new_cases_only propose_refuses_bad_case_paths propose_refuses_modified_case \
  propose_accepts_private_case_permissions propose_refuses_executable_case \
  propose_failed_commit_preserves_cases_and_staging \
  propose_refuses_invalid_change propose_skill_allows_prose propose_skill_refuses_empty_decision search_and_index \
  fact_with_secret_refused propose_with_secret_refused help_prints_whole_header semantic_merges_results \
  fact_no_flag_has_no_project fact_project_name fact_project_with_source_orders_keys fact_project_dot \
  fact_project_dot_in_worktree fact_project_dot_outside_git fact_project_bad_name \
  fact_project_and_no_project update_keeps_project update_no_project_drops_it \
  update_project_replaces_it search_boost_first search_all_no_boost search_boost_never_hides \
  search_default_project_from_cwd search_bad_project_name search_shows_project_tag \
  search_line_with_colon_and_bracket semantic_never_gets_project_param \
  search_boost_never_hides_with_semantic semantic_slug_traversal_skipped search_boost_on_fts5_path \
  search_discards_restored_fact_edits search_includes_ignored_draft_until_removed search_rebuilds_legacy_fts_cache \
  project_value_trimmed_like_fact_check index_project_filter index_bounded_default_and_flags search_limit_and_line_truncation \
  search_grep_fallback_many_matches search_project_and_all_refused show_prints_file show_missing_exits_1 \
  project_prints_main_checkout_name project_needs_no_libs reads_need_no_write_libs project_prints_nothing_otherwise project_bad_use_exits_2 project_of_bare_and_separate_git_dir semantic_failures_fall_back_to_keywords search_converts_msys_sqlite_path; do
  with_fresh_repo "$test_fn"
done

require_no_failures
printf 'all passed\n'
