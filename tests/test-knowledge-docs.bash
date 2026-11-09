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

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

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

not() { ! "$@"; }

# steps_in_order FILE -> the "## Step N: " headings are exactly 1..9, in order, once each.
steps_in_order() {
  local line n=0 count=0 seq_ok=1
  while IFS= read -r line; do
    count=$((count + 1))
    n="${line#\#\# Step }"
    n="${n%%:*}"
    [ "$n" -eq "$count" ] || seq_ok=0
  done < <(grep -E '^## Step [0-9]+: ' "$1")
  [ "$seq_ok" -eq 1 ] && [ "$count" -eq 9 ]
}

rollout_lists_steps() {
  local want
  check "${FUNCNAME[0]} has step headings 1 to 9, once each, in order" steps_in_order "$ROLLOUT"
  local dup="$scratch/rollout-dup.md"
  sed 's/^## Step 9: /## Step 8: /' "$ROLLOUT" >"$dup"
  check "${FUNCNAME[0]} rejects a repeated step heading" not steps_in_order "$dup"
  sed 's/^## Step 5: /## Step 6: /; s/^## Step 6: Push/## Step 5: Push/' "$ROLLOUT" >"$dup"
  check "${FUNCNAME[0]} rejects swapped step headings" not steps_in_order "$dup"
  for want in omarchy-main omarchy-basement omarchy-legion-laptop omarchy-asus-l203m \
    'knowledge-sync/install.sh' 'knowledge-server/install-server.sh' 'pkexec-queued' \
    'knowledge-semantic/deploy/install.sh' 'work/agent-knowledge-move' '/hooks' '/mcp' \
    'grok-support.md' 'backfill.md' 'old_check_accepts_project' \
    'git worktree add' 'scripts/build-plugin' 'Needs owner approval' \
    'git show b4b5d1e:knowledge-server/lib/fact-check.sh' 'knowledge-sync-receipt-before' \
    'rebuild and reinstall the plugin'; do
    check "${FUNCNAME[0]} mentions $want" grep -qF -- "$want" "$ROLLOUT"
  done
  check "${FUNCNAME[0]} never tells anyone to use sudo" lacks '(^|[^a-z`])sudo [a-z]' "$ROLLOUT"
  check "${FUNCNAME[0]} no local tag a bundle clone lacks" lacks 'import-baseline' "$ROLLOUT"
}

semantic_readme_cli_sends_no_project() {
  local r="$ROOT/knowledge-semantic/README.md"
  # shellcheck disable=SC2016 # backticks are literal Markdown in the expected text
  check "${FUNCNAME[0]} says the CLI never sends project" grep -qF 'never sends `project`' "$r"
  check "${FUNCNAME[0]} sync README says the boost follows the merge" \
    grep -qF 'never sends the' "$README"
}

sync_readme_covers_operations
sync_readme_names_this_repo
semantic_readme_cli_sends_no_project
rollout_lists_steps

if [ "$failures" -gt 0 ]; then
  printf '%d check(s) failed\n' "$failures"
  exit 1
fi
printf 'all passed\n'
