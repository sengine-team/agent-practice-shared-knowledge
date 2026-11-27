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
skip() { printf 'skip - %s\n' "$1"; }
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
    skip "project $l: no folder can have this name"
  else
    check "project $l is $want" test "$got" = "$want"
  fi
  check "python PROJECT_RE $l is $want" test "${py[i]-missing}" = "$want"
done

# knowledge-mcp checks no project name itself: it hands each one to the CLI unchanged, so it has
# no verdict of its own to compare. This proves it by behaviour. A fake CLI records its argv, and
# knowledge_index runs once per name through the server, in knowledge-mcp's own venv python. The
# only name the server stops is the empty one: every string argument must be non-empty.
MCP_PY="$ROOT/knowledge-mcp/.venv/bin/python"
fake_cli="$scratch/fake-cli"
printf '#!/usr/bin/env bash\nprintf "%%s\\0" "$@" >"%s"\n' "$scratch/argv" >"$fake_cli"
chmod 0755 "$fake_cli"

# mcp_index NAME -> runs knowledge_index with project NAME; the reply's text, or "error" when the
# tool reports an error
mcp_index() {
  local req reply
  req="$(jq -cn --arg p "$1" '{jsonrpc: "2.0", id: 2, method: "tools/call",
    params: {name: "knowledge_index", arguments: {project: $p}}}')"
  reply="$(printf '%s\n' \
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"0"}}}' \
    '{"jsonrpc":"2.0","method":"notifications/initialized"}' "$req" |
    env KNOWLEDGE_REMEMBER="$fake_cli" KNOWLEDGE_REPO="$data" timeout 20 "$MCP_PY" -B "$ROOT/knowledge-mcp/run.py" 2>/dev/null)" ||
    return 1
  jq -r 'select(.id == 2) | if (.error or .result.isError) then "error" else "ran" end' <<<"$reply"
}

# argv_is ARGS... -> the fake CLI's last argv was exactly ARGS
argv_is() {
  local got=() want=("$@")
  [ -f "$scratch/argv" ] || return 1
  mapfile -d '' -t got <"$scratch/argv"
  [ "${#got[@]}" -eq "${#want[@]}" ] || return 1
  local k
  for k in "${!want[@]}"; do [ "${got[k]}" = "${want[k]}" ] || return 1; done
}

if [ ! -x "$MCP_PY" ]; then
  bad "knowledge-mcp venv python missing at $MCP_PY: run just -f knowledge-mcp/justfile test first"
elif ! command -v jq >/dev/null 2>&1; then
  bad "jq missing: the knowledge-mcp check needs it"
else
  for n in "${names[@]}"; do
    l="$(label "$n")"
    rm -f "$scratch/argv"
    reply="$(mcp_index "$n")" || reply="server failed"
    if [ -z "$n" ]; then
      check "mcp $l refused before the CLI" test "$reply" = error -a ! -e "$scratch/argv"
    else
      check "mcp $l ran the CLI" test "$reply" = ran
      check "mcp $l reached the CLI unchanged" argv_is index --project "$n"
    fi
  done
fi

if [ "$failures" -gt 0 ]; then
  printf '%d failure(s)\n' "$failures"
  exit 1
fi
printf 'all passed\n'
