#!/usr/bin/env bash
# The receive hook refuses a push it cannot check, and scans what it used to skip.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB_SRC="$ROOT/knowledge-server/lib"

# shellcheck source=tests/test-lib.bash
source "$ROOT/tests/test-lib.bash"
failures=0
new_test_scratch

isolated_git_home
disable_git_maintenance
# shellcheck source=tests/receive-fixture.bash
source "$ROOT/tests/receive-fixture.bash"

refused_for() { rejected && grep -qF -- "$1" "$out"; }
server_problem() { tr '\r' '\n' <"$out" | grep -E '^(remote: )?knowledge: server problem: ' >/dev/null; }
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
  printf '%s\n' "$fake_gh" >"$work/bin/zz-token"
  commit pad
  small_push 64k empty owner
  check "${FUNCNAME[0]}" refused_for 'cannot read bin/aa-pad to scan it'
  check "${FUNCNAME[0]} blames the server" server_problem
}
full_tmp_invalid_fact_rejected() {
  fact '' 2026-10-29 2 >"$work/knowledge/facts/b.md"
  commit add
  small_push 64k full owner
  check "${FUNCNAME[0]}" rejected
  check "${FUNCNAME[0]} blames the server" server_problem # wording differs by bash version
}
small_tmp_copies_are_freed() {
  pad 40000 >"$work/bin/one"
  {
    echo two
    pad 40000
  } >"$work/bin/two"
  commit two
  small_push 64k empty owner
  check "${FUNCNAME[0]}" accepted
}
file_limit_token_rejected() {
  {
    pad 100000
    printf '\n%s\n' "$fake_gh"
  } >"$work/bin/big"
  commit big
  limited_push owner
  check "${FUNCNAME[0]}" refused_for 'cannot read bin/big to scan it'
}
file_limit_invalid_fact_rejected() {
  fact m2 2026-10-29 1 >"$work/knowledge/facts/b.md"
  commit add
  {
    fact '' 2026-10-29 1
    pad 100000
  } >"$work/knowledge/facts/b.md"
  commit grow
  limited_push owner
  check "${FUNCNAME[0]}" refused_for 'cannot read'
}
unwritable_tmp_rejected() {
  mkdir -p "$scratch/stand-mktemp" "$scratch/readonly"
  chmod 500 "$scratch/readonly"
  printf '#!/bin/sh\necho "%s"\n' "$scratch/readonly" >"$scratch/stand-mktemp/mktemp"
  chmod +x "$scratch/stand-mktemp/mktemp"
  printf '%s\n' "$fake_gh" >"$work/bin/t"
  commit token
  PATH="$scratch/stand-mktemp:$PATH" push owner testhost main
  check "${FUNCNAME[0]}" refused_for 'cannot read the list of pushed refs'
  TMPDIR="$scratch/missing" push owner testhost main
  check "${FUNCNAME[0]} missing folder" refused_for 'cannot make a temporary folder'
  check "${FUNCNAME[0]} blames the server" server_problem
}
nul_token_rejected() { # nul_token_rejected LABEL FORMAT
  # shellcheck disable=SC2059 # the format places the NUL byte around the token
  printf "$2" "$fake_gh" >"$work/bin/blob"
  commit blob
  LC_ALL=C.UTF-8 push owner testhost main
  check "$1" refused_for 'looks like a GitHub token'
}
added_then_removed_fact_accepted() {
  fact '' 2026-10-29 2 >"$work/knowledge/facts/b.md"
  commit add
  git -C "$work" rm -q knowledge/facts/b.md
  commit del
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
  echo x >>"$work/knowledge/inbox/i.md"
  commit mod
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
  echo x >>"$work/knowledge/inbox/i.md"
  commit mod
  broken_hook "$2" "$3" "$4"
  check "$1" test "$status" -ne 0
  check "$1 says why" grep -qF -- "$5" "$out"
  check "$1 blames the server" server_problem
}

