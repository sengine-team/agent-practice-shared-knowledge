#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB_SRC="$ROOT/knowledge-server/lib"

# shellcheck source=tests/test-lib.bash
source "$ROOT/tests/test-lib.bash"
failures=0
new_test_scratch

isolated_git_home
disable_git_maintenance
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
  reset_managed_fixture "$ROOT" "$server" "$work" "$OWNER_EMAIL"
  mkdir -p "$work/knowledge/facts" "$work/knowledge/inbox" "$work/agents/cases"
  fact m1 2026-10-01 3 >"$work/knowledge/facts/a.md"
  echo seed >"$work/knowledge/inbox/i.md"
  echo seed >"$work/agents/AGENTS.md"
  echo seed >"$work/agents/cases/c1.md"
  echo seed >"$work/DECISIONS.md"
  echo seed >"$work/MACHINES.md"
  echo 'knowledge guide' >"$work/knowledge/README.md"
  mkdir -p "$work/knowledge/decisions" "$work/agents/machines" "$work/bin" # distinct contents for -M
  echo 'decision one' >"$work/knowledge/decisions/d1.md"; echo 'host rules' >"$work/agents/machines/testhost.md"
  printf '#!/bin/sh\necho tool v1\n' >"$work/bin/tool.sh"; chmod +x "$work/bin/tool.sh"
  commit seed
  KNOWLEDGE_ROLE=owner KNOWLEDGE_HOST=testhost git -C "$work" push -q origin main >/dev/null 2>&1
}

