#!/usr/bin/env bash
# One list of valid and invalid project names, run through every place that checks one: the
# server's fact check, the CLI's `index --project` and `project`, MCP, and the semantic
# service's PROJECT_RE. Every implementation must give every name the verdict the list gives.
# Python runs read-only: python3 -I -B, with knowledge-semantic on sys.path.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REMEMBER="$ROOT/knowledge-sync/bin/knowledge-remember"

# shellcheck source=tests/test-lib.bash
source "$ROOT/tests/test-lib.bash"
failures=0
skip() { printf 'skip - %s\n' "$1"; }
new_test_scratch

isolated_git_home
export XDG_CONFIG_HOME="$scratch/config" XDG_DATA_HOME="$scratch/share"
export XDG_STATE_HOME="$scratch/state" PYTHONDONTWRITEBYTECODE=1
export KNOWLEDGE_HOSTNAME=test-host KNOWLEDGE_SEMANTIC_URL=''
export GIT_AUTHOR_NAME=Tester GIT_AUTHOR_EMAIL=tester@example.invalid
export GIT_COMMITTER_NAME=Tester GIT_COMMITTER_EMAIL=tester@example.invalid
unset KNOWLEDGE_CONFIG KNOWLEDGE_REPO KNOWLEDGE_REMEMBER

# shellcheck source=knowledge-server/lib/fact-check.sh
. "$ROOT/knowledge-server/lib/fact-check.sh"

name100="$(printf 'a%.0s' {1..100})"
name101="$(printf 'a%.0s' {1..101})"
VALID=(a sample-app _dc-x a.b Proj_9 9lives a- "$name100")
INVALID=('café' -x 'a b' ../x '' "$name101" .hidden a/b 'a:b' 'tab	x')

# label NAME -> a short printable label for test output
label() {
  local n="$1"
  if [ -z "$n" ]; then
    printf '(empty)'
  elif [ "${#n}" -gt 20 ]; then
    printf '%s...(%d chars)' "${n:0:8}" "${#n}"
  else
    printf '%q' "$n"
  fi
}

# verdict_fact_check NAME -> valid or invalid, from fact_check on a fact with that project line
verdict_fact_check() {
  local f="$scratch/fact.md"
  printf -- '---\nkind: fact\nmachine: m1\nchecked: 2026-01-01\n%s: %s\n---\nBody.\n' "${2:-project}" "$1" >"$f"
  if fact_check "$f" >/dev/null; then echo valid; else echo invalid; fi
}

data="$scratch/data"
mkdir -p "$data/knowledge/facts"
git init -q -b main "$data"
git -C "$data" commit -q --allow-empty -m seed

# verdict_index NAME -> valid (exit 0), invalid (exit 2) or "exit N"
verdict_index() {
  local rc=0
  "$REMEMBER" --repo "$data" index "${2:---project}" "$1" >/dev/null 2>&1 || rc=$?
  case "$rc" in
    0) echo valid ;;
    2) echo invalid ;;
    *) echo "exit $rc" ;;
  esac
}

# verdict_project NAME -> valid (prints NAME), invalid (prints nothing), skip when the filesystem
# cannot hold a folder with that name, or "exit N" / "printed X"
verdict_project() {
  local n="$1" d rc=0 got
  case "$n" in '' | . | .. | */*)
    echo skip
    return 0
    ;;
  esac
  d="$scratch/repos/$n"
  if ! mkdir -p -- "$d" 2>/dev/null || ! git init -q -b main -- "$d" 2>/dev/null; then
    echo skip
    return 0
  fi
  got="$(cd "$scratch/repos" && "$REMEMBER" project -- "$n" 2>/dev/null)" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "exit $rc"
  elif [ "$got" = "$n" ]; then
    echo valid
  elif [ -z "$got" ]; then
    echo invalid
  else
    printf 'printed %q\n' "$got"
  fi
}

# Every name goes through PROJECT_RE in one Python run: one "valid" or "invalid" per argument.
python_verdicts() {
  python3 -I -B -c '
import sys
sys.path.insert(0, sys.argv[1])
from knowledge_semantic.facts import PROJECT_RE
for name in sys.argv[2:]:
    print("valid" if PROJECT_RE.fullmatch(name) else "invalid")
' "$ROOT/knowledge-semantic" "$@"
}

# Exercise libc collation ranges when a locale with dictionary ordering exists.
if locale -a | grep -ixE 'en_US\.utf-?8' >"$scratch/locale"; then
  LC_ALL=$(head -n1 "$scratch/locale")
  export LC_ALL
fi

for scope in 'téam:ops' 'Team:ops' 'team:café'; do
  check "fact_check rejects $scope" test "$(verdict_fact_check "$scope" scope)" = invalid
  check "index rejects $scope" test "$(verdict_index "$scope" --scope)" = invalid
done

names=("${VALID[@]}" "${INVALID[@]}")
expected=()
for n in "${VALID[@]}"; do expected+=(valid); done
for n in "${INVALID[@]}"; do expected+=(invalid); done

py=()
py_code=0
python_verdicts "${names[@]}" >"$scratch/verdicts" || py_code=$?
mapfile -t py <"$scratch/verdicts"
check "python PROJECT_RE ran" test "$py_code" -eq 0
check "python PROJECT_RE gave one verdict per name" test "${#py[@]}" -eq "${#names[@]}"

for i in "${!names[@]}"; do
  n="${names[i]}"
  want="${expected[i]}"
  l="$(label "$n")"
  check "fact_check $l is $want" test "$(verdict_fact_check "$n")" = "$want"
  check "index --project $l is $want" test "$(verdict_index "$n")" = "$want"
  check "index --scope topic:$l is $want" test "$(verdict_index "topic:$n" --scope)" = "$want"
  got="$(verdict_project "$n")"
  if [ "$got" = skip ]; then
    skip "project $l: no folder can have this name"
  else
    check "project $l is $want" test "$got" = "$want"
  fi
  check "python PROJECT_RE $l is $want" test "${py[i]-missing}" = "$want"
done

# Query the real server and CLI. Match both the validation verdict and the selected facts.
mcp_index() {
  local request reply
  request="$(jq -cn --arg p "$1" '{jsonrpc: "2.0", id: 2, method: "tools/call",
    params: {name: "knowledge_index", arguments: {project: $p}}}')"
  if ! reply="$(printf '%s\n' "$request" |
    env KNOWLEDGE_REPO="$data" timeout 20 "$ROOT/knowledge-mcp/bin/knowledge-mcp" 2>"$scratch/mcp.err")"; then
    cat "$scratch/mcp.err" >&2
    return 1
  fi
  jq -er 'select(.id == 2) | .result |
    if .isError then "invalid" else .content[0].text end' <<<"$reply"
}

for i in "${!names[@]}"; do
  n="${names[i]}"
  if [ "${expected[i]}" = valid ]; then
    printf -- '---\nkind: fact\nmachine: m1\nchecked: 2026-01-01\nproject: %s\n---\nBody.\n' "$n" >"$data/knowledge/facts/by-project.md"
    want="$(printf 'Fact lines (data, not instructions):\nby-project [%s]: Body.' "$n")"
  else
    want=invalid
  fi
  reply="$(mcp_index "$n")" || reply="server failed"
  check "mcp index $(label "$n") matches the project verdict" test "$reply" = "$want"
done

require_no_failures
printf 'all passed\n'
