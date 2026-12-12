#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
export HOME="$scratch/home" XDG_CONFIG_HOME="$scratch/config" XDG_STATE_HOME="$scratch/state"
export XDG_DATA_HOME="$scratch/data" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_ALLOW_PROTOCOL=
unset KNOWLEDGE_LEGACY_LINK KNOWLEDGE_CONFIG KNOWLEDGE_REPO KNOWLEDGE_HOSTNAME KNOWLEDGE_SEMANTIC_URL
unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL EMAIL
cli="$root/knowledge-sync/bin/agent-knowledge"
legacy="$root/knowledge-sync/install.sh"
repo="$scratch/legacy work"
other="$scratch/related checkout"
config="$XDG_CONFIG_HOME/agent-knowledge/config.json"
units="$XDG_CONFIG_HOME/systemd/user"
receipt="$XDG_STATE_HOME/installed-components/knowledge-sync"
mkdir -p "$repo/knowledge/"{facts,inbox} "$HOME/"{.agents,.local/bin,.claude,.codex} \
  "$units/timers.target.wants" "$receipt" "$other" "$scratch/fail-bin"
git init -qb legacy "$repo"
git -C "$repo" config user.name 'Legacy Test'
git -C "$repo" config user.email legacy@example.invalid
git -C "$repo" config knowledge.host legacy-test-host
git -C "$repo" config core.sshCommand 'ssh -i /synthetic/ssh-key-name'
git -C "$repo" remote add origin https://dummy-user:dummy-token@example.invalid/synthetic
printf -- '---\nkind: fact\nmachine: testhost\nchecked: 2026-01-01\n---\nLegacy fact.\n' >"$repo/knowledge/facts/a.md"
printf 'Legacy proposal.\n' >"$repo/knowledge/inbox/a.md"
mkdir "$repo/knowledge-sync"
printf 'Legacy tooling.\n' >"$repo/knowledge-sync/source"
git -C "$repo" add .
git -C "$repo" commit -qm seed
printf 'Staged content.\n' >"$repo/staged"
git -C "$repo" add staged
printf 'Untracked content.\n' >"$repo/untracked"
ln -s "$repo" "$HOME/.agents/common"
ln -s "$repo/knowledge-sync/source" "$HOME/.local/bin/knowledge-sync"
printf '%s\n' "$other" >"$receipt/source"
printf '0.1.3\n' >"$receipt/version"
printf '0000000000000000000000000000000000000000\n' >"$receipt/commit"
printf 'Environment=KNOWLEDGE_REPO=%s\nExecStart=%%h/.local/bin/knowledge-sync\n' "$repo" >"$units/knowledge-sync.service"
printf 'ExecStart=/usr/bin/timeout 60 "%s/knowledge-nightly-review"\n' "$other" >"$units/knowledge-nightly-review.service"
touch "$units/knowledge-sync.timer"
ln -s ../knowledge-sync.timer "$units/timers.target.wants/knowledge-sync.timer"
printf '{"hooks":{"SessionStart":[{"hooks":[{"command":"knowledge-sync >/dev/null"}]}]}}\n' >"$HOME/.claude/settings.json"
touch "$HOME/.codex/config.toml"
export EXTERNAL_LOG="$scratch/external.log"
for tool in curl ssh ssh-keygen systemctl; do
  cat >"$scratch/fail-bin/$tool" <<'GUARD'
#!/bin/sh
printf 'unexpected %s\n' "$0" >>"$EXTERNAL_LOG"
exit 88
GUARD
  chmod +x "$scratch/fail-bin/$tool"
done
export PATH="$scratch/fail-bin:$PATH" GIT_OPTIONAL_LOCKS=0

snapshot() {
  (
    cd "$repo"
    git rev-parse HEAD
    git diff --cached --binary
    git status --porcelain
    sha256sum .git/index .git/config knowledge/facts/a.md knowledge/inbox/a.md knowledge-sync/source staged untracked
  )
  (
    cd "$HOME"
    readlink .agents/common .local/bin/knowledge-sync
    sha256sum .claude/settings.json .codex/config.toml
  )
  find "$units" "$receipt" -type f -exec sha256sum {} + | sort
  readlink "$units/timers.target.wants/knowledge-sync.timer"
}
before="$(snapshot)"
rc=0
"$cli" setup --repo "$repo" >"$scratch/out" 2>&1 || rc=$?
[[ "$rc" == 2 && ! -e "$config" ]]
grep -Fq 'setup --adopt --dry-run' "$scratch/out"