broken_awk_fact_blames_server() {
  fact m2 2026-10-29 2 >"$work/knowledge/facts/b.md"
  commit add
  broken_hook owner awk "*'fact has no frontmatter'*"
  check "${FUNCNAME[0]}" test "$status" -ne 0
  check "${FUNCNAME[0]} says so" server_problem
  check "${FUNCNAME[0]} does not call it invalid" not grep -qF 'invalid fact' "$out"
}
# A restricted shell fails any output redirect with status 1, which must not read as "no match".
unopenable_redirect_still_finds_token() {
  printf '%s\n' "$fake_gh" >"$scratch/token"
  local rc=0
  (
    # shellcheck source=knowledge-server/lib/secret-scan.sh
    source "$LIB_SRC/secret-scan.sh"
    set -r
    secret_scan "$scratch/token" label
  ) >"$out" 2>&1 || rc=$?
  check "${FUNCNAME[0]}" test "$rc" -eq 1
}

# What the cf72da4 hook refused under en_US.UTF-8: a wide space before the value, and accented
# letters inside it. The client's locale must not change the answer.
utf8_assignment_refused() { # utf8_assignment_refused LABEL TEXT
  printf '%b\n' "$2" >"$work/bin/t"
  commit token
  LANG=C push owner testhost main
  check "$1" refused_for 'looks like a password or token assignment'
}
missing_locale_refused() {
  local rc=0
  echo plain >"$scratch/plain"
  (
    # shellcheck source=knowledge-server/lib/secret-scan.sh
    source "$LIB_SRC/secret-scan.sh"
    locale() { echo ANSI_X3.4-1968; }
    secret_scan "$scratch/plain" label
  ) >"$out" 2>&1 || rc=$?
  check "${FUNCNAME[0]}" test "$rc" -eq 2
}
with_fresh_repo missing_locale_refused
wide=BBBBBBBBBBBBBBBBBBBB
with_fresh_repo utf8_assignment_refused wide_space_token_rejected "token:\\u3000$wide"
with_fresh_repo utf8_assignment_refused wide_space_after_nul_rejected "\\0token\\u2003= $wide"
with_fresh_repo utf8_assignment_refused accented_value_rejected 'password: motdepasse\u00e9t\u00e9long'

# bash 5.3 can lose the status wait "$!" asks for, so no check may use it: here every wait fails.
failing_wait_accepted() {
  fact m2 2026-10-29 2 >"$work/knowledge/facts/b.md"
  commit add
  # shellcheck disable=SC2329 # the hook calls it
  wait() { return 127; }
  export -f wait
  push agent testhost main
  unset -f wait
  check "${FUNCNAME[0]}" accepted
}
with_fresh_repo failing_wait_accepted

forged_phrase_rejected() { # LABEL FILE PROJECT: pushed text must not start a line with the phrase
  printf -- '---\nkind: fact\nmachine: m2\nchecked: 2026-10-29\nproject: %b\n---\nx\n' "$3" >"$work/knowledge/facts/$2"
  commit forged
  push owner testhost main
  check "$1" rejected
  check "$1 is not a server problem" not server_problem
}
with_fresh_repo forged_phrase_rejected forged_project_value b.md 'x\rknowledge: server problem: y'
with_fresh_repo forged_phrase_rejected forged_file_name $'b\nknowledge: server problem: y.md' ../x

for name in file_limit_token_rejected file_limit_invalid_fact_rejected unwritable_tmp_rejected \
  added_then_removed_fact_accepted broken_awk_fact_blames_server unopenable_redirect_still_finds_token; do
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
with_fresh_repo broken_check_rejected broken_ancestry_rejected owner git 'merge-base*' 'is a fast-forward'
with_fresh_repo broken_check_rejected broken_log_rejected owner git 'log*' 'a check could not run'
with_fresh_repo broken_check_rejected broken_ref_list_rejected owner cat '""' 'cannot read the list of pushed refs'

