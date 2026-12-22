#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2088 # expected doc text holds literal backticks, $names and ~ paths
# Content tests for the docs: the READMEs must keep covering the operations they document.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
README="$ROOT/knowledge-sync/README.md"

# shellcheck source=tests/test-lib.bash
source "$ROOT/tests/test-lib.bash"
failures=0
new_test_scratch

lacks() { ! grep -qE "$1" "$2"; }

sync_readme_covers_operations() {
  local want
  # shellcheck disable=SC2016 # the README holds this text literally
  for want in \
    '$(git rev-parse --git-dir)/knowledge.lock' \
    '`on-write` mode' \
    'a separate worktree' \
    'Managed conflict recovery' \
    'Keep the live checkout clean'; do
    check "${FUNCNAME[0]} mentions $want" grep -qF -- "$want" "$README"
  done
  local code
  for code in 0 1 2; do
    check "${FUNCNAME[0]} exit code row $code" grep -q "^| $code |" "$README"
  done
}

sync_readme_names_this_repo() {
  check "${FUNCNAME[0]} says where facts live" grep -q 'separate Git checkout' "$README"
  check "${FUNCNAME[0]} no longer calls itself the repo that holds the facts" \
    lacks 'checkout of this repo|Change this repo' "$README"
  local want
  for want in --scope --no-scope --project --no-project --all 'show SLUG'; do
    check "${FUNCNAME[0]} documents $want" grep -qF -- "$want" "$README"
  done
}

# section FILE HEADING-PREFIX -> the lines from that heading up to the next heading of any level;
# a # line inside a fenced code block is not a heading
section() {
  awk -v h="$2" '
    !f && index($0, h) == 1 { f = 1; print; next }
    f && /^```/ { c = !c; print; next }
    f && !c && /^#/ { exit }
    f' "$1"
}
has() { grep -qF -- "$1" <<<"$2"; }

sync_readme_projects_explains_default() {
  local s
  # Joined into one line, so a phrase may wrap; matched without case, so it may start a sentence.
  s="$(section "$README" '### Projects' | tr '\n' ' ' | tr -s ' ' | tr '[:upper:]' '[:lower:]')"
  check "${FUNCNAME[0]} section found" test -n "$s"
  for want in 'no scope by default' 'most facts describe a machine' 'agents usually run inside some repo' \
    'a missing tag only costs ranking' 'a wrong tag adds noise to every session in that project' \
    'knowledge-remember project'; do
    check "${FUNCNAME[0]} says $want" has "$want" "$s"
  done
  check "${FUNCNAME[0]} no relative link to a knowledge/README.md this repo lacks" \
    lacks '\]\(\.\./knowledge/README\.md' "$README"
  check "${FUNCNAME[0]} links the installation guide" grep -qF '(../docs/install.md)' "$README"
}

semantic_readme_cli_sends_no_project() {
  local r="$ROOT/knowledge-semantic/README.md"
  # shellcheck disable=SC2016 # backticks are literal Markdown in the expected text
  check "${FUNCNAME[0]} says the CLI never sends project" grep -qF 'never sends `project` or `scope`' "$r"
  check "${FUNCNAME[0]} sync README says the boost follows the merge" \
    grep -qF 'semantic results first, then applies the selected boost.' "$README"
}

sync_readme_covers_operations
sync_readme_names_this_repo
sync_readme_projects_explains_default
semantic_readme_cli_sends_no_project

if [ "$failures" -gt 0 ]; then
  printf '%d check(s) failed\n' "$failures"
  exit 1
fi
printf 'all passed\n'