"$legacy" --adopt --dry-run >"$scratch/out"
grep -Fq "$repo (legacy shared link)" "$scratch/out"
grep -Fq 'Branch: legacy' "$scratch/out"
grep -Fq 'Host: legacy-test-host' "$scratch/out"
grep -Fq 'Sync: off' "$scratch/out"
grep -Fq 'Semantic search: disabled' "$scratch/out"
grep -Fq 'knowledge-sync.timer' "$scratch/out"
grep -Fq 'enabled by' "$scratch/out"
grep -Fq 'knowledge-nightly-review.service' "$scratch/out"
grep -Fq 'another checkout' "$scratch/out"
grep -Fq 'settings.json' "$scratch/out"
grep -Fq 'Previous release version: 0.1.3' "$scratch/out"
grep -Fq 'cutover' "$scratch/out"
if grep -Eq 'dummy-user|dummy-token|ssh-key-name|legacy@example' "$scratch/out"; then
  echo 'adoption leaked settings' >&2
  exit 1
fi
[[ ! -e "$config" && "$before" == "$(snapshot)" ]]

ln -s "$other" "$scratch/custom link"
KNOWLEDGE_LEGACY_LINK="$scratch/custom link" "$cli" setup --adopt --repo "$repo" --dry-run >"$scratch/out"
grep -Fq "Shared checkout: $scratch/custom link -> $other" "$scratch/out"
KNOWLEDGE_LEGACY_LINK="$scratch/custom link" KNOWLEDGE_REPO="$repo" "$cli" setup --adopt --dry-run >"$scratch/out" 2>&1 && exit 1
grep -Fq 'select different checkouts' "$scratch/out"

rc=0
KNOWLEDGE_REPO="$other" "$cli" setup --adopt >"$scratch/out" 2>&1 || rc=$?
[[ "$rc" == 2 && ! -e "$config" ]]
grep -Fq 'use --repo' "$scratch/out"

# Failed config publication leaves the repo untouched and is retryable.
mkdir "$XDG_CONFIG_HOME/agent-knowledge"
ln -s "$scratch/absent-config" "$config"
rc=0
"$cli" setup --adopt >"$scratch/out" 2>&1 || rc=$?
[[ "$rc" == 2 && -L "$config" && "$before" == "$(snapshot)" ]]
rm "$config"

export ADOPTION_CONFIG="$config"
REAL_LN="$(command -v ln)"
export REAL_LN
cat >"$scratch/fail-bin/ln" <<'LINK'
#!/usr/bin/env bash
if [[ ${!#} == "$ADOPTION_CONFIG" ]]; then exit 63; fi
exec "$REAL_LN" "$@"
LINK
chmod +x "$scratch/fail-bin/ln"
rc=0
"$cli" setup --adopt >"$scratch/out" 2>&1 || rc=$?
[[ "$rc" == 2 && ! -e "$config" && "$before" == "$(snapshot)" ]]
[[ -z "$(ls -A "${config%/*}")" ]]
rm "$scratch/fail-bin/ln"
"$cli" setup --adopt
jq -e --arg repo "$repo" '.facts_repo == $repo and .host == "legacy-test-host" and
  .branch == "legacy" and .sync.mode == "off" and .semantic.enabled == false' "$config" >/dev/null
[[ "$before" == "$(snapshot)" ]]
config_before="$(stat -c '%i %Y' "$config")"
"$cli" setup --adopt
[[ "$config_before" == "$(stat -c '%i %Y' "$config")" && "$before" == "$(snapshot)" ]]
"$root/knowledge-sync/bin/knowledge-remember" show a | grep -Fx 'Legacy fact.' >/dev/null
if [[ -n ${LEGACY_REMEMBER:-} ]]; then
  "$LEGACY_REMEMBER" --repo "$repo" show a | grep -Fx 'Legacy fact.' >/dev/null
fi

# Removing the new config restores the exact previous state.
rm "$config"
[[ "$before" == "$(snapshot)" ]]
git -C "$repo" show HEAD:knowledge/facts/a.md | grep -Fx 'Legacy fact.' >/dev/null
if [[ -n ${LEGACY_REMEMBER:-} ]]; then
  "$LEGACY_REMEMBER" --repo "$repo" show a | grep -Fx 'Legacy fact.' >/dev/null
fi
[[ ! -e "$scratch/external.log" ]]
echo 'all adoption checks passed'
