#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
export HOME="$scratch/home" XDG_STATE_HOME="$scratch/state" XDG_CONFIG_HOME="$scratch/config"
export XDG_DATA_HOME="$scratch/data" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_ALLOW_PROTOCOL=
export GIT_AUTHOR_NAME='Test Author' GIT_AUTHOR_EMAIL=author@example.invalid
export GIT_COMMITTER_NAME='Test Committer' GIT_COMMITTER_EMAIL=committer@example.invalid
unset KNOWLEDGE_CONFIG KNOWLEDGE_REPO
mkdir -p "$HOME"
release="$scratch/unpacked release"
mkdir -p "$release"
mkdir -p "$release"/{scripts,knowledge-mcp}
cp -R "$root"/{install.sh,VERSION,knowledge-sync,knowledge-server,knowledge-triage,plugin} "$release/"
cp "$root"/scripts/{build-plugin,install-host-receipt.sh,install-hosts.sh,install-runtime.sh,install-approver-jobs.sh} "$release/scripts/"
cp -R "$root"/knowledge-mcp/{run.py,knowledge_mcp} "$release/knowledge-mcp/"

"$release/install.sh" --user
"$release/install.sh" --user
bin="$HOME/.local/bin"
receipt="$XDG_STATE_HOME/installed-components/agent-knowledge"
stage="$XDG_DATA_HOME/agent-practices/agent-practice-shared-knowledge/current"
for name in agent-knowledge knowledge-remember knowledge-sync knowledge-review; do
  [[ "$(readlink "$bin/$name")" == "$stage/claude/plugins/agent-knowledge/bin/$name" ]]
done
[[ "$(cat "$receipt/source")" == "$release" ]]
[[ "$(cat "$receipt/version")" == "$(cat "$release/VERSION")" ]]
[[ ! -e "$HOME/.ssh" && ! -e "$HOME/.agents" && ! -e "$XDG_CONFIG_HOME" && ! -e "$XDG_DATA_HOME/agent-knowledge" ]]
"$bin/agent-knowledge" setup
"$bin/agent-knowledge" doctor
"$bin/knowledge-sync" >"$scratch/sync-off" 2>&1
grep -qi 'off' "$scratch/sync-off"
unit="$release/knowledge-sync/systemd/knowledge-sync.service"
grep -Fxq 'ExecStart=%h/.local/bin/knowledge-sync' "$unit"
if grep -q '^Environment=KNOWLEDGE_REPO=' "$unit"; then
  echo 'optional timer overrides the user config' >&2
  exit 1
fi
git -C "$XDG_DATA_HOME/agent-knowledge/facts" config user.name 'Test Writer'
git -C "$XDG_DATA_HOME/agent-knowledge/facts" config user.email author@example.invalid
printf 'Sample guide.\n' | "$bin/knowledge-remember" fact guide --writer agent:demo
"$bin/knowledge-remember" show guide | grep -Fx 'Sample guide.' >/dev/null

# Refuse an existing launcher without replacing it or installing any other launcher.
other="$scratch/other"
mkdir -p "$other/.local/bin"
printf 'existing\n' >"$other/.local/bin/knowledge-remember"
if HOME="$other" XDG_STATE_HOME="$other/state" "$release/install.sh" --user >"$scratch/out" 2>&1; then
  echo 'unexpected install over an existing launcher' >&2
  exit 1
fi
grep -Fq "$other/.local/bin/knowledge-remember" "$scratch/out"
[[ "$(cat "$other/.local/bin/knowledge-remember")" == existing ]]
[[ ! -e "$other/.local/bin/agent-knowledge" && ! -e "$other/state" ]]

# Legacy entry without explicit adoption gives a migration command and has no side effects.
legacy="$scratch/legacy"
mkdir "$legacy"
rc=0
HOME="$legacy" XDG_STATE_HOME="$legacy/state" "$release/knowledge-sync/install.sh" >"$scratch/out" 2>&1 || rc=$?
[[ "$rc" == 2 ]]
grep -Fq 'setup --adopt --dry-run' "$scratch/out"
[[ -z "$(ls -A "$legacy")" ]]

# A broken release is refused before link or receipt creation.
printf ' \t\n' >"$release/VERSION"
rc=0
HOME="$legacy" XDG_STATE_HOME="$legacy/state" "$release/install.sh" --user >"$scratch/out" 2>&1 || rc=$?
[[ "$rc" == 1 ]]
grep -Fq 'VERSION' "$scratch/out"
[[ -z "$(ls -A "$legacy")" ]]
echo 'all install checks passed'
