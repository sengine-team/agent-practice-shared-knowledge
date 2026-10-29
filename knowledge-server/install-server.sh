#!/usr/bin/env bash
# Install the knowledge git server: account, bare repo, hooks, authorized_keys.
# Usage: install-server.sh [--root DIR] [--no-account] [--keys DIR]
#   --root DIR     prefix every path with DIR (tests run unprivileged this way)
#   --no-account   skip useradd and chown
#   --keys DIR     read *.pub from DIR (default: keys/ beside this script)
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root=""
account=1
keys_dir="$here/keys"
while [ $# -gt 0 ]; do
  case "$1" in
    --root) root="${2:?--root needs a directory}"; shift 2 ;;
    --no-account) account=0; shift ;;
    --keys) keys_dir="${2:?--keys needs a directory}"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

user=knowledge-git
home=/var/lib/knowledge-git
repo_name=machine-configuration-common.git
repo="$root$home/$repo_name"
ssh_dir="$root$home/.ssh"

if [ "$account" = 1 ] && ! id "$user" >/dev/null 2>&1; then
  useradd --system --home-dir "$home" --create-home --shell /usr/bin/git-shell "$user"
fi

mkdir -p "$root$home"
if [ ! -d "$repo" ]; then
  git init -q --bare -b main "$repo"
fi

for f in pre-receive post-receive; do
  install -m 755 "$here/hooks/$f" "$repo/hooks/$f"
done
install -m 644 "$here"/lib/fact-check.sh "$here"/lib/agent-paths.sh "$repo/hooks/"

mkdir -p "$ssh_dir"
chmod 700 "$ssh_dir"
tmp="$(mktemp "$ssh_dir/authorized_keys.XXXXXX")"
shopt -s nullglob
for pub in "$keys_dir"/*.pub; do
  name="$(basename "$pub" .pub)"
  if [ "$name" = owner ]; then role=owner; else role=agent; fi
  key="$(head -n 1 "$pub")"
  # shellcheck disable=SC2016
  printf 'restrict,command="KNOWLEDGE_ROLE=%s KNOWLEDGE_HOST=%s git-shell -c \\"$SSH_ORIGINAL_COMMAND\\""' "$role" "$name" >>"$tmp"
  printf ' %s\n' "$key" >>"$tmp"
done
chmod 600 "$tmp"
mv "$tmp" "$ssh_dir/authorized_keys"

if [ "$account" = 1 ]; then
  chown -R "$user:$user" "$root$home"
fi
echo "knowledge server installed at $repo"
