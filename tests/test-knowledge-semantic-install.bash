#!/usr/bin/env bash
# Exercise the installer with a disposable checkout and substitute uv and systemctl.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INSTALLER="$ROOT/knowledge-semantic/deploy/install.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

export HOME="$scratch/home" XDG_CONFIG_HOME="$scratch/config"
export XDG_DATA_HOME="$scratch/data %n" XDG_STATE_HOME="$scratch/state"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_TERMINAL_PROMPT=0
export GIT_AUTHOR_NAME=Tester GIT_AUTHOR_EMAIL=tester@example.invalid
export GIT_COMMITTER_NAME=Tester GIT_COMMITTER_EMAIL=tester@example.invalid
export CALLS="$scratch/calls"
unset KNOWLEDGE_CONFIG KNOWLEDGE_REPO KNOWLEDGE_HOSTNAME KNOWLEDGE_BRANCH KNOWLEDGE_REMOTE
model="$scratch/model \"cpu\""
facts="$XDG_DATA_HOME/facts checkout"
mkdir -p "$HOME" "$XDG_CONFIG_HOME/agent-knowledge" "$scratch/bin" "$model" "$facts/knowledge/facts"
printf '[]\n' >"$model/modules.json"
git init -q -b main "$facts"
git -C "$facts" commit -q --allow-empty -m seed
for command in systemctl uv; do
  cat >"$scratch/bin/$command" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
printf '%s %s\n' "${0##*/}" "$*" >>"$CALLS"
if [[ ${0##*/} == systemctl && ${MANAGER_DOWN:-0} == 1 ]]; then
  exit 1
fi
if [[ ${0##*/} == uv ]]; then
  printf 'environment %s\n' "$UV_PROJECT_ENVIRONMENT" >>"$CALLS"
  mkdir -p "$UV_PROJECT_ENVIRONMENT/bin"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$UV_PROJECT_ENVIRONMENT/bin/knowledge-semantic"
  chmod +x "$UV_PROJECT_ENVIRONMENT/bin/knowledge-semantic"
fi
SH
done
for command in loginctl tailscale knowledge-sync; do
  printf '#!/usr/bin/env bash\ntouch %q\nexit 99\n' "$scratch/forbidden" >"$scratch/bin/$command"
done
chmod +x "$scratch/bin/"*
export PATH="$scratch/bin:$PATH"

unit="$XDG_CONFIG_HOME/systemd/user/knowledge-semantic.service"
config="$XDG_CONFIG_HOME/agent-knowledge/config.json"

reject() {
  local message="$1"
  shift
  if bash "$INSTALLER" "$@" >"$scratch/out" 2>&1; then
    printf 'expected installer to fail: %s\n' "$message" >&2
    exit 1
  fi
  grep -qF -- "$message" "$scratch/out"
  test ! -e "$unit"
  test ! -e "$CALLS"
}

reject '--model' --repo "$facts"
reject 'facts checkout' --model "$model"
reject 'facts checkout' --model "$model" --repo "$scratch/missing"
reject 'modules.json' --repo "$facts" --model "$scratch/model-missing"
reject 'port' --repo "$facts" --model "$model" --port 65536
printf '{"version":2}\n' >"$config"
reject 'version' --repo "$facts" --model "$model"

printf '{"version":1,"facts_repo":"facts checkout"}\n' >"$config"
if MANAGER_DOWN=1 bash "$INSTALLER" --model "$model" >"$scratch/out" 2>&1; then
  printf 'expected installer to report an unavailable user manager\n' >&2
  exit 1
fi
grep -Fq 'systemd user manager' "$scratch/out"
test ! -e "$unit"
test ! -d "$XDG_DATA_HOME/knowledge-semantic/venv"
rm -- "$CALLS"

bash "$INSTALLER" --model "$model" >"$scratch/out"
grep -Fxq 'systemctl --user restart knowledge-semantic.service' "$CALLS"
grep -Fxq "environment $XDG_DATA_HOME/knowledge-semantic/venv" "$CALLS"
grep -Fq -- '"--host" "127.0.0.1" "--port" "8765"' "$unit"
grep -Fq -- '"--repo" "'"${XDG_DATA_HOME//%/%%}"'/facts checkout"' "$unit"
grep -Fq -- '"--model" "'"$scratch"'/model \"cpu\""' "$unit"
grep -Fq -- "\"--db\" \"$XDG_STATE_HOME/knowledge-semantic/index.sqlite\"" "$unit"
grep -Fxq 'Environment=HF_HUB_OFFLINE=1' "$unit"
grep -Fq 'http://127.0.0.1:8765' "$scratch/out"
test ! -e "$scratch/forbidden"
if command -v systemd-analyze >/dev/null; then
  systemd-analyze verify --man=no "$unit"
fi
printf 'semantic installer passed\n'
