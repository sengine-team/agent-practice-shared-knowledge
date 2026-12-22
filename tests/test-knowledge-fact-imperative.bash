#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/test-lib.bash
source "$ROOT/tests/test-lib.bash"
# shellcheck source=knowledge-server/lib/fact-check.sh
source "$ROOT/knowledge-server/lib/fact-check.sh"
failures=0
new_test_scratch
isolated_git_home
disable_git_maintenance

owner_email='pre-receive@example.test'
export GIT_AUTHOR_NAME='Synthetic Reviewer' GIT_AUTHOR_EMAIL="$owner_email"
export GIT_COMMITTER_NAME='Synthetic Reviewer' GIT_COMMITTER_EMAIL="$owner_email"
server="$scratch/server.git"
work="$scratch/work"
out="$scratch/push.out"
legacy_fact="$work/knowledge/facts/old-imperative.md"

fresh() {
  reset_managed_fixture "$ROOT" "$server" "$work" "$owner_email"
  mkdir -p "$work/knowledge/facts" "$work/knowledge/inbox"
}

push_agent() {
  KNOWLEDGE_ROLE=agent KNOWLEDGE_HOST=testhost git -C "$work" push origin main >"$out" 2>&1
}

# body_fact BODY -> a valid fact whose body is BODY
body_fact() {
  printf -- '---\nkind: fact\nmachine: m2\nchecked: 2026-10-29\n---\n%s\n' "$1"
}
reject_imperative_body() {
  local label="$1" body="$2" reason
  body_fact "$body" >"$scratch/p.md"
  if reason="$(fact_check "$scratch/p.md")"; then
    bad "$label"
  else
    check "$label" test "$reason" = 'fact body has a reader-directed sentence'
  fi
}

accept_descriptive_body() {
  body_fact "$2" >"$scratch/p.md"
  check "$1" fact_check "$scratch/p.md"
}

push_imperative_fact_rejected() {
  echo seed >"$work/knowledge/inbox/i.md"
  commit_fixture "$work" seed
  KNOWLEDGE_ROLE=owner git -C "$work" push -q origin main
  body_fact 'Do not replay this request.' >"$work/knowledge/facts/b.md"
  commit_fixture "$work" add
  check "${FUNCNAME[0]}" not push_agent
  check "${FUNCNAME[0]} says why" grep -q 'reader-directed sentence' "$out"
}

grandfathered_imperative_checked_on_modify() {
  chmod -x "$server/hooks/pre-receive"
  body_fact 'Do not replay this request.' >"$legacy_fact"
  commit_fixture "$work" grandfather
  KNOWLEDGE_ROLE=owner git -C "$work" push -q origin main
  chmod +x "$server/hooks/pre-receive"

  echo more >>"$work/knowledge/inbox/i.md"
  commit_fixture "$work" unrelated
  check 'unchanged grandfathered fact accepted' push_agent

  echo 'The service is online.' >>"$legacy_fact"
  commit_fixture "$work" modify
  check 'modified grandfathered fact rejected' not push_agent
  check 'modified grandfathered fact says why' grep -q 'reader-directed sentence' "$out"
}

reject_imperative_body new_check_rejects_do_not 'The probe failed. Do not replay this request.'
reject_imperative_body new_check_rejects_never 'Never write the secret here.'
reject_imperative_body new_check_rejects_use 'The old launcher is gone. Use agent-practice-docs instead.'
reject_imperative_body new_check_rejects_run_command 'Run just ci before you commit.'
reject_imperative_body new_check_rejects_paragraph_do_not $'Host is online\n\nDo not reboot.'
reject_imperative_body new_check_rejects_list_item $'Host is online\n- Run just ci.'
reject_imperative_body new_check_rejects_ordered_item $'Host is online\n1. Use the old path.'
reject_imperative_body new_check_rejects_start 'Start the service with systemctl --user.'
reject_imperative_body new_check_rejects_ignore 'This slug has no verified state. Ignore it.'
reject_imperative_body new_check_rejects_roll_back 'To roll back a worktree, move it from the backup path.'
reject_imperative_body new_check_rejects_agents_should 'Agents should not flag this output.'
reject_imperative_body new_check_rejects_should_reuse 'Owner projects that use sampleapp should reuse its shared shell.'
accept_descriptive_body new_check_accepts_must 'The receive hook must reject a fact with no machine.'
accept_descriptive_body new_check_accepts_run_id 'The upgrade passed. Run 20261209T063309Z passed on recheck.'
accept_descriptive_body new_check_accepts_run_hyphen 'Run-in salutations require positive source caps evidence.'
accept_descriptive_body new_check_accepts_start_slash 'Start/end-frame modes cap at 1280x720.'
accept_descriptive_body new_check_accepts_start_time 'Start time is 03:12 UTC.'
accept_descriptive_body new_check_accepts_run_count 'Run count was 4 on the second host.'
accept_descriptive_body new_check_accepts_use_of 'Use of the old path failed on the second host.'
accept_descriptive_body new_check_accepts_use_cases 'Use cases include search and index.'
accept_descriptive_body new_check_accepts_never_mind 'The note reads "Oh! never mind that."'
accept_descriptive_body new_check_accepts_mid_sentence_run 'Agents can run the checker after a write.'
accept_descriptive_body new_check_accepts_never_before 'Never before had the service recorded an outage.'
accept_descriptive_body new_check_accepts_continued_run_history $'The report includes the\nRun history for December.'
with_fresh_repo push_imperative_fact_rejected
with_fresh_repo grandfathered_imperative_checked_on_modify

require_no_failures
