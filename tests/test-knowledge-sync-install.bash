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
cp -r "$root"/{install.sh,VERSION,knowledge-sync,knowledge-server} "$release/"

"$release/install.sh" --user
"$release/install.sh" --user
bin="$HOME/.local/bin"
receipt="$XDG_STATE_HOME/installed-components/agent-knowledge"
for name in agent-knowledge knowledge-remember knowledge-sync knowledge-review; do
  [[ "$(readlink "$bin/$name")" == "$release/knowledge-sync/bin/$name" ]]
done
[[ "$(cat "$receipt/source")" == "$release" ]]
[[ "$(cat "$receipt/version")" == "$(cat "$release/VERSION")" ]]
[[ ! -e "$HOME/.ssh" && ! -e "$HOME/.agents" && ! -e "$XDG_CONFIG_HOME" && ! -e "$XDG_DATA_HOME" ]]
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
printf 'Sample guide.\n' | "$bin/knowledge-remember" fact guide --writer agent:demo
"$bin/knowledge-remember" show guide | grep -Fxq 'Sample guide.'

cat >"$scratch/bin/systemctl" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$SYSTEMCTL_LOG"
exit 0
FAKE
chmod +x "$scratch/bin/systemctl"
export SYSTEMCTL_LOG="$scratch/systemctl.log"
: >"$SYSTEMCTL_LOG"
export PATH="$scratch/bin:$PATH"

repo="$scratch/repo"
git init -q "$repo"
git -C "$repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init

unit_dir="$XDG_CONFIG_HOME/systemd/user"
settings="$HOME/.claude/settings.json"
key="$HOME/.ssh/id_ed25519_knowledge_testhost"

# Unit files (static)
check "timer_is_5_minutes_persistent" bash -c \
  'grep -Fxq "OnCalendar=*:0/5" "$1" && grep -Fxq "Persistent=true" "$1" && grep -Fxq "OnStartupSec=1min" "$1"' _ "$UNITS/knowledge-sync.timer"
check "service_is_oneshot_success_exit_1" bash -c \
  'grep -Fxq "Type=oneshot" "$1" && grep -Fxq "SuccessExitStatus=1" "$1"' _ "$UNITS/knowledge-sync.service"