commit() { commit_fixture "$work" "$1"; }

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
reject_protected_edit() {
  local label="$1" path="$2"
  echo x >>"$work/$path"
  commit mod
  push agent testhost main
  check "$label" rejected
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
reject_rename() {
  local label="$1" destination="$2"
  git -C "$work" mv knowledge/facts/a.md "$destination"
  commit mv
  push agent testhost main
  check "$label" rejected
  check "$label names rename" grep -q 'rename or copy' "$out"
}
reject_invalid_fact() {
  local label="$1" role="$2"
  shift 2
  fact "$@" >"$work/knowledge/facts/b.md"
  commit add
  push "$role" testhost main
  check "$label" rejected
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
fact_20_body_lines_accepted() {
  { fact m2 2026-10-29 20; printf '\n\n'; } >"$work/knowledge/facts/b.md"; commit add
  push agent testhost main
  check "${FUNCNAME[0]}" accepted
}
# project_fact LINE  -> a valid fact with LINE added to the frontmatter
project_fact() {
  printf -- '---\nkind: fact\nmachine: m2\nchecked: 2026-10-29\n%s\n---\nline 1\n' "$1"
}
# run_check LIBFILE FILE  -> fact_check from LIBFILE in a subshell
run_check() { (
  # shellcheck source=/dev/null
  source "$1"
  fact_check "$2" >/dev/null
); }
new_check_accepts_project() {
  project_fact 'project: sample-app' >"$scratch/p.md"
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
reject_fact_project() {
  local label="$1" field="$2" reason="$3"
  project_fact "$field" >"$scratch/p.md"
  check "$label" check_says "$LIB_SRC/fact-check.sh" "$scratch/p.md" "$reason"
}
push_with_two_project_lines_rejected() {
  project_fact $'project: a\nproject: a' >"$work/knowledge/facts/b.md"; commit add
  push agent testhost main
  check "${FUNCNAME[0]}" rejected
  check "${FUNCNAME[0]} says why" grep -q 'more than one project line' "$out"
}
push_with_project_accepted() {
  project_fact 'project: sample-app' >"$work/knowledge/facts/b.md"; commit add
  push agent testhost main
  check "${FUNCNAME[0]}" accepted
}
reject_force_push() {
  local label="$1" role="$2"
  git -C "$work" commit -q --amend -m rewritten --allow-empty
  push "$role" testhost +main
  check "$label" rejected
}
delete_branch_rejected() {
  push owner testhost :main
  check "${FUNCNAME[0]}" rejected
}
other_branch_rejected() {
  if git -C "$work" push -q origin main:refs/heads/side >/dev/null 2>&1; then bad "a push with no role is denied"; fi
  echo y >"$work/knowledge/inbox/j.md"; commit add
  push owner testhost main:refs/heads/side
  check "${FUNCNAME[0]}" rejected
}
create_conflict_branch() {
  local label="$1" host="$2" verdict="$3"
  git -C "$work" checkout -q -b c
  echo x >>"$work/agents/AGENTS.md"
  commit edit
  push agent "$host" c:refs/heads/conflict/otherhost/20261029-1200
  check "$label" "$verdict"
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
reject_wrong_identity() {
  local label="$1" email_var="$2" role="$3"
  echo x >>"$work/knowledge/inbox/i.md"
  git -C "$work" add -A
  env "$email_var=other@example.com" git -C "$work" commit -q -m mod
  push "$role" testhost main
  check "$label" rejected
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
  reset_managed_fixture "$ROOT" "$server" "$work" "$OWNER_EMAIL"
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

# Agent keys may push fast-forward code: any path outside agents/ and knowledge/.
code_case() { # LABEL VERDICT SETUP [WHY]: run SETUP, commit, push as an agent
  "$3"; commit code; push agent testhost main; check "$1" "$2"
  [ -z "${4-}" ] || check "$1 says why" grep -qF -- "$4" "$out"
}
code_edit() { echo v2 >>"$work/MACHINES.md"; } # MACHINES.md is code now
code_ff() { echo v2 >>"$work/MACHINES.md"; printf 'echo new\n' >"$work/bin/new.sh"; chmod +x "$work/bin/new.sh"
  git -C "$work" mv bin/tool.sh tool.sh; git -C "$work" rm -q DECISIONS.md; }
code_and_agents() { code_edit; echo x >>"$work/agents/AGENTS.md"; }
code_and_decision() { code_edit; echo d2 >"$work/knowledge/decisions/d2.md"; }
code_into_agents() { git -C "$work" mv bin/tool.sh agents/tool.sh; }
decision_to_code() { git -C "$work" mv knowledge/decisions/d1.md d1.md; }
agents_delete() { git -C "$work" rm -q agents/machines/testhost.md; }
capital_agents() { mkdir "$work/Agents"; echo x >"$work/Agents/AGENTS.md"; }
rejected_add() { mkdir "$work/knowledge/rejected"; echo x >"$work/knowledge/rejected/r.md"; }
code_token() { printf 'TOKEN=%s\n' "$fake_gh" >"$work/bin/tool.sh"; }
code_bad_fact() { code_edit; fact '' 2026-10-29 2 >"$work/knowledge/facts/b.md"; }
code_symlink() { ln -s tool.sh "$work/bin/link.sh"; }
agent_code_ff_reaches_main() {
  code_case "${FUNCNAME[0]}" accepted code_ff
  check "${FUNCNAME[0]} moves main" test "$(server_main)" = "$(git -C "$work" rev-parse HEAD)"
}
agent_code_non_ff_rejected() {
  code_case "${FUNCNAME[0]} first push" accepted code_edit
  echo v3 >"$work/MACHINES.md"; git -C "$work" add -A; git -C "$work" commit -q --amend -m rewritten
  push agent testhost +main; check "${FUNCNAME[0]}" rejected
  check "${FUNCNAME[0]} names it" grep -q 'non-fast-forward' "$out"
}
doc_edit() { echo more >>"$work/knowledge/README.md"; }
doc_add() { echo new >"$work/knowledge/GLOSSARY.md"; } # agents may add or change files directly in knowledge/
doc_bad() { case "$1" in D) git -C "$work" rm -q knowledge/README.md ;; R) git -C "$work" mv knowledge/README.md knowledge/G.md ;;
  X) chmod +x "$work/knowledge/README.md" ;; *) mkdir -p "$work/${1%/*}"; echo x >"$work/$1" ;; esac; }
doc_merge() { git -C "$work" checkout -q -b side; doc_add; commit side; git -C "$work" checkout -q main
  doc_edit; commit main; git -C "$work" merge -q --no-ff side -m merge # both sides alone are allowed
  push agent testhost main; check "$1" rejected; check "$1 says why" grep -q 'is a merge' "$out"; }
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

unset_branch_follows_rename_to_master() { # no knowledge.branch: the rules follow HEAD to master
  git -C "$server" branch -m main master; fact m2 2026-10-29 5 >"$work/knowledge/facts/b.md"; commit add
  push agent testhost main:master; check "${FUNCNAME[0]} master accepted" accepted
  push owner testhost HEAD:refs/heads/main; check "${FUNCNAME[0]} main refused" rejected; }
for name in unset_branch_follows_rename_to_master configured_branch_and_role_identity agent_fact_add_accepted agent_inbox_change_accepted agent_case_add_accepted \
  agent_fact_with_token_rejected owner_private_key_rejected conflict_branch_with_token_rejected \
  redacted_mentions_accepted \
  agent_non_md_fact_rejected \
  agent_case_modify_rejected agent_case_delete_rejected \
  mixed_commit_rejected \
  rename_out_of_facts_rejected \
  owner_conflict_branch_update_accepted \
  fact_20_body_lines_accepted \
  delete_branch_rejected other_branch_rejected \
  conflict_branch_update_rejected owner_any_path_accepted \
  missing_role_rejected agent_merge_commit_rejected \
  agent_create_main_rejected owner_create_main_accepted owner_first_push_with_gitkeep_accepted agent_symlink_in_inbox_rejected \
  agent_gitlink_in_cases_rejected agent_executable_fact_rejected agent_mode_change_only_rejected \
  owner_symlink_accepted \
  new_check_accepts_project \
  push_with_project_accepted push_with_two_project_lines_rejected; do
  with_fresh_repo "$name"
done

with_fresh_repo reject_protected_edit agent_agents_md_rejected agents/AGENTS.md
with_fresh_repo reject_protected_edit agent_decisions_rejected knowledge/decisions/d1.md
with_fresh_repo reject_protected_edit agent_machines_rejected agents/machines/testhost.md

with_fresh_repo agent_code_ff_reaches_main
with_fresh_repo agent_code_non_ff_rejected
with_fresh_repo code_case agent_code_with_agents_rejected rejected code_and_agents 'change M to agents/AGENTS.md'
with_fresh_repo code_case agent_code_with_decision_rejected rejected code_and_decision 'change A to knowledge/decisions/d2.md'
with_fresh_repo code_case agent_code_rename_into_agents_rejected rejected code_into_agents 'rename or copy'
with_fresh_repo code_case agent_rename_out_of_decisions_rejected rejected decision_to_code 'rename or copy'
with_fresh_repo code_case agent_delete_in_agents_rejected rejected agents_delete
with_fresh_repo code_case agent_capital_agents_rejected rejected capital_agents
with_fresh_repo code_case agent_rejected_dir_add_rejected rejected rejected_add
with_fresh_repo code_case agent_code_token_rejected rejected code_token 'looks like a GitHub token'
with_fresh_repo code_case agent_code_bad_fact_rejected rejected code_bad_fact 'invalid fact knowledge/facts/b.md'
with_fresh_repo code_case agent_code_symlink_rejected rejected code_symlink 'mode 120000'

with_fresh_repo code_case agent_knowledge_readme_accepted accepted doc_edit
with_fresh_repo code_case agent_knowledge_doc_add_accepted accepted doc_add
with_fresh_repo doc_merge agent_knowledge_doc_merge_rejected
for c in 'D|change D to knowledge/README.md' 'R|rename or copy' 'X|mode 100755' 'knowledge/other/x.md|change A to knowledge/other/x.md' \
  'knowledge/Decisions|change A to knowledge/Decisions' 'knowledge/Decisions/d2.md|change A to knowledge/Decisions/d2.md' \
  'knowledge/REJECTED/r.md|change A to knowledge/REJECTED/r.md' 'knowledge/rejected/r.md|change A to knowledge/rejected/r.md'; do
  doc_case() { doc_bad "${c%%|*}"; }; with_fresh_repo code_case "agent_knowledge_doc_rejected ${c%%|*}" rejected doc_case "${c#*|}"
done

with_fresh_repo reject_rename rename_to_cases_rejected agents/cases/new.md
with_fresh_repo reject_rename rename_within_facts_rejected knowledge/facts/b.md

with_fresh_repo reject_invalid_fact owner_bad_fact_rejected owner '' 2026-10-29 2
with_fresh_repo reject_invalid_fact fact_missing_machine_rejected agent '' 2026-10-29 2
with_fresh_repo reject_invalid_fact fact_missing_checked_rejected agent m2 '' 2
with_fresh_repo reject_invalid_fact fact_21_body_lines_rejected agent m2 2026-10-29 21

with_fresh_repo reject_force_push force_push_rejected_agent agent
with_fresh_repo reject_force_push force_push_rejected_owner owner

with_fresh_repo create_conflict_branch conflict_branch_create_accepted_any_content otherhost accepted
with_fresh_repo create_conflict_branch conflict_branch_wrong_host_rejected testhost rejected

with_fresh_repo reject_wrong_identity wrong_author_rejected GIT_AUTHOR_EMAIL agent
with_fresh_repo reject_wrong_identity wrong_committer_rejected GIT_COMMITTER_EMAIL owner

invalid_project_reason='fact project must look like a repo directory name'
with_fresh_repo reject_fact_project new_check_rejects_empty_project 'project:' "$invalid_project_reason"
with_fresh_repo reject_fact_project new_check_rejects_bad_project 'project: ../x' "$invalid_project_reason"
with_fresh_repo reject_fact_project new_check_rejects_two_project_lines $'project: a\nproject: b' \
  'fact has more than one project line'

with_fresh_repo reject_fact_project bad_scope_kind 'scope: Team:ops' 'fact scope must be KIND:NAME'
with_fresh_repo reject_fact_project bad_scope_name 'scope: host:../x' 'fact scope must be KIND:NAME'
with_fresh_repo reject_fact_project mixed_scope_fields $'project: demo\nscope: project:demo' 'both scope and project'
with_fresh_repo reject_fact_project duplicate_scope_fields $'scope: host:x\nscope: host:y' 'more than one scope'

# A check the hook cannot run must refuse the push.
refused_for() { rejected && grep -qF -- "$1" "$out"; }
pad() { head -c "$1" /dev/zero | tr '\0' x; } # pad BYTES
# small_push SIZE empty|full ROLE: push with the hook's temporary folder on a small tmpfs.
small_push() {
  mkdir -p "$scratch/small"
  status=0
  # shellcheck disable=SC2016 # the arguments expand in the child shell
  KNOWLEDGE_ROLE="$3" KNOWLEDGE_HOST=testhost unshare -rm bash -c '
    mount -t tmpfs -o size="$1" tmpfs "$2" || exit 97
    [ "$3" = empty ] || dd if=/dev/zero of="$2/filler" bs=1k 2>/dev/null || true
    TMPDIR="$2" git -C "$4" push origin main' _ "$1" "$scratch/small" "$2" "$work" >"$out" 2>&1 || status=$?
}
limited_push() { # push ROLE with no file over 64 KiB; needs no privileges
  status=0
  (ulimit -f 64 && KNOWLEDGE_ROLE="$1" KNOWLEDGE_HOST=testhost git -C "$work" push origin main) >"$out" 2>&1 || status=$?
}
full_tmp_token_after_padding_rejected() {
  pad 100000 >"$work/bin/aa-pad"
  printf '%s\n' "$fake_gh" >"$work/bin/zz-token"; commit pad
  small_push 64k empty owner
  check "${FUNCNAME[0]}" refused_for 'cannot read bin/aa-pad to scan it'
}
full_tmp_invalid_fact_rejected() {
  fact '' 2026-10-29 2 >"$work/knowledge/facts/b.md"; commit add
  small_push 64k full owner
  check "${FUNCNAME[0]}" refused_for 'cannot read'
}
small_tmp_copies_are_freed() {
  pad 40000 >"$work/bin/one"; { echo two; pad 40000; } >"$work/bin/two"; commit two
  small_push 64k empty owner
  check "${FUNCNAME[0]}" accepted
}
file_limit_token_rejected() {
  { pad 100000; printf '\n%s\n' "$fake_gh"; } >"$work/bin/big"; commit big
  limited_push owner
  check "${FUNCNAME[0]}" refused_for 'cannot read bin/big to scan it'
}
file_limit_invalid_fact_rejected() {
  # The first commit's fact is small; the file it is checked as, at the new tip, is too big to copy.
  fact m2 2026-10-29 1 >"$work/knowledge/facts/b.md"; commit add
  { fact '' 2026-10-29 1; pad 100000; } >"$work/knowledge/facts/b.md"; commit grow
  limited_push owner
  check "${FUNCNAME[0]}" refused_for 'cannot read'
}
unwritable_tmp_rejected() {
  mkdir -p "$scratch/stand-mktemp" "$scratch/readonly"
  chmod 500 "$scratch/readonly"
  printf '#!/bin/sh\necho "%s"\n' "$scratch/readonly" >"$scratch/stand-mktemp/mktemp"
  chmod +x "$scratch/stand-mktemp/mktemp"
  printf '%s\n' "$fake_gh" >"$work/bin/t"; commit token
  PATH="$scratch/stand-mktemp:$PATH" push owner testhost main
  check "${FUNCNAME[0]}" refused_for 'cannot read bin/t to scan it'
  TMPDIR="$scratch/missing" push owner testhost main
  check "${FUNCNAME[0]} missing folder" refused_for 'cannot make a temporary folder'
}
nul_token_rejected() { # nul_token_rejected LABEL FORMAT
  # shellcheck disable=SC2059 # the format places the NUL byte around the token
  printf "$2" "$fake_gh" >"$work/bin/blob"; commit blob
  LC_ALL=C.UTF-8 push owner testhost main
  check "$1" refused_for 'looks like a GitHub token'
}
added_then_removed_fact_accepted() {
  fact '' 2026-10-29 2 >"$work/knowledge/facts/b.md"; commit add
  git -C "$work" rm -q knowledge/facts/b.md; commit del
  push owner testhost main
  check "${FUNCNAME[0]}" accepted
}
owner_submodule_accepted() { # PATH SHA
  git -C "$work" update-index --add --cacheinfo "160000,$2,$1"
  git -C "$work" commit -q -m gitlink
  push owner testhost main
  check "${FUNCNAME[0]} $1" accepted
}
empty_agent_email_rejected() {
  git -C "$server" config knowledge.agentEmail ''
  echo x >>"$work/knowledge/inbox/i.md"; commit mod
  push agent testhost main
  check "${FUNCNAME[0]}" refused_for 'no commit email configured'
}
with_fresh_repo empty_agent_email_rejected
# broken_hook ROLE CMD PATTERN: run the hook on the client's commit with CMD failing for PATTERN.
broken_hook() {
  local old new real
  real="$(real_command "$2")"
  mkdir -p "$scratch/stand-$2"
  printf '#!/bin/sh\ncase "$*" in %s) exit 3 ;; esac\nexec "%s" "$@"\n' "$3" "$real" >"$scratch/stand-$2/$2"
  chmod +x "$scratch/stand-$2/$2"
  git -C "$server" fetch -q "$work" main
  old="$(server_main)" new="$(git -C "$work" rev-parse HEAD)"
  status=0
  (cd "$server" && printf '%s %s refs/heads/main\n' "$old" "$new" |
    PATH="$scratch/stand-$2:$PATH" GIT_DIR=. KNOWLEDGE_ROLE="$1" KNOWLEDGE_HOST=testhost hooks/pre-receive) >"$out" 2>&1 || status=$?
}
broken_check_rejected() { # LABEL ROLE CMD PATTERN WHY
  echo x >>"$work/knowledge/inbox/i.md"; commit mod
  broken_hook "$2" "$3" "$4"
  check "$1" test "$status" -ne 0
  check "$1 says why" grep -qF -- "knowledge: $5" "$out"
}

for name in file_limit_token_rejected file_limit_invalid_fact_rejected unwritable_tmp_rejected \
  added_then_removed_fact_accepted; do
  with_fresh_repo "$name"
done
if unshare -rm mount -t tmpfs tmpfs /mnt 2>/dev/null; then
  for name in full_tmp_token_after_padding_rejected full_tmp_invalid_fact_rejected small_tmp_copies_are_freed; do
    with_fresh_repo "$name"
  done
else
  printf 'skip - small tmpfs tests: unshare -rm cannot mount a tmpfs here\n'
fi
with_fresh_repo nul_token_rejected token_before_nul_rejected '%s\0tail\n'
with_fresh_repo nul_token_rejected token_after_nul_rejected '\377\376head\0%s\n'
with_fresh_repo owner_submodule_accepted vendor/sub 1111111111111111111111111111111111111111
with_fresh_repo owner_submodule_accepted knowledge/facts/gone.md 1111111111111111111111111111111111111111
with_fresh_repo broken_check_rejected broken_grep_rejected owner grep '*PRIVATE*' 'commit'
with_fresh_repo broken_check_rejected broken_file_list_rejected owner git 'diff-tree*' 'cannot list the files'
with_fresh_repo broken_check_rejected broken_agent_diff_rejected agent git 'diff-tree*-M*' 'cannot read the changes'
with_fresh_repo broken_check_rejected broken_config_rejected agent git '*knowledge.agentEmail' 'cannot read knowledge.agentEmail'
with_fresh_repo broken_check_rejected broken_log_rejected owner git 'log*' 'a check could not run'

require_no_failures
