#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOOK_SRC="$ROOT/knowledge-server/hooks/pre-receive"
LIB_SRC="$ROOT/knowledge-server/lib"

failures=0
ok() { printf 'ok   - %s\n' "$1"; }
bad() { printf 'FAIL - %s\n' "$1"; failures=$((failures + 1)); }
check() {
  local description="$1"
  shift
  if "$@"; then ok "$description"; else bad "$description"; fi
}

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

export HOME="$scratch/home"
mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null
# No background gc or maintenance: a detached gc or maintenance run in a scratch repo races the
# rm -rf that resets the next test ("Directory not empty"). This covers client repos; git drops
# these variables for the server side of a local push, so server repos set receive.autogc=false.
export GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=gc.auto GIT_CONFIG_VALUE_0=0 \
  GIT_CONFIG_KEY_1=maintenance.auto GIT_CONFIG_VALUE_1=false
export GIT_TERMINAL_PROMPT=0
OWNER_EMAIL='pre-receive@example.test'
export GIT_AUTHOR_NAME='Synthetic Reviewer' GIT_AUTHOR_EMAIL="$OWNER_EMAIL"
export GIT_COMMITTER_NAME='Synthetic Reviewer' GIT_COMMITTER_EMAIL="$OWNER_EMAIL"

server="$scratch/server.git"
work="$scratch/work"
out="$scratch/push.out"
status=0

fact() { # fact MACHINE CHECKED BODY_LINES
  printf -- '---\nkind: fact\n'
  [ -z "$1" ] || printf 'machine: %s\n' "$1"
  [ -z "$2" ] || printf 'checked: %s\n' "$2"
  printf -- '---\n'
  local i
  for ((i = 1; i <= $3; i++)); do printf 'line %d\n' "$i"; done
}

