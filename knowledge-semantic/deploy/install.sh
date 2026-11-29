#!/usr/bin/env bash
# Install and start the optional semantic search service for the current user.
#
# Usage: install.sh --model DIR [--config FILE] [--repo DIR] [--host ADDR] [--port PORT]
# Supply a local model snapshot containing modules.json. The shared config resolves
# the facts checkout. The service defaults to 127.0.0.1:8765.
set -euo pipefail

here="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
project="$(dirname "$here")"
# shellcheck source=knowledge-sync/lib/config.sh
. "$project/../knowledge-sync/lib/config.sh"

die() {
  printf 'knowledge-semantic install: %s\n' "$*" >&2
  exit 1
}

config_args=()
host=127.0.0.1
port=8765
model=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -h | --help)
      awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "${BASH_SOURCE[0]}"
      exit 0
      ;;
    --config | --repo | --host | --port | --model)
      [ -n "${2:-}" ] || die "$1 needs a value"
      case "$1" in
        --config | --repo) config_args+=("$1" "$2") ;;
        --host) host="$2" ;;
        --port) port="$2" ;;
        --model) model="$2" ;;
      esac
      shift 2
      ;;
    *) die "unknown option: $1" ;;
  esac
done

[ -n "$model" ] || die "--model is required"
if [[ ! "$port" =~ ^[0-9]{1,5}$ ]] || ((10#$port < 1 || 10#$port > 65535)); then
  die "port must be 1–65535"
fi
[[ "$host" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || die "host must be an IPv4 address or DNS name"
[ -f "$model/modules.json" ] && [ -r "$model/modules.json" ] ||
  die "model directory must contain a readable modules.json"
model="$(realpath -e -- "$model")" || die "cannot resolve the model directory"

resolved="$(ak_config_resolve "${config_args[@]}")" || exit 2
repo="$(jq -r .facts_repo <<<"$resolved")"
repo_top="$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null)" || die "invalid facts checkout: $repo"
repo="$(realpath -e -- "$repo")" || die "cannot resolve the facts checkout"
[ "$repo_top" = "$repo" ] && [ -d "$repo/knowledge/facts" ] ||
  die "expected a facts checkout with knowledge/facts at $repo"
# Require the code and the facts to live in separate checkouts.
release="$(dirname "$project")"
case "$repo/" in "$release/"*) die "the facts checkout must be separate from the release" ;; esac
case "$release/" in "$repo/"*) die "the release must be separate from the facts checkout" ;; esac

venv="${XDG_DATA_HOME:-$HOME/.local/share}/knowledge-semantic/venv"
db="${XDG_STATE_HOME:-$HOME/.local/state}/knowledge-semantic/index.sqlite"
unit_dir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
command -v uv >/dev/null || die "uv is required"
command -v systemctl >/dev/null || die "systemctl is required"

unit_word() {
  local value="$1"
  [[ "$value" != *[[:cntrl:]]* ]] || die "control characters are unsupported in service paths"
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  value="${value//%/%%}"
  printf '"%s" ' "$value"
}

# ':' disables systemd's environment expansion. Each argument is a quoted unit word.
args="$(unit_word "$venv/bin/knowledge-semantic" &&
  unit_word serve && unit_word --repo && unit_word "$repo" &&
  unit_word --host && unit_word "$host" && unit_word --port && unit_word "$port" &&
  unit_word --model && unit_word "$model" && unit_word --db && unit_word "$db")" || exit 1

systemctl --user show-environment >/dev/null || die "cannot reach the systemd user manager"
mkdir -p "$(dirname "$venv")" "$unit_dir"
UV_PROJECT_ENVIRONMENT="$venv" uv sync --frozen --no-dev --project "$project"
tmp="$(mktemp "$unit_dir/.knowledge-semantic.XXXXXX")"
trap 'rm -f -- "$tmp"' EXIT
while IFS= read -r line; do
  if [ "$line" = 'ExecStart=@ARGS@' ]; then
    printf 'ExecStart=:%s\n' "${args% }"
  else
    printf '%s\n' "$line"
  fi
done <"$here/knowledge-semantic.service" >"$tmp"
if ! cmp -s "$tmp" "$unit_dir/knowledge-semantic.service"; then
  chmod 0644 "$tmp"
  mv -fT -- "$tmp" "$unit_dir/knowledge-semantic.service"
fi
systemctl --user daemon-reload
systemctl --user enable knowledge-semantic.service >/dev/null
systemctl --user restart knowledge-semantic.service
printf 'Started knowledge-semantic at http://%s:%s. Check /health for index status.\n' "$host" "$port"