# Existing settings that must survive
mkdir -p "$HOME/.claude"
cat >"$settings" <<'JSON'
{"model":"opus","permissions":{"allow":["Bash(ls)"]},"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"echo existing"}]}],"Stop":[{"hooks":[{"type":"command","command":"echo stop"}]}]}}
JSON

# A facts repo that is not a git repository stops the install before it writes anything.
mkdir -p "$scratch/notgit"
code=0
KNOWLEDGE_REPO="$scratch/notgit" bash "$INSTALLER" >"$scratch/out-notgit" 2>&1 || code=$?
check "non_git_repo_exits_2" test "$code" -eq 2
check "non_git_repo_names_the_problem" grep -q 'not a git repository' "$scratch/out-notgit"
check "non_git_repo_writes_no_links_or_units" bash -c \
  '[ ! -e "$1/.local/bin" ] && [ ! -e "$2/systemd/user" ]' _ "$HOME" "$XDG_CONFIG_HOME"

export KNOWLEDGE_REPO="$repo"
out="$scratch/out1"
(bash "$INSTALLER" >"$out" 2>&1) || { bad "installer exits 0"; cat "$out"; }

check "links_both_binaries" bash -c '
  [ "$(readlink "$1/knowledge-sync")" = "$2/knowledge-sync/bin/knowledge-sync" ] &&
  [ "$(readlink "$1/knowledge-review")" = "$2/knowledge-sync/bin/knowledge-review" ] &&
  [ "$(readlink "$1/knowledge-remember")" = "$2/knowledge-sync/bin/knowledge-remember" ]' _ "$HOME/.local/bin" "$ROOT"
check "links_knowledge_mcp_launcher" test "$(readlink "$HOME/.local/bin/knowledge-mcp")" = "$ROOT/knowledge-mcp/bin/knowledge-mcp"
check "installed timer uses the configuration-aware launcher" bash -c '
  grep -Fxq "Environment=PATH=%h/.local/bin:/usr/local/bin:/usr/bin:/bin" "$1/knowledge-sync.service" &&
  grep -Fxq "ExecStart=%h/.local/bin/knowledge-sync" "$1/knowledge-sync.service" &&
  ! grep -q "^Environment=KNOWLEDGE_REPO=" "$1/knowledge-sync.service" &&
  test -f "$1/knowledge-sync.timer"' _ "$unit_dir"
check "repo_config_names_the_host" test "$(git -C "$repo" config --local knowledge.host)" = testhost
# A detached gc would inherit knowledge-sync's lock fd and make later syncs skip silently.
check "repo_config_keeps_gc_in_the_foreground" bash -c '
  [ "$(git -C "$1" config --local gc.autoDetach)" = false ] &&
  [ "$(git -C "$1" config --local maintenance.autoDetach)" = false ]' _ "$repo"
check "links_common_repo_at_agents_common" test "$(readlink "$HOME/.agents/common")" = "$repo"
check "timer enabled and started" grep -Fxq -- '--user enable --now knowledge-sync.timer' "$SYSTEMCTL_LOG"

hook_cmd="KNOWLEDGE_REPO=$(printf '%q' "$repo") setsid -f timeout 60 knowledge-sync >/dev/null 2>&1 || true"
foreground_cmd="KNOWLEDGE_REPO=$(printf '%q' "$repo") knowledge-sync >/dev/null 2>&1 || true"
hook_count() { jq --arg c "$hook_cmd" '[.hooks.SessionStart[]?.hooks[]? | select(.command == $c)] | length' "$settings"; }
old_hook_count() { jq '[.hooks.SessionStart[]?.hooks[]? | select(.command == "knowledge-sync >/dev/null 2>&1 || true")] | length' "$settings"; }
check "session hook present once, with KNOWLEDGE_REPO" test "$(hook_count)" = 1
check "session hook runs detached and bounded" bash -c \
  'jq -e --arg c "$2" "[.hooks.SessionStart[].hooks[] | select(.command == \$c)][0].command | test(\"setsid -f timeout 60 knowledge-sync\")" "$1" >/dev/null' _ "$settings" "$hook_cmd"
check "claude session hook has timeout 10" bash -c \
  'jq -e --arg c "$2" "[.hooks.SessionStart[].hooks[] | select(.command == \$c)][0].timeout == 10" "$1" >/dev/null' _ "$settings" "$hook_cmd"
bash "$INSTALLER" >"$scratch/out2" 2>&1 <<<"" || { bad "second run exits 0"; cat "$scratch/out2"; }
check "adds_session_start_hook_once" test "$(hook_count)" = 1
check "keeps_existing_settings_keys" bash -c '
  jq -e ".model == \"opus\" and .permissions.allow[0] == \"Bash(ls)\" and .hooks.Stop[0].hooks[0].command == \"echo stop\"
    and ([.hooks.SessionStart[].hooks[].command] | index(\"echo existing\") != null)" "$1" >/dev/null' _ "$settings"

check "sets_repo_identity" bash -c '
  [ "$(git -C "$1" config --local user.name)" = ntwest ] &&
  [ "$(git -C "$1" config --local user.email)" = "7564298+ntwest@users.noreply.github.com" ]' _ "$repo"
check "sets core.sshCommand with timeouts" test "$(git -C "$repo" config --local core.sshCommand)" = \
  "ssh -i $key -o IdentitiesOnly=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 -o ServerAliveCountMax=2"

check "generates_agent_key_if_missing: no passphrase" bash -c \
  'ssh-keygen -y -P "" -f "$1" >/dev/null 2>&1 && grep -q "knowledge-agent@testhost" "$1.pub"' _ "$key"
check "public key printed with keys/ filename" bash -c \
  'grep -Fq "$(cut -d" " -f1,2 "$1.pub")" "$2" && grep -Fq "knowledge-server/keys/testhost.pub" "$2"' _ "$key" "$out"
fp_before="$(cat "$key.pub")"
bash "$INSTALLER" >/dev/null 2>&1
check "existing key kept on rerun" test "$fp_before" = "$(cat "$key.pub")"

check "receipt records source and commit" bash -c '
  d="$1/installed-components/knowledge-sync"; grep -Fq "$2" "$d"/* && grep -Fq "$(git -C "$2" rev-parse HEAD)" "$d"/*' _ "$XDG_STATE_HOME" "$ROOT"

# An older install's hook, without KNOWLEDGE_REPO, is replaced rather than kept beside the new one.
jq '.hooks.SessionStart += [{hooks: [{type: "command", command: "knowledge-sync >/dev/null 2>&1 || true"}]}]' \
  "$settings" >"$scratch/s.json" && cat "$scratch/s.json" >"$settings"
bash "$INSTALLER" >/dev/null 2>&1
check "old session hook replaced" test "$(old_hook_count)" = 0
check "new session hook once after migration" test "$(hook_count)" = 1
# The foreground form of the previous release is replaced too, leaving exactly one hook.
jq --arg c "$foreground_cmd" '.hooks.SessionStart += [{hooks: [{type: "command", command: $c}]}]' \
  "$settings" >"$scratch/s.json" && cat "$scratch/s.json" >"$settings"
bash "$INSTALLER" >/dev/null 2>&1
check "foreground session hook replaced" test "$(jq --arg c "$foreground_cmd" '[.hooks.SessionStart[]?.hooks[]? | select(.command == $c)] | length' "$settings")" = 0
check "detached session hook once after replacing the foreground one" test "$(hook_count)" = 1
check "other session hooks kept after migration" bash -c \
  'jq -e "[.hooks.SessionStart[].hooks[].command] | index(\"echo existing\") != null" "$1" >/dev/null' _ "$settings"

# Codex and Grok get the same SessionStart hook, with a timeout, when they are installed.
codex_hooks="$HOME/.codex/hooks.json"
grok_hook="$HOME/.grok/hooks/knowledge-sync.json"
agent_hooks() { # agent_hooks FILE -> count of our hook with timeout 60
  jq --arg c "$hook_cmd" '[.hooks.SessionStart[]?.hooks[]? | select(.command == $c and .timeout == 60)] | length' "$1"
}
check "no codex or grok hook without their directories" bash -c '[ ! -e "$1" ] && [ ! -e "$2" ]' _ "$codex_hooks" "$grok_hook"
mkdir -p "$HOME/.codex" "$HOME/.grok"
echo '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"echo codex-existing","timeout":10}]}]}}' >"$codex_hooks"
bash "$INSTALLER" >"$scratch/out-agents" 2>&1
check "codex hook added once" test "$(agent_hooks "$codex_hooks")" = 1
check "codex existing hook kept" bash -c \
  'jq -e "[.hooks.SessionStart[].hooks[].command] | index(\"echo codex-existing\") != null" "$1" >/dev/null' _ "$codex_hooks"
check "codex approval reminder printed" grep -q 'approve the new knowledge-sync SessionStart hook' "$scratch/out-agents"
check "grok hook file written" test "$(agent_hooks "$grok_hook")" = 1
cp "$codex_hooks" "$scratch/codex-before"
bash "$INSTALLER" >"$scratch/out-agents2" 2>&1
check "codex hooks unchanged on rerun" cmp -s "$codex_hooks" "$scratch/codex-before"
check "no approval reminder on rerun" bash -c '! grep -q "approve the new" "$1"' _ "$scratch/out-agents2"
check "grok hook still once on rerun" test "$(agent_hooks "$grok_hook")" = 1

# Fresh settings file is created when absent
rm -f "$settings"
bash "$INSTALLER" >/dev/null 2>&1
check "creates settings.json when absent" test "$(hook_count)" = 1

# A real directory at ~/.agents/common is never replaced.
rm "$HOME/.agents/common" && mkdir "$HOME/.agents/common" && touch "$HOME/.agents/common/mine"
bash "$INSTALLER" >"$scratch/out-dir" 2>&1
check "existing ~/.agents/common directory kept" test -f "$HOME/.agents/common/mine"
check "existing ~/.agents/common directory reported" grep -q 'not a link' "$scratch/out-dir"
rm -rf "$HOME/.agents/common"

# Installed symlink must still find the libraries (run from a clone that has the real tree)
# Pointed at a directory that is not a repository, the script loads its libraries, then dies
# with its own message and exit 2. A missing library would stop it earlier with "cannot find".
linked_sync_loads_libs() {
  local c=0 o
  o="$(KNOWLEDGE_REPO="$scratch/notgit" "$HOME/.local/bin/knowledge-sync" --sync manual 2>&1)" || c=$?
  [ "$c" -eq 2 ] && grep -q 'is not a git repository' <<<"$o" && ! grep -q 'cannot find' <<<"$o"
}
check "linked knowledge-sync resolves its libs" linked_sync_loads_libs

# Without KNOWLEDGE_REPO the installer follows ~/.agents/common, and without either it stops.
fresh_home() { # fresh_home NAME: print a new scratch HOME with its XDG variables
  mkdir -p "$scratch/$1"
  printf '%s\n' "$scratch/$1"
}
run_fresh() { # run_fresh HOME [VAR=VALUE]...: the installer with no KNOWLEDGE_REPO
  local h="$1"
  shift
  env -u KNOWLEDGE_REPO HOME="$h" XDG_CONFIG_HOME="$h/.config" XDG_DATA_HOME="$h/.local/share" \
    XDG_STATE_HOME="$h/.local/state" XDG_CACHE_HOME="$h/.cache" "$@" bash "$INSTALLER"
}
h2="$(fresh_home home-link)"
mkdir -p "$h2/.agents"
ln -s "$repo" "$h2/.agents/common"
install_repo_from_agents_common() {
  run_fresh "$h2" >"$scratch/out-link" 2>&1 &&
    grep -Fxq "ExecStart=%h/.local/bin/knowledge-sync" "$h2/.config/systemd/user/knowledge-sync.service" &&
    [ "$(git -C "$repo" config --local knowledge.host)" = testhost ] &&
    [ "$(readlink "$h2/.agents/common")" = "$repo" ]
}
check "install_repo_from_agents_common" install_repo_from_agents_common
h3="$(fresh_home home-none)"
install_without_repo_exits_2() {
  local c=0
  run_fresh "$h3" >"$scratch/out-none" 2>&1 || c=$?
  [ "$c" -eq 2 ] && grep -q 'KNOWLEDGE_REPO' "$scratch/out-none" && [ ! -e "$h3/.local/bin" ]
}
check "install_without_repo_exits_2" install_without_repo_exits_2
install_receipt_has_version() {
  local d="$XDG_STATE_HOME/installed-components/knowledge-sync"
  [ "$(cat "$d/version")" = "$(tr -d '[:space:]' <"$ROOT/VERSION")" ] &&
    [ "$(cat "$d/commit")" = "$(git -C "$ROOT" rev-parse HEAD)" ]
}
check "install_receipt_has_version" install_receipt_has_version

# An unreadable VERSION fails the install instead of writing a bogus receipt.
install_fails_without_version() {
  local co="$scratch/co" rc=0
  mkdir -p "$co" "$scratch/h2"
  cp -r "$ROOT/knowledge-sync" "$co/knowledge-sync"
  HOME="$scratch/h2" XDG_CONFIG_HOME="$scratch/h2/.config" XDG_STATE_HOME="$scratch/h2/.state" \
    KNOWLEDGE_REPO="$repo" bash "$co/knowledge-sync/install.sh" >/dev/null 2>&1 || rc=$?
  [ "$rc" -ne 0 ] && [ ! -s "$scratch/h2/.state/installed-components/knowledge-sync/version" ]
}
check "install_fails_without_version" install_fails_without_version

# An empty or whitespace-only VERSION fails before any link, unit or hook is written.
install_fails_on_blank_version() {
  local co="$scratch/co2" h="$scratch/h3" rc=0
  mkdir -p "$co" "$h"
  cp -r "$ROOT/knowledge-sync" "$co/knowledge-sync"
  printf ' \n\t\n' >"$co/VERSION"
  HOME="$h" XDG_CONFIG_HOME="$h/.config" XDG_STATE_HOME="$h/.state" \
    KNOWLEDGE_REPO="$repo" bash "$co/knowledge-sync/install.sh" >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 1 ] && [ ! -e "$h/.local/bin" ] && [ ! -e "$h/.config/systemd" ] && [ ! -e "$h/.state" ]
}
check "install_fails_on_blank_version_and_writes_nothing" install_fails_on_blank_version

# A settings file that is not valid JSON is left byte for byte as it was; the rest of the install
# finishes, then the install exits 1 and names the file.
bad_home="$scratch/home-badjson"
mkdir -p "$bad_home/.claude" "$bad_home/.codex"
printf '{"a":1,' >"$bad_home/.claude/settings.json"
cp "$bad_home/.claude/settings.json" "$scratch/settings-before"
install_in_bad_home() { # install_in_bad_home -> sets rc, writes $scratch/out-bad
  rc=0
  env HOME="$bad_home" XDG_CONFIG_HOME="$bad_home/.config" XDG_STATE_HOME="$bad_home/.state" \
    KNOWLEDGE_REPO="$repo" bash "$INSTALLER" >"$scratch/out-bad" 2>&1 || rc=$?
}
rc=0
install_in_bad_home
check "malformed settings.json is byte-identical" cmp -s "$bad_home/.claude/settings.json" "$scratch/settings-before"
check "malformed settings.json is named" grep -Fq "install: $bad_home/.claude/settings.json is not valid JSON; SessionStart hook not added" "$scratch/out-bad"
check "malformed settings.json exits non-zero" test "$rc" -eq 1
check "install finishes the rest despite malformed settings.json" bash -c \
  '[ -L "$1/.local/bin/knowledge-sync" ] && [ -d "$1/.state/installed-components/knowledge-sync" ]' _ "$bad_home"
check "other agent hook file still written beside a malformed one" bash -c \
  'jq -e ".hooks.SessionStart | length == 1" "$1/.codex/hooks.json" >/dev/null' _ "$bad_home"
# Valid JSON of the wrong shape is refused the same way.
printf '[1,2]' >"$bad_home/.claude/settings.json"
cp "$bad_home/.claude/settings.json" "$scratch/settings-before"
install_in_bad_home
check "non-object settings.json is byte-identical" cmp -s "$bad_home/.claude/settings.json" "$scratch/settings-before"
check "non-object settings.json exits non-zero" test "$rc" -eq 1

# A valid file works, keeps its mode, and a symlinked settings file stays a link.
printf '{"model":"x"}' >"$bad_home/.claude/settings.json"
chmod 600 "$bad_home/.claude/settings.json"
install_in_bad_home
check "valid settings.json installs, exit 0" test "$rc" -eq 0
check "valid settings.json keeps mode 600" test "$(stat -c %a "$bad_home/.claude/settings.json")" = 600
mkdir -p "$bad_home/dotfiles"
printf '{"model":"y"}' >"$bad_home/dotfiles/settings.json"
rm "$bad_home/.claude/settings.json"
ln -s "$bad_home/dotfiles/settings.json" "$bad_home/.claude/settings.json"
install_in_bad_home
check "symlinked settings.json stays a link" test -L "$bad_home/.claude/settings.json"
check "symlinked settings.json target got the hook" bash -c \
  'jq -e ".model == \"y\" and (.hooks.SessionStart | length == 1)" "$1" >/dev/null' _ "$bad_home/dotfiles/settings.json"

# A missing tool stops the install before any write.
missing_tool_stops_install() {
  local nojq="$scratch/nojq-bin" h="$scratch/home-nojq" d f rc2=0
  mkdir -p "$nojq" "$h"
  local IFS=:
  for d in $PATH; do
    [ -d "$d" ] || continue
    for f in "$d"/*; do
      [ -x "$f" ] && [ "${f##*/}" != jq ] && [ ! -e "$nojq/${f##*/}" ] && ln -s "$f" "$nojq/${f##*/}"
    done
  done
  IFS=$' \t\n'
  env -i PATH="$nojq" HOME="$h" XDG_CONFIG_HOME="$h/.config" XDG_STATE_HOME="$h/.state" KNOWLEDGE_REPO="$repo" \
    "$(command -v bash)" "$INSTALLER" >"$scratch/out-nojq" 2>&1 || rc2=$?
  [ "$rc2" -eq 1 ] && grep -Fxq 'install: missing required tool: jq' "$scratch/out-nojq" &&
    [ ! -e "$h/.local/bin" ] && [ ! -e "$h/.config/systemd" ] && [ ! -e "$h/.state" ] && [ ! -e "$h/.ssh" ]
}
check "missing jq: exit 1, named, nothing written" missing_tool_stops_install

# The installed hook returns at once even when knowledge-sync would take 30 s.
hook_returns_while_sync_sleeps() {
  local fake="$scratch/slowbin" start end
  mkdir -p "$fake"
  cat >"$fake/knowledge-sync" <<'FAKE'
#!/usr/bin/env bash
echo "$$" >"$SLOW_PID_FILE"
exec sleep 30
FAKE
  chmod +x "$fake/knowledge-sync"
  export SLOW_PID_FILE="$scratch/slow.pid"
  rm -f "$SLOW_PID_FILE"
  start="$(date +%s.%N)"
  PATH="$fake:$PATH" bash -c "$hook_cmd" </dev/null >/dev/null 2>&1
  end="$(date +%s.%N)"
  # Let the detached fake start, prove it ran, then stop it.
  for _ in $(seq 1 50); do [ -s "$SLOW_PID_FILE" ] && break; sleep 0.1; done
  local ran=1
  if [ -s "$SLOW_PID_FILE" ]; then ran=0; kill "$(cat "$SLOW_PID_FILE")" 2>/dev/null || true; fi
  [ "$ran" -eq 0 ] && awk -v s="$start" -v e="$end" 'BEGIN { exit !(e - s < 3) }'
}
check "installed hook returns within 3 s while knowledge-sync sleeps 30 s" hook_returns_while_sync_sleeps

if [ "$failures" -gt 0 ]; then
  printf '%d check(s) failed\n' "$failures"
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