# A fresh bare repo with the hook installed flat, and a seeded main pushed as owner.
fresh() {
  rm -rf "$server" "$work"
  git init -q --bare -b main "$server"
  git -C "$server" config receive.autogc false
  git -C "$server" config knowledge.ownerEmail "$OWNER_EMAIL"
  mkdir -p "$server/hooks"
  cp "$HOOK_SRC" "$server/hooks/pre-receive"
  cp "$LIB_SRC"/*.sh "$server/hooks/"
  chmod +x "$server/hooks/pre-receive"
  git init -q -b main "$work"
  git -C "$work" remote add origin "file://$server"
  mkdir -p "$work/knowledge/facts" "$work/knowledge/inbox" "$work/agents/cases"
  fact m1 2026-10-01 3 >"$work/knowledge/facts/a.md"
  echo seed >"$work/knowledge/inbox/i.md"
  echo seed >"$work/agents/AGENTS.md"
  echo seed >"$work/agents/cases/c1.md"
  echo seed >"$work/DECISIONS.md"
  echo seed >"$work/MACHINES.md"
  git -C "$work" add -A
  git -C "$work" commit -q -m seed
  KNOWLEDGE_ROLE=owner KNOWLEDGE_HOST=testhost git -C "$work" push -q origin main >/dev/null 2>&1
}

commit() { git -C "$work" add -A && git -C "$work" commit -q -m "$1"; }

# push ROLE HOST REFSPEC...  -> sets $status, writes $out
push() {
  local role="$1" host="$2"
  shift 2
  status=0
  KNOWLEDGE_ROLE="$role" KNOWLEDGE_HOST="$host" git -C "$work" push origin "$@" >"$out" 2>&1 || status=$?
}

server_main() { git -C "$server" rev-parse refs/heads/main; }
accepted() { [ "$status" -eq 0 ]; }
rejected() { [ "$status" -ne 0 ] && grep -q 'remote: knowledge: ' "$out"; }

t() { # t NAME  (runs function NAME in a fresh repo)
  fresh
  "$1"
}

agent_fact_add_accepted() {
  fact m2 2026-10-29 5 >"$work/knowledge/facts/b.md"; commit add
  push agent testhost main
  check "${FUNCNAME[0]}" accepted
}
agent_inbox_change_accepted() {
  echo more >>"$work/knowledge/inbox/i.md"; commit mod
  push agent testhost main
  check "${FUNCNAME[0]}" accepted
}
agent_case_add_accepted() {
  echo new >"$work/agents/cases/c2.md"; commit add
  push agent testhost main
  check "${FUNCNAME[0]}" accepted
}
agent_case_modify_rejected() {
  echo more >>"$work/agents/cases/c1.md"; commit mod
  push agent testhost main
  check "${FUNCNAME[0]}" rejected
}
agent_case_delete_rejected() {
  git -C "$work" rm -q agents/cases/c1.md; commit del
  push agent testhost main
  check "${FUNCNAME[0]}" rejected
}
agent_agents_md_rejected() {
  echo x >>"$work/agents/AGENTS.md"; commit mod
  push agent testhost main
  check "${FUNCNAME[0]}" rejected
}
agent_decisions_rejected() {
  echo x >>"$work/DECISIONS.md"; commit mod
  push agent testhost main
  check "${FUNCNAME[0]}" rejected
}
agent_machines_rejected() {
  echo x >>"$work/MACHINES.md"; commit mod
  push agent testhost main
  check "${FUNCNAME[0]}" rejected
}
mixed_commit_rejected() {
  local before
  before="$(server_main)"
  fact m2 2026-10-29 2 >"$work/knowledge/facts/b.md"
  echo x >>"$work/agents/AGENTS.md"; commit mixed
  push agent testhost main
  check "${FUNCNAME[0]}" rejected
  check "${FUNCNAME[0]} leaves main unchanged" test "$(server_main)" = "$before"
}
rename_out_of_facts_rejected() {
  git -C "$work" mv knowledge/facts/a.md agents/AGENTS.md -f; commit mv
  push agent testhost main
  check "${FUNCNAME[0]}" rejected
}
rename_to_cases_rejected() {
  git -C "$work" mv knowledge/facts/a.md agents/cases/new.md; commit mv
  push agent testhost main
  check "${FUNCNAME[0]}" rejected
  check "${FUNCNAME[0]} names rename" grep -q 'rename or copy' "$out"
}
rename_within_facts_rejected() {
  git -C "$work" mv knowledge/facts/a.md knowledge/facts/b.md; commit mv
  push agent testhost main
  check "${FUNCNAME[0]}" rejected
  check "${FUNCNAME[0]} names rename" grep -q 'rename or copy' "$out"
}
owner_bad_fact_rejected() {
  fact '' 2026-10-29 2 >"$work/knowledge/facts/b.md"; commit add
  push owner testhost main
  check "${FUNCNAME[0]}" rejected
}
owner_conflict_branch_update_accepted() {
  git -C "$work" checkout -q -b c
  local ref=refs/heads/conflict/otherhost/20261029-1200
  echo x >>"$work/agents/AGENTS.md"; commit edit
  push owner testhost "c:$ref"
  echo y >>"$work/agents/AGENTS.md"; commit edit2
  push owner testhost "c:$ref"
  check "${FUNCNAME[0]}" accepted
}
fact_missing_machine_rejected() {
  fact '' 2026-10-29 2 >"$work/knowledge/facts/b.md"; commit add
  push agent testhost main
  check "${FUNCNAME[0]}" rejected
}
fact_missing_checked_rejected() {
  fact m2 '' 2 >"$work/knowledge/facts/b.md"; commit add
  push agent testhost main
  check "${FUNCNAME[0]}" rejected
}
fact_21_body_lines_rejected() {
  fact m2 2026-10-29 21 >"$work/knowledge/facts/b.md"; commit add
  push agent testhost main
  check "${FUNCNAME[0]}" rejected
}
fact_20_body_lines_accepted() {
  { fact m2 2026-10-29 20; printf '\n\n'; } >"$work/knowledge/facts/b.md"; commit add
  push agent testhost main
  check "${FUNCNAME[0]}" accepted
}
# project_fact LINE  -> a valid fact with LINE added to the frontmatter
project_fact() {
  printf -- '---\nkind: fact\nmachine: m2\nchecked: 2026-10-29\n%s\n---\nline 1\n' "$1"
}
not() { ! "$@"; }
# run_check LIBFILE FILE  -> fact_check from LIBFILE in a subshell
run_check() { (
  # shellcheck source=/dev/null
  source "$1"
  fact_check "$2" >/dev/null
); }
# The live server's fact-check.sh before project: existed: commit b4b5d1e, the imported
# baseline. A SHA, not the import-baseline tag, because a release clone made from a bundle
# has the commit but not that local tag.
BASELINE_COMMIT=b4b5d1e4f1ff69d53507786e19a7758a39ce22ae
old_check_accepts_project() {
  if ! git -C "$ROOT" cat-file -e "$BASELINE_COMMIT^{commit}" 2>/dev/null; then
    bad "${FUNCNAME[0]}: baseline commit b4b5d1e is missing from $ROOT; this test needs the full history"
    return 0
  fi
  git -C "$ROOT" show "$BASELINE_COMMIT:knowledge-server/lib/fact-check.sh" >"$scratch/old-fact-check.sh"
  project_fact 'project: se-llm' >"$scratch/p.md"
  check "${FUNCNAME[0]}" run_check "$scratch/old-fact-check.sh" "$scratch/p.md"
}
new_check_accepts_project() {
  project_fact 'project: se-llm' >"$scratch/p.md"
  check "${FUNCNAME[0]}" run_check "$LIB_SRC/fact-check.sh" "$scratch/p.md"
}
# check_says LIBFILE FILE TEXT -> fact_check fails and its output contains TEXT
check_says() {
  local msg rc=0
  msg="$(
    # shellcheck source=/dev/null
    source "$1"
    fact_check "$2"
  )" || rc=$?
  [ "$rc" -ne 0 ] && grep -qF -- "$3" <<<"$msg"
}
new_check_rejects_empty_project() {
  project_fact 'project:' >"$scratch/p.md"
  check "${FUNCNAME[0]}" check_says "$LIB_SRC/fact-check.sh" "$scratch/p.md" 'fact project must look like a repo directory name'
}
new_check_rejects_bad_project() {
  project_fact 'project: ../x' >"$scratch/p.md"
  check "${FUNCNAME[0]}" check_says "$LIB_SRC/fact-check.sh" "$scratch/p.md" 'fact project must look like a repo directory name'
}
new_check_rejects_two_project_lines() {
  project_fact $'project: a\nproject: b' >"$scratch/p.md"
  check "${FUNCNAME[0]}" check_says "$LIB_SRC/fact-check.sh" "$scratch/p.md" 'fact has more than one project line'
}
push_with_two_project_lines_rejected() {
  project_fact $'project: a\nproject: a' >"$work/knowledge/facts/b.md"; commit add
  push agent testhost main
  check "${FUNCNAME[0]}" rejected
  check "${FUNCNAME[0]} says why" grep -q 'more than one project line' "$out"
}
push_with_project_accepted() {
  project_fact 'project: se-llm' >"$work/knowledge/facts/b.md"; commit add
  push agent testhost main
  check "${FUNCNAME[0]}" accepted
}
force_push_rejected_agent() {
  git -C "$work" commit -q --amend -m rewritten --allow-empty
  push agent testhost +main
  check "${FUNCNAME[0]}" rejected
}
force_push_rejected_owner() {
  git -C "$work" commit -q --amend -m rewritten --allow-empty
  push owner testhost +main
  check "${FUNCNAME[0]}" rejected
}
delete_branch_rejected() {
  push owner testhost :main
  check "${FUNCNAME[0]}" rejected
}
other_branch_rejected() {
  git -C "$work" push -q origin main:refs/heads/side >/dev/null 2>&1 || true # no role: denied, ignore
  echo y >"$work/knowledge/inbox/j.md"; commit add
  push owner testhost main:refs/heads/side
  check "${FUNCNAME[0]}" rejected
}
conflict_branch_create_accepted_any_content() {
  git -C "$work" checkout -q -b c
  echo x >>"$work/agents/AGENTS.md"; commit edit
  push agent otherhost c:refs/heads/conflict/otherhost/20261029-1200
  check "${FUNCNAME[0]}" accepted
}
conflict_branch_wrong_host_rejected() {
  git -C "$work" checkout -q -b c
  echo x >>"$work/agents/AGENTS.md"; commit edit
  push agent testhost c:refs/heads/conflict/otherhost/20261029-1200
  check "${FUNCNAME[0]}" rejected
}
conflict_branch_update_rejected() {
  git -C "$work" checkout -q -b c
  echo x >>"$work/agents/AGENTS.md"; commit edit
  local ref=refs/heads/conflict/otherhost/20261029-1200
  push agent otherhost "c:$ref"
  echo y >>"$work/agents/AGENTS.md"; commit edit2
  push agent otherhost "c:$ref"
  check "${FUNCNAME[0]}" rejected
}
owner_any_path_accepted() {
  echo x >>"$work/agents/AGENTS.md"
  echo x >>"$work/DECISIONS.md"
  git -C "$work" rm -q agents/cases/c1.md; commit many
  push owner testhost main
  check "${FUNCNAME[0]}" accepted
}
wrong_author_rejected() {
  echo x >>"$work/knowledge/inbox/i.md"; git -C "$work" add -A
  GIT_AUTHOR_EMAIL=other@example.com git -C "$work" commit -q -m mod
  push agent testhost main
  check "${FUNCNAME[0]}" rejected
}
wrong_committer_rejected() {
  echo x >>"$work/knowledge/inbox/i.md"; git -C "$work" add -A
  GIT_COMMITTER_EMAIL=other@example.com git -C "$work" commit -q -m mod
  push owner testhost main
  check "${FUNCNAME[0]}" rejected
}
missing_role_rejected() {
  echo x >>"$work/knowledge/inbox/i.md"; commit mod
  status=0
  env -u KNOWLEDGE_ROLE -u KNOWLEDGE_HOST git -C "$work" push origin main >"$out" 2>&1 || status=$?
  check "${FUNCNAME[0]}" rejected
}
agent_merge_commit_rejected() {
  git -C "$work" checkout -q -b side
  echo x >>"$work/agents/AGENTS.md"; commit side
  git -C "$work" checkout -q main
  echo y >>"$work/knowledge/inbox/i.md"; commit main
  git -C "$work" merge -q --no-ff side -m merge
  push agent testhost main
  check "${FUNCNAME[0]}" rejected
}

# A bare repo with the hook but no main yet, and $work holding one allowed commit.
empty_server() {
  rm -rf "$server" "$work"
  git init -q --bare -b main "$server"
  git -C "$server" config receive.autogc false
  git -C "$server" config knowledge.ownerEmail "$OWNER_EMAIL"
  cp "$HOOK_SRC" "$server/hooks/pre-receive"
  cp "$LIB_SRC"/*.sh "$server/hooks/"
  chmod +x "$server/hooks/pre-receive"
  git init -q -b main "$work"
  git -C "$work" remote add origin "file://$server"
  mkdir -p "$work/knowledge/facts"
  fact m1 2026-10-01 3 >"$work/knowledge/facts/a.md"
  commit seed
}
agent_create_main_rejected() {
  empty_server
  push agent testhost main
  check "${FUNCNAME[0]}" rejected
  check "${FUNCNAME[0]} names it" grep -q 'may not create main' "$out"
  check "${FUNCNAME[0]} no main" bash -c "! git -C '$server' rev-parse -q --verify refs/heads/main"
}
owner_create_main_accepted() {
  empty_server
  push owner testhost main
  check "${FUNCNAME[0]}" accepted
}
owner_first_push_with_gitkeep_accepted() {
  # The real repo keeps an empty knowledge/facts/ with a .gitkeep; it is not a fact.
  empty_server
  : >"$work/knowledge/facts/.gitkeep"; commit gitkeep
  push owner testhost main
  check "${FUNCNAME[0]}" accepted
}
agent_non_md_fact_rejected() {
  # Only knowledge/facts/*.md is checked as a fact, so an agent may not add anything else there.
  echo 'not a fact' >"$work/knowledge/facts/notes.txt"; commit txt
  push agent testhost main
  check "${FUNCNAME[0]}" rejected
}
agent_symlink_in_inbox_rejected() {
  ln -s ../../agents/AGENTS.md "$work/knowledge/inbox/link.md"; commit link
  push agent testhost main
  check "${FUNCNAME[0]}" rejected
  check "${FUNCNAME[0]} names mode" grep -q 'mode 120000' "$out"
}
agent_gitlink_in_cases_rejected() {
  local sha
  sha="$(git -C "$work" rev-parse HEAD)"
  git -C "$work" update-index --add --cacheinfo "160000,$sha,agents/cases/sub"
  git -C "$work" commit -q -m gitlink
  push agent testhost main
  check "${FUNCNAME[0]}" rejected
  check "${FUNCNAME[0]} names mode" grep -q 'mode 160000' "$out"
}
agent_executable_fact_rejected() {
  fact m2 2026-10-29 2 >"$work/knowledge/facts/b.md"
  chmod +x "$work/knowledge/facts/b.md"; commit exec
  push agent testhost main
  check "${FUNCNAME[0]}" rejected
}
agent_mode_change_only_rejected() {
  chmod +x "$work/knowledge/inbox/i.md"; commit chmod
  push agent testhost main
  check "${FUNCNAME[0]}" rejected
}
owner_symlink_accepted() {
  ln -s AGENTS.md "$work/agents/link.md"; commit link
  push owner testhost main
  check "${FUNCNAME[0]}" accepted
}

# Sample credentials are assembled at run time, so this file itself passes the secret scan.
fake_gh="gh""p_$(printf 'A%.0s' {1..36})"
fake_key_header="-----BEGIN OPENSSH ""PRIVATE KEY-----"
agent_fact_with_token_rejected() {
  { fact m2 2026-10-29 1; printf 'token is %s\n' "$fake_gh"; } >"$work/knowledge/facts/b.md"; commit add
  push agent testhost main
  check "${FUNCNAME[0]}" rejected
  check "${FUNCNAME[0]} names the kind" grep -q 'looks like a GitHub token' "$out"
  # shellcheck disable=SC2016 # $1 and $2 expand in the child shell
  check "${FUNCNAME[0]} does not echo it" bash -c '! grep -qF -- "$1" "$2"' _ "$fake_gh" "$out"
}
owner_private_key_rejected() {
  printf '%s\nabc\n' "$fake_key_header" >"$work/agents/AGENTS.md"; commit key
  push owner testhost main
  check "${FUNCNAME[0]}" rejected
}
conflict_branch_with_token_rejected() {
  git -C "$work" checkout -q -b c
  printf 'password = %s\n' "hunter2hunter2hunter2" >"$work/knowledge/inbox/i.md"; commit pw
  push agent otherhost c:refs/heads/conflict/otherhost/20261029-1300
  check "${FUNCNAME[0]}" rejected
}
redacted_mentions_accepted() {
  printf 'The token is in ~/.config/x/token. password: <redacted>. sk-short. ghp_ is GitHub.\n' \
    >>"$work/knowledge/inbox/i.md"; commit doc
  push agent testhost main
  check "${FUNCNAME[0]}" accepted
}

configured_branch_and_role_identity() {
  git -C "$server" config knowledge.branch team/facts
  git -C "$server" config knowledge.agentEmail agent@example.test
  push owner testhost HEAD:refs/heads/team/facts
  check "owner seeds configured branch" accepted
  echo update >>"$work/knowledge/inbox/i.md"
  git -C "$work" add -A
  GIT_AUTHOR_EMAIL=agent@example.test GIT_COMMITTER_EMAIL=agent@example.test git -C "$work" commit -qm update
  push agent testhost HEAD:refs/heads/team/facts
  check "agent identity allowed on configured branch" accepted
  push owner testhost HEAD:refs/heads/main
  check "legacy branch is refused" rejected
}

for name in configured_branch_and_role_identity agent_fact_add_accepted agent_inbox_change_accepted agent_case_add_accepted \
  agent_fact_with_token_rejected owner_private_key_rejected conflict_branch_with_token_rejected \
  redacted_mentions_accepted \
  agent_non_md_fact_rejected \
  agent_case_modify_rejected agent_case_delete_rejected agent_agents_md_rejected \
  agent_decisions_rejected agent_machines_rejected mixed_commit_rejected \
  rename_out_of_facts_rejected rename_to_cases_rejected rename_within_facts_rejected \
  owner_bad_fact_rejected owner_conflict_branch_update_accepted fact_missing_machine_rejected fact_missing_checked_rejected \
  fact_21_body_lines_rejected fact_20_body_lines_accepted force_push_rejected_agent \
  force_push_rejected_owner delete_branch_rejected other_branch_rejected \
  conflict_branch_create_accepted_any_content conflict_branch_wrong_host_rejected \
  conflict_branch_update_rejected owner_any_path_accepted wrong_author_rejected \
  wrong_committer_rejected missing_role_rejected agent_merge_commit_rejected \
  agent_create_main_rejected owner_create_main_accepted owner_first_push_with_gitkeep_accepted agent_symlink_in_inbox_rejected \
  agent_gitlink_in_cases_rejected agent_executable_fact_rejected agent_mode_change_only_rejected \
  owner_symlink_accepted \
  old_check_accepts_project new_check_accepts_project new_check_rejects_empty_project \
  new_check_rejects_bad_project new_check_rejects_two_project_lines \
  push_with_project_accepted push_with_two_project_lines_rejected; do
  t "$name"
done

[ "$failures" -eq 0 ] || { printf '%d failure(s)\n' "$failures"; exit 1; }
