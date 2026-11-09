#!/usr/bin/env bash
# Install the knowledge-semantic service for the current user. Idempotent. Meant for the one
# host that serves semantic search (omarchy-basement).
#
# Usage: install.sh [--host ADDR] [--port PORT] [--model PATH_OR_NAME] [--repo DIR]
# Defaults: this host's Tailscale IPv4 address, port 8765, the cached BAAI/bge-m3 snapshot that
# carries the sentence-transformers files, and the facts repo at the target of ~/.agents/common.
# The code comes from the checkout this script is in (a release checkout of agent-knowledge); the
# facts come from --repo. They are two different folders.
# The virtual environment lives in ~/.local/share/knowledge-semantic/venv, outside the checkout,
# so the sync checkout stays clean.
set -euo pipefail

here="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
project="$(dirname "$here")"
repo=""
host=""
port=8765
model=""

die() {
  printf 'knowledge-semantic install: %s\n' "$*" >&2
  exit 1
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --host) [ "$#" -ge 2 ] || die "--host needs an address"; host="$2"; shift 2 ;;
    --port) [ "$#" -ge 2 ] || die "--port needs a number"; port="$2"; shift 2 ;;
    --model) [ "$#" -ge 2 ] || die "--model needs a path or name"; model="$2"; shift 2 ;;
    --repo) [ "$#" -ge 2 ] || die "--repo needs a directory"; repo="$2"; shift 2 ;;
    *) die "unknown option: $1" ;;
  esac
done

if [ -z "$repo" ]; then
  [ -e "$HOME/.agents/common" ] || die "no facts repo: pass --repo, or point $HOME/.agents/common at the common checkout"
  repo="$(readlink -f "$HOME/.agents/common")"
fi
if [ -z "$host" ]; then
  host="$(tailscale ip -4 2>/dev/null | head -n 1)" || true
  [ -n "$host" ] || die "no Tailscale address found; pass --host"
fi
[[ "$port" =~ ^[0-9]+$ ]] || die "bad port: $port"
if [ -z "$model" ]; then
  # The snapshot with modules.json is the one sentence-transformers can load by path.
  for m in "$HOME"/.cache/huggingface/hub/models--BAAI--bge-m3/snapshots/*/modules.json; do
    [ -f "$m" ] && model="$(dirname "$m")"
  done
  [ -n "$model" ] || die "no cached BAAI/bge-m3 snapshot with modules.json; pass --model"
fi
case "$model$repo" in *[[:space:]]*) die "paths with spaces are not supported in the unit" ;; esac
git -C "$repo" rev-parse --git-dir >/dev/null 2>&1 || die "$repo is not a git checkout"

# A user service runs at boot and after logout only with lingering on.
if [ "$(loginctl show-user "$USER" -p Linger --value 2>/dev/null)" != yes ]; then
  die "lingering is off for $USER, so the service would stop at logout; run: loginctl enable-linger $USER"
fi

venv="$HOME/.local/share/knowledge-semantic/venv"
mkdir -p "$(dirname "$venv")"
UV_PROJECT_ENVIRONMENT="$venv" uv sync --frozen --no-dev --project "$project"

unit_dir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
mkdir -p "$unit_dir"
tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
sed -e "s|@VENV@|$venv|g" -e "s|@REPO@|$repo|g" -e "s|@PROJECT@|$project|g" -e "s|@HOST@|$host|g" \
  -e "s|@PORT@|$port|g" -e "s|@MODEL@|$model|g" "$here/knowledge-semantic.service" >"$tmp"
if ! cmp -s "$tmp" "$unit_dir/knowledge-semantic.service"; then
  install -m 0644 "$tmp" "$unit_dir/knowledge-semantic.service"
fi
systemctl --user daemon-reload
systemctl --user enable knowledge-semantic.service >/dev/null
systemctl --user restart knowledge-semantic.service
printf 'knowledge-semantic serving on http://%s:%s (model %s)\n' "$host" "$port" "$model"
