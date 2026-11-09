#!/usr/bin/env bash
# Tests for knowledge-semantic/deploy/install.sh against a scratch HOME with fake systemctl,
# loginctl and uv. Nothing touches the real user units or environment.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INSTALLER="$ROOT/knowledge-semantic/deploy/install.sh"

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

lacks() {
  [ "$1" != -- ] || shift
  ! grep -qE -- "$1" "$2"
}

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

export HOME="$scratch/home"
export XDG_CONFIG_HOME="$HOME/.config"
export USER=tester
mkdir -p "$HOME" "$scratch/bin" "$scratch/model"
for fake in systemctl uv; do
  printf '#!/usr/bin/env bash\nexit 0\n' >"$scratch/bin/$fake"
done
printf '#!/usr/bin/env bash\necho yes\n' >"$scratch/bin/loginctl"
chmod +x "$scratch/bin/"*
export PATH="$scratch/bin:$PATH"

facts="$scratch/facts"
git init -q "$facts"
unit="$XDG_CONFIG_HOME/systemd/user/knowledge-semantic.service"
args=(--host 127.0.0.1 --model "$scratch/model")

run() { bash "$INSTALLER" "${args[@]}" "$@" >"$scratch/out" 2>&1; }

no_repo_stops_with_a_message() {
  local c=0
  run || c=$?
  check "${FUNCNAME[0]} exit 1" test "$c" -eq 1
  check "${FUNCNAME[0]} message" grep -q 'no facts repo' "$scratch/out"
  check "${FUNCNAME[0]} no unit written" test ! -e "$unit"
}

non_git_repo_is_refused() {
  local c=0
  mkdir -p "$scratch/plain"
  run --repo "$scratch/plain" || c=$?
  check "${FUNCNAME[0]} exit 1" test "$c" -eq 1
  check "${FUNCNAME[0]} message" grep -q 'not a git checkout' "$scratch/out"
  check "${FUNCNAME[0]} no unit written" test ! -e "$unit"
}

repo_defaults_to_agents_common() {
  mkdir -p "$HOME/.agents"
  ln -s "$facts" "$HOME/.agents/common"
  check "${FUNCNAME[0]} installer exits 0" run
  check "${FUNCNAME[0]} serves the facts repo" grep -q -- "--repo $facts " "$unit"
  check "${FUNCNAME[0]} not the code checkout" lacks -- "--repo $ROOT " "$unit"
  check "${FUNCNAME[0]} documentation points at the code" \
    grep -Fxq "Documentation=file://$ROOT/knowledge-semantic/README.md" "$unit"
  # The virtual environment is built outside the checkout, under the installing user's HOME.
  check "${FUNCNAME[0]} ExecStart runs the installed venv" \
    grep -q "^ExecStart=$HOME/.local/share/knowledge-semantic/venv/bin/knowledge-semantic serve " "$unit"
  check "${FUNCNAME[0]} no placeholder left anywhere" lacks '@[A-Za-z_]+@' "$unit"
}

no_repo_stops_with_a_message
non_git_repo_is_refused
repo_defaults_to_agents_common

if [ "$failures" -gt 0 ]; then
  printf '%d check(s) failed\n' "$failures"
  exit 1
fi
printf 'all passed\n'
