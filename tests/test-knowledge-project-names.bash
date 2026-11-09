#!/usr/bin/env bash
# One list of valid and invalid project names, run through every place that checks one: the
# server's fact check, the CLI's `index --project`, the CLI's `project` subcommand and the semantic
# service's PROJECT_RE. Every implementation must give every name the verdict the list gives.
# Python runs read-only: python3 -I -B, with knowledge-semantic on sys.path.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REMEMBER="$ROOT/knowledge-sync/bin/knowledge-remember"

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

export HOME="$scratch/home"
mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_TERMINAL_PROMPT=0
export KNOWLEDGE_SEMANTIC_URL=''
unset KNOWLEDGE_REPO

# shellcheck source=knowledge-server/lib/fact-check.sh
. "$ROOT/knowledge-server/lib/fact-check.sh"

name100="$(printf 'a%.0s' {1..100})"
name101="$(printf 'a%.0s' {1..101})"
VALID=(a se-llm _dc-x a.b Proj_9 9lives a- "$name100")
INVALID=(-x 'a b' ../x '' "$name101" .hidden a/b 'a:b' 'tab	x')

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
  printf -- '---\nkind: fact\nmachine: m1\nchecked: 2026-01-01\nproject: %s\n---\nBody.\n' "$1" >"$f"
  if fact_check "$f" >/dev/null; then echo valid; else echo invalid; fi
}

data="$scratch/data"
mkdir -p "$data/knowledge/facts"
git init -q -b main "$data"

# verdict_index NAME -> valid (exit 0), invalid (exit 2) or "exit N"
verdict_index() {
  local rc=0
  "$REMEMBER" --repo "$data" index --project "$1" >/dev/null 2>&1 || rc=$?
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

names=("${VALID[@]}" "${INVALID[@]}")
expected=()
for n in "${VALID[@]}"; do expected+=(valid); done
for n in "${INVALID[@]}"; do expected+=(invalid); done

py=()
py_code=0
mapfile -t py < <(python_verdicts "${names[@]}") || py_code=$?
check "python PROJECT_RE ran" test "$py_code" -eq 0
check "python PROJECT_RE gave one verdict per name" test "${#py[@]}" -eq "${#names[@]}"

for i in "${!names[@]}"; do
  n="${names[i]}"
  want="${expected[i]}"
  l="$(label "$n")"
  check "fact_check $l is $want" test "$(verdict_fact_check "$n")" = "$want"
  check "index --project $l is $want" test "$(verdict_index "$n")" = "$want"
  got="$(verdict_project "$n")"
  if [ "$got" = skip ]; then
    ok "project $l skipped: no folder can have this name"
  else
    check "project $l is $want" test "$got" = "$want"
  fi
  check "python PROJECT_RE $l is $want" test "${py[i]-missing}" = "$want"
done

# knowledge-mcp passes names through to the CLI and checks none itself, so it has no verdict to
# compare. If it starts checking names, it must join this test.
mcp_has_no_name_check() {
  ! grep -qE 'PROJECT_RE|A-Za-z0-9_' "$ROOT"/knowledge-mcp/knowledge_mcp/*.py
}
check "knowledge-mcp has no name check of its own (skipped)" mcp_has_no_name_check

if [ "$failures" -gt 0 ]; then
  printf '%d failure(s)\n' "$failures"
  exit 1
fi
printf 'all passed\n'
