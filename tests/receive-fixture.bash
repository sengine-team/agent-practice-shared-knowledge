# shellcheck shell=bash
# shellcheck disable=SC2034 # the suites that source this read its variables
# Server and client fixture shared by the receive hook suites. Needs ROOT, scratch and test-lib.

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
  echo 'decision one' >"$work/knowledge/decisions/d1.md"
  echo 'host rules' >"$work/agents/machines/testhost.md"
  printf '#!/bin/sh\necho tool v1\n' >"$work/bin/tool.sh"
  chmod +x "$work/bin/tool.sh"
  commit seed
  KNOWLEDGE_ROLE=owner KNOWLEDGE_HOST=testhost git -C "$work" push -q origin main >"$scratch/seed.out" 2>&1 || {
    cat "$scratch/seed.out" >&2
    return 1
  }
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

# Sample credentials are assembled at run time, so this file itself passes the secret scan.
fake_gh="gh""p_$(printf 'A%.0s' {1..36})"
fake_key_header="-----BEGIN OPENSSH ""PRIVATE KEY-----"
