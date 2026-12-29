#!/usr/bin/env bash
# Exercise selection, staging, legacy migration, and selective removal in an isolated home.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=tests/test-lib.bash
source "$root/tests/test-lib.bash"
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
export HOME="$scratch/home" XDG_DATA_HOME="$scratch/data" XDG_CONFIG_HOME="$scratch/config" XDG_STATE_HOME="$scratch/state"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME='Test Author' GIT_AUTHOR_EMAIL=author@example.invalid
export GIT_COMMITTER_NAME='Test Committer' GIT_COMMITTER_EMAIL=committer@example.invalid
unset KNOWLEDGE_CONFIG KNOWLEDGE_REPO
# Include only known system programs and the fake hosts in PATH, even on a four-host machine.
mkdir -p "$scratch/path" "$scratch/src/scripts" "$scratch/src/knowledge-mcp"
for tool in awk bash cat chmod cp cut dirname env find flock git head install jq ln ls mkdir mktemp mv pwd readlink realpath rm rmdir sed sha256sum sort touch tr uname xargs; do
  ln -s "$(real_command "$tool")" "$scratch/path/$tool"
done
cp -R "$root"/{install.sh,VERSION,knowledge-sync,knowledge-server,knowledge-triage,plugin} "$scratch/src/"
cp "$root"/scripts/{build-plugin,install-runtime.sh,install-approver-jobs.sh} "$scratch/src/scripts/"
cp -R "$root"/knowledge-mcp/{run.py,knowledge_mcp} "$scratch/src/knowledge-mcp/"
installer="$scratch/src/install.sh"
stage="$XDG_DATA_HOME/agent-practices/agent-practice-shared-knowledge"
receipt="$XDG_STATE_HOME/installed-components/agent-knowledge"
bin="$HOME/.local/bin"
cat >"$scratch/src/scripts/install-hosts.sh" <<'STUB'
#!/usr/bin/env bash
set -eu
if [[ $1 == check ]]; then
  [[ ! -e $HOME/fail-check-$2 ]]
  exit
fi
printf '%s %s\n' "$1" "$2" >>"$HOME/host-log"
if [[ $1 == install ]]; then touch "$4/host-$2"; else rm "$4/host-$2"; fi
STUB
chmod +x "$scratch/src/scripts/install-hosts.sh"
run() { PATH="$scratch/path" "$installer" "$@"; }
expect_exit() {
  local want=$1 rc=0
  shift
  run "$@" >"$scratch/output" 2>&1 || rc=$?
  [[ $rc == "$want" ]]
}
for list in '' 'claude,' ',grok' codex,,agy auto,agy bogus; do expect_exit 2 --host "$list"; done
expect_exit 2 --unknown
expect_exit 2 --host
expect_exit 2 --setup --uninstall
run --dry-run >"$scratch/plan"
grep -Fq 'Skipping missing claude' "$scratch/plan"
ln -s /usr/bin/true "$scratch/path/claude"
expect_exit 1 --host all
expect_exit 1 --host claude,codex
PATH="$scratch/path" /bin/sh "$installer" --dry-run >"$scratch/plan"
grep -q 'install-hosts.sh install claude' "$scratch/plan"
[[ ! -e $XDG_DATA_HOME && ! -e $HOME && ! -e $XDG_STATE_HOME && ! -e $XDG_CONFIG_HOME ]]
mkdir -p "$bin" "$receipt"
# Receipt and links written by the previous --user installer.
printf '%s\n' "$scratch/src" >"$receipt/source"
cp "$scratch/src/VERSION" "$receipt/version"
echo unknown >"$receipt/commit"
ln -s "$scratch/src/knowledge-sync/bin/knowledge-remember" "$bin/knowledge-remember"
ln -sf /usr/bin/true "$scratch/path/codex"
touch "$HOME/fail-check-codex"
expect_exit 1 --host claude,codex
grep -Fq 'Nothing was installed' "$scratch/output"
[[ ! -e $stage && ! -e $HOME/host-log && $(readlink "$bin/knowledge-remember") == "$scratch/src/"* ]]
rm "$HOME/fail-check-codex" "$scratch/path/codex"
run --cli-only
first=$(readlink "$stage/current")
[[ ! -e $HOME/host-log && -x $bin/knowledge-remember ]]
if "$bin/agent-knowledge" setup --repo "$stage/current/codex/custom-facts"; then
  echo 'accepted a facts checkout in the managed runtime' >&2
  exit 1
fi
[[ ! -e $stage/current/codex/custom-facts ]]
run --setup
[[ $(cat "$HOME/host-log") == 'install claude' && $(readlink "$stage/current") == "$first" ]]
mv "$scratch/src" "$scratch/another checkout"
installer="$scratch/another checkout/install.sh"
echo 'A changed bundle.' >>"$scratch/another checkout/plugin/README.md"
ln -s /usr/bin/true "$scratch/path/codex"
run --host claude,codex --host claude
[[ $(wc -l <"$HOME/host-log") == 3 ]]
second=$(readlink "$stage/current")
[[ $second != "$first" && -x $stage/$first/claude/plugins/agent-knowledge/hooks/session-start ]]
# Failed builds must leave the current snapshot usable.
rm "$scratch/another checkout/knowledge-sync/lib/adopt.sh"
expect_exit 1 --host none
[[ $(readlink "$stage/current") == "$second" ]]
[[ $(cat "$receipt/source") == "$scratch/another checkout" ]]
# Check live commands after the source changes location.
PATH="$scratch/path" "$bin/agent-knowledge" doctor
run --uninstall --host claude --skip-cli
[[ -L $bin/agent-knowledge && -d $stage/current && -f $receipt/host-codex ]]
rm "$bin/knowledge-review"
echo personal >"$bin/knowledge-review"
run --uninstall --host codex
run --uninstall --host codex
[[ $(cat "$bin/knowledge-review") == personal && ! -L $bin/knowledge-sync && ! -e $stage && ! -e $receipt ]]
[[ -d $XDG_DATA_HOME/agent-knowledge/facts/.git && -f $XDG_CONFIG_HOME/agent-knowledge/config.json ]]

# A machine that synced before must not end an install with sync off as if all were well.
cp "$root/knowledge-sync/lib/adopt.sh" "$scratch/another checkout/knowledge-sync/lib/"
rm "$bin/knowledge-review" "$XDG_CONFIG_HOME/agent-knowledge/config.json"
units="$XDG_CONFIG_HOME/systemd/user"
mkdir -p "$units"
touch "$units/knowledge-sync.timer"
expect_exit 3 --cli-only
grep -Fq 'sync is off' "$scratch/output"
[[ -x $bin/knowledge-sync ]]
echo '{"version":1,"sync":{"mode":"on-write"}}' >"$XDG_CONFIG_HOME/agent-knowledge/config.json"
run --cli-only >/dev/null
rm -r "$XDG_CONFIG_HOME/agent-knowledge/config.json" "$units"
git init -q "$scratch/shared"
git -C "$scratch/shared" remote add origin example.invalid:facts.git
mkdir -p "$HOME/.agents"
ln -s "$scratch/shared" "$HOME/.agents/common"
expect_exit 3 --cli-only
# A plain folder is not a checkout that synced, even inside a repository that has a remote.
rm "$HOME/.agents/common"
mkdir "$HOME/.agents/common"
git init -q "$HOME"
git -C "$HOME" remote add origin example.invalid:dotfiles.git
run --cli-only >/dev/null
