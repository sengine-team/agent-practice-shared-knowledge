#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INSTALL="$ROOT/knowledge-server/install-server.sh"

failures=0
ok() { printf 'ok   - %s\n' "$1"; }
bad() { printf 'FAIL - %s\n' "$1"; failures=$((failures + 1)); }
check() {
  local description="$1"
  shift
  if "$@"; then ok "$description"; else bad "$description"; fi
}

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

export HOME="$scratch/home"
mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null
export GIT_TERMINAL_PROMPT=0
OWNER_EMAIL='7564298+ntwest@users.noreply.github.com'
export GIT_AUTHOR_NAME=ntwest GIT_AUTHOR_EMAIL="$OWNER_EMAIL"
export GIT_COMMITTER_NAME=ntwest GIT_COMMITTER_EMAIL="$OWNER_EMAIL"
export KNOWLEDGE_ROLE=owner KNOWLEDGE_HOST=owner

fakeroot="$scratch/root"
repo="$fakeroot/var/lib/knowledge-git/machine-configuration-common.git"
akeys="$fakeroot/var/lib/knowledge-git/.ssh/authorized_keys"
keys="$scratch/keys"
mkdir -p "$keys"
echo 'ssh-ed25519 AAAAagentkey agent@omarchy-main' >"$keys/omarchy-main.pub"
echo 'ssh-ed25519 AAAAownerkey owner@x' >"$keys/owner.pub"

run_install() { bash "$INSTALL" --root "$fakeroot" --no-account --keys "$keys" >"$scratch/install.out" 2>&1; }

creates_bare_repo_with_hooks() {
  run_install || return 1
  [ "$(git -C "$repo" rev-parse --is-bare-repository)" = true ] || return 1
  local f
  for f in pre-receive post-receive fact-check.sh agent-paths.sh; do
    [ -f "$repo/hooks/$f" ] || return 1
  done
  [ -x "$repo/hooks/pre-receive" ] && [ -x "$repo/hooks/post-receive" ]
}

authorized_keys_agent_line() {
  run_install || return 1
  # shellcheck disable=SC2016
  local want='restrict,command="KNOWLEDGE_ROLE=agent KNOWLEDGE_HOST=omarchy-main git-shell -c \"$SSH_ORIGINAL_COMMAND\""'
  [ "$(grep -c 'KNOWLEDGE_HOST=omarchy-main' "$akeys")" = 1 ] || return 1
  grep -F -- "$want " "$akeys" | grep -qF 'AAAAagentkey'
}

authorized_keys_owner_line() {
  run_install || return 1
  [ "$(grep -c 'KNOWLEDGE_ROLE=owner KNOWLEDGE_HOST=owner' "$akeys")" = 1 ] || return 1
  [ "$(wc -l <"$akeys")" = 2 ] || return 1
  [ "$(stat -c %a "$akeys")" = 600 ]
}

rerun_is_idempotent() {
  run_install || return 1
  local before after
  before="$(cat "$akeys"; ls "$repo/hooks"; git -C "$repo" config -l)"
  run_install || return 1
  after="$(cat "$akeys"; ls "$repo/hooks"; git -C "$repo" config -l)"
  [ "$before" = "$after" ]
}

existing_repo_content_kept() {
  run_install || return 1
  local w="$scratch/w"
  rm -rf "$w"
  git init -q -b main "$w"
  echo hi >"$w/f"
  git -C "$w" add f
  git -C "$w" commit -q -m c
  git -C "$w" push -q "$repo" main
  local sha
  sha="$(git -C "$repo" rev-parse main)"
  run_install || return 1
  [ "$(git -C "$repo" rev-parse main)" = "$sha" ]
}

mirror_setup() {
  rm -rf "$scratch/gh.git" "$scratch/w2"
  run_install || return 1
  git init -q --bare -b main "$scratch/gh.git"
  git init -q -b main "$scratch/w2"
  echo hi >"$scratch/w2/f"
  git -C "$scratch/w2" add f
  git -C "$scratch/w2" commit -q -m c
}

post_receive_mirrors_when_remote_configured() {
  mirror_setup || return 1
  git -C "$repo" remote remove mirror 2>/dev/null || true
  git -C "$repo" remote add mirror "$scratch/gh.git"
  git -C "$scratch/w2" push -q "$repo" main
  [ "$(git -C "$scratch/gh.git" rev-parse main)" = "$(git -C "$scratch/w2" rev-parse main)" ]
}

post_receive_noop_without_mirror() {
  mirror_setup || return 1
  git -C "$repo" remote remove mirror 2>/dev/null || true
  git -C "$scratch/w2" push -q "$repo" main || return 1
  [ ! -s "$repo/mirror.log" ]
}

for name in creates_bare_repo_with_hooks authorized_keys_agent_line authorized_keys_owner_line \
  rerun_is_idempotent existing_repo_content_kept post_receive_mirrors_when_remote_configured \
  post_receive_noop_without_mirror; do
  rm -rf "$fakeroot"
  check "$name" "$name"
done

[ "$failures" -eq 0 ] || { printf '%d failure(s)\n' "$failures"; exit 1; }