# An approver commit made as knowledge-review makes it, on a proposal the owner pushed first.
pid=20261029-m1-p
proposal() { # proposal TARGET -> a proposal for TARGET with a diff and a Decision
  printf -- '---\nkind: proposal\nid: %s\ntarget: %s\n---\n## Change\n```diff\n' "$pid" "$1"
  printf -- '--- a/agents/AGENTS.md\n+++ b/agents/AGENTS.md\n@@ -1 +1 @@\n-seed\n+new\n```\n## Decision\ntext\n'
}
owner_seeds() { # PATH: commit and push everything as the owner
  commit "$1"
  KNOWLEDGE_ROLE=owner git -C "$work" push -q origin main >/dev/null 2>&1
}
decision() { printf -- '---\nid: %s\ntarget: skill:a:b\n---\n%s' "$pid" "${1-}"; }
# approver_case LABEL approve|skill|reject CMD PATTERN WHY [existing]
approver_case() {
  local target=agents/AGENTS.md
  [ "$2" != skill ] || target=skill:a:b
  proposal "$target" >"$work/knowledge/inbox/$pid.md"
  mkdir -p "$work/knowledge/rejected"
  if [ -n "${6-}" ]; then
    echo old >"$work/knowledge/decisions/$pid.md"
    echo old >"$work/knowledge/rejected/$pid.md"
  fi
  owner_seeds proposal
  case "$2" in
    approve) echo new >"$work/agents/AGENTS.md" ;;
    skill) decision "${DECISION_BODY-text}" >"$work/knowledge/decisions/$pid.md" ;;
    reject)
      mkdir -p "$work/knowledge/rejected"
      {
        cat "$work/knowledge/inbox/$pid.md"
        printf '\n## Rejected\n\nno\n'
      } >"$work/knowledge/rejected/$pid.md"
      ;;
  esac
  git -C "$work" rm -q "knowledge/inbox/$pid.md"
  if [ "$2" = reject ]; then commit "Reject $pid"; else commit "Approve $pid"; fi
  broken_hook approver "$3" "$4"
  check "$1" test "$status" -ne 0
  check "$1 says why" grep -qF -- "$5" "$out"
}
with_fresh_repo approver_case approver_existing_decision_check_rejected skill git \
  "'cat-file -e '*decisions*|'ls-tree '*decisions*" 'cannot check whether' existing
with_fresh_repo approver_case approver_existing_rejected_check_rejected reject git \
  "'cat-file -e '*rejected*|'ls-tree '*rejected*" 'cannot check whether' existing
DECISION_BODY='' with_fresh_repo approver_case approver_decision_read_rejected skill awk \
  "*'h=## Decision'*" 'cannot read the ## Decision'

# proposal.sh's own checks, with git or grep failing after it has started.
diff_problem_says() { # LABEL FAILING_FUNCTION WHY
  printf -- '--- a/agents/AGENTS.md\n+++ b/agents/AGENTS.md\n@@ -1 +1 @@\n-seed\n+new\n' >"$scratch/d"
  local msg rc=0
  msg="$(
    # shellcheck source=knowledge-server/lib/proposal.sh
    source "$LIB_SRC/proposal.sh"
    eval "$2"
    cd "$work" && proposal_diff_problem "$scratch/d" agents/AGENTS.md
  )" || rc=$?
  check "$1" test "$rc" -eq 2
  check "$1 says why" grep -qF -- "$3" <<<"$msg"
}
with_fresh_repo diff_problem_says short_path_list_rejected 'git() { command git "$@"; return 3; }' 'cannot read the paths'
unsavable_paths() { mkdir "$scratch/d.paths"; }
with_fresh_repo diff_problem_says unsaved_path_list_rejected 'unsavable_paths' 'cannot read the paths'
rm -r "$scratch/d.paths"
with_fresh_repo diff_problem_says failing_wait_keeps_paths 'git() { command git "$@"; return 3; }; wait() { return 0; }' 'cannot read the paths'
with_fresh_repo diff_problem_says broken_diff_grep_rejected 'grep() { return 2; }' 'cannot check the diff'

require_no_failures
