#!/usr/bin/env bash
# Content tests for the docs: knowledge-sync/README.md must keep covering the operations it
# documents, and docs/rollout.md must list every cutover step.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
README="$ROOT/knowledge-sync/README.md"
ROLLOUT="$ROOT/docs/rollout.md"

failures=0
ok() { printf 'ok   - %s\n' "$1"; }
bad() {
  printf 'FAIL - %s\n' "$1"
  failures=$((failures + 1))
}
check() {
  local description="$1"
  shift
  if "$@"; then ok "$description"; else bad "$description"; fi
}

lacks() { ! grep -qE "$1" "$2"; }

sync_readme_covers_operations() {
  local want
  # shellcheck disable=SC2016 # the README holds this text literally
  for want in \
    '$(git rev-parse --git-dir)/knowledge.lock' \
    'Every 5 minutes' \
    'work in a separate worktree' \
    'moves it to a conflict branch' \
    'Keep the live checkout clean'; do
    check "${FUNCNAME[0]} mentions $want" grep -qF -- "$want" "$README"
  done
  local code
  for code in 0 1 2; do
    check "${FUNCNAME[0]} exit code row $code" grep -q "^| $code |" "$README"
  done
}

sync_readme_names_this_repo() {
  check "${FUNCNAME[0]} says the facts live in the common repo" grep -q 'common repo' "$README"
  check "${FUNCNAME[0]} no longer calls itself the repo that holds the facts" \
    lacks 'checkout of this repo|Change this repo' "$README"
  local want
  for want in --project --no-project --all 'show SLUG'; do
    check "${FUNCNAME[0]} documents $want" grep -qF -- "$want" "$README"
  done
}

rollout_lists_steps() {
  local want
  for want in omarchy-main omarchy-basement omarchy-legion-laptop omarchy-asus-l203m \
    'knowledge-sync/install.sh' 'knowledge-server/install-server.sh' 'pkexec-queued' \
    'knowledge-semantic/deploy/install.sh' 'work/agent-knowledge-move' '/hooks' '/mcp' \
    'grok-support.md' 'backfill.md' 'old_check_accepts_project' \
    'git worktree add' 'scripts/build-plugin' 'Needs owner approval'; do
    check "${FUNCNAME[0]} mentions $want" grep -qF -- "$want" "$ROLLOUT"
  done
  check "${FUNCNAME[0]} never tells anyone to use sudo" lacks '(^|[^a-z`])sudo [a-z]' "$ROLLOUT"
}

sync_readme_covers_operations
sync_readme_names_this_repo
rollout_lists_steps

if [ "$failures" -gt 0 ]; then
  printf '%d check(s) failed\n' "$failures"
  exit 1
fi
printf 'all passed\n'
