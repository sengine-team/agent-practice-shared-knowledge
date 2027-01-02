#!/usr/bin/env bash
# Install, upgrade and remove the auto-approve and nightly review timers in a throwaway home.
# systemctl is a stub that records its arguments; nothing reaches the real user manager.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=tests/test-lib.bash
source "$root/tests/test-lib.bash"
failures=0
new_test_scratch
isolated_git_home
export XDG_DATA_HOME="$scratch/data" XDG_CONFIG_HOME="$scratch/config" XDG_STATE_HOME="$scratch/state"
unset KNOWLEDGE_CONFIG KNOWLEDGE_REPO
export SYSTEMCTL_LOG="$scratch/systemctl.log"
mkdir -p "$scratch/stubs" "$HOME/.local/bin" "$HOME/.ssh"
# shellcheck disable=SC2016 # the stub expands these when it runs
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>"$SYSTEMCTL_LOG"\n' >"$scratch/stubs/systemctl"
chmod +x "$scratch/stubs/systemctl"
export PATH="$scratch/stubs:$PATH"

jobs=(knowledge-auto-approve knowledge-nightly-review)
units="$XDG_CONFIG_HOME/systemd/user"
bin="$HOME/.local/bin"
source_units="$root/knowledge-sync/systemd"
runtime="$XDG_DATA_HOME/agent-practices/agent-practice-shared-knowledge"
enable='--user enable --now knowledge-auto-approve.timer knowledge-nightly-review.timer'
reload='--user daemon-reload'
install_cli() {
  : >"$SYSTEMCTL_LOG"
  "$root/install.sh" --host none "$@" >"$scratch/out" 2>&1 || bad "install.sh $* exits 0: $(tail -n 1 "$scratch/out")"
}
units_current() { # both jobs are plain copies of this release's units
  local job kind
  for job in "${jobs[@]}"; do
    for kind in service timer; do
      [[ -f $units/$job.$kind && ! -L $units/$job.$kind ]] || return 1
      cmp -s "$source_units/$job.$kind" "$units/$job.$kind" || return 1
    done
  done
}
launchers_copied() { # both launchers run copies in the runtime, never the release checkout
  local job target
  for job in "${jobs[@]}"; do
    target=$(readlink -f "$bin/$job")
    [[ -x $target && $target == "$(realpath "$runtime")"/build-*/"claude/plugins/agent-knowledge/bin/$job" ]] || return 1
  done
}

# Without the approver key the commands are installed and systemd is left alone.
install_cli
check "no key: launchers installed" launchers_copied
check "no key: no units" test ! -e "$units"
check "no key: systemctl not called" test ! -s "$SYSTEMCTL_LOG"
install_cli --uninstall

# A first install with the key enables both timers. If that fails, the next install tries again.
touch "$HOME/.ssh/id_ed25519_knowledge_approver"
# shellcheck disable=SC2016 # the stub expands this when it runs
printf '#!/usr/bin/env bash\n[[ $2 != enable ]]\n' >"$scratch/stubs/fail"
chmod +x "$scratch/stubs/fail"
mv "$scratch/stubs/systemctl" "$scratch/recorder"
mv "$scratch/stubs/fail" "$scratch/stubs/systemctl"
check "a failed enable fails the install" not "$root/install.sh" --host none >/dev/null 2>&1
mv "$scratch/recorder" "$scratch/stubs/systemctl"
install_cli
check "first install: units copied" units_current
check "first install: enables both timers" test "$(<"$SYSTEMCTL_LOG")" = "$reload"$'\n'"$enable"
check "first install: no warning without an old alert setting" not grep -q alertCommand "$scratch/out"

# A masked unit stays masked, and its timer is neither copied nor stopped.
rm "$units/knowledge-auto-approve.timer"
ln -s /dev/null "$units/knowledge-auto-approve.timer"
install_cli
check "masked: left masked" test "$(readlink "$units/knowledge-auto-approve.timer")" = /dev/null
check "masked: nothing enabled" test "$(<"$SYSTEMCTL_LOG")" = "$reload"
install_cli --uninstall
check "masked: uninstall leaves the mask" test "$(readlink "$units/knowledge-auto-approve.timer")" = /dev/null
check "masked: uninstall stops only the other timer" test "$(grep disable "$SYSTEMCTL_LOG")" = '--user disable --now knowledge-nightly-review.timer'
rm "$units/knowledge-auto-approve.timer"

# A checkout set up for the alert store of an older release is refused until it names a command.
facts="$scratch/facts"
git init -q "$facts"
git -C "$facts" config knowledge.rolloutDir /srv/alerts
code=0
KNOWLEDGE_REPO="$facts" "$root/install.sh" --host none >"$scratch/out" 2>&1 || code=$?
check "old alert setting: refused" test "$code" -eq 1
check "old alert setting: names the fix" grep -q 'knowledge.rolloutDir.*knowledge.alertCommand' "$scratch/out"
check "old alert setting: nothing installed" test ! -e "$runtime" -a ! -L "$bin/knowledge-sync" -a -z "$(find "$units" -type f)"
git -C "$facts" config knowledge.alertCommand /srv/alerts/raise
KNOWLEDGE_REPO="$facts" install_cli
check "old alert setting: installs once a command is set" launchers_copied
check "old alert setting: quiet once a command is set" not grep -q rolloutDir "$scratch/out"
install_cli --uninstall

# An upgrade from 0.1.5: its launchers, a receipt that names a different release, its older
# service and a timer that links into a checkout.
old="$XDG_DATA_HOME/agent-knowledge/0.1.5/knowledge-sync"
receipt="$XDG_STATE_HOME/installed-components/agent-knowledge"
mkdir -p "$old/bin" "$old/systemd" "$units/knowledge-auto-approve.service.d" "$receipt"
printf '%s\n' "$XDG_DATA_HOME/agent-knowledge/0.2.0" >"$receipt/source"
printf '0.2.0\n' >"$receipt/version"
printf 'unknown\n' >"$receipt/commit"
for job in "${jobs[@]}"; do
  printf '#!/bin/sh\n' >"$old/bin/$job"
  ln -s "$old/bin/$job" "$bin/$job"
  printf '[Service]\nEnvironment=PATH=/old KNOWLEDGE_REPO=/srv/facts\nExecStart=%%h/.local/bin/%s\n' "$job" >"$units/$job.service"
  printf 'old timer\n' >"$old/systemd/$job.timer"
  ln -s "$old/systemd/$job.timer" "$units/$job.timer"
done
printf '[Service]\nEnvironment=KNOWLEDGE_CONFIG=/kept\n' >"$units/knowledge-auto-approve.service.d/local.conf"
install_cli --dry-run
check "dry run names the timers" grep -qx 'install auto-approve and nightly review timers' "$scratch/out"
check "dry run changes no unit" grep -q '^Environment=PATH=/old ' "$units/knowledge-auto-approve.service"
install_cli
check "upgrade: launchers replaced" launchers_copied
check "upgrade: units replaced by copies" units_current
check "upgrade: the old checkout is untouched" grep -qx 'old timer' "$old/systemd/knowledge-auto-approve.timer"
check "upgrade: drop-in kept" grep -q /kept "$units/knowledge-auto-approve.service.d/local.conf"
saved=("$receipt"/approver-jobs-replaced/knowledge-auto-approve.service.*)
check "upgrade: the replaced service is saved" grep -q '^Environment=PATH=/old ' "${saved[0]}"
saved=("$receipt"/approver-jobs-replaced/knowledge-auto-approve.timer.*)
check "upgrade: the replaced link is saved" test "$(readlink "${saved[0]}")" = "$old/systemd/knowledge-auto-approve.timer"
check "upgrade: the linked content is saved too" grep -qx 'old timer' "${saved[1]}"
carried="$units/knowledge-nightly-review.service.d/10-knowledge-checkout.conf"
check "upgrade: the unit's checkout is carried forward" test "$(grep -v '^#' "$carried")" = $'[Service]\nEnvironment=KNOWLEDGE_REPO=/srv/facts'
check "upgrade: names the settings not carried over" grep -qx 'Environment=PATH=/old' "$scratch/out"
check "upgrade: does not name the carried checkout as lost" not grep -q '^Environment=.*KNOWLEDGE_REPO' "$scratch/out"
check "upgrade: reloads and leaves both timers as they were" test "$(<"$SYSTEMCTL_LOG")" = "$reload"

# A second install keeps the units; a skipped CLI leaves them alone.
before=$(stat -c '%i %Y' "$units"/knowledge-*.{service,timer})
install_cli
check "reinstall keeps the same files" test "$(stat -c '%i %Y' "$units"/knowledge-*.{service,timer})" = "$before"
check "reinstall leaves both timers as they were" test "$(<"$SYSTEMCTL_LOG")" = "$reload"
install_cli --skip-cli
check "--skip-cli does not call systemctl" test ! -s "$SYSTEMCTL_LOG"

# Losing the key later must not drop the jobs.
mv "$HOME/.ssh/id_ed25519_knowledge_approver" "$scratch/key"
install_cli
check "a missing key leaves installed units in place" units_current

check "reinstall keeps the carried checkout" grep -q '^Environment=KNOWLEDGE_REPO=/srv/facts$' "$carried"
rm "$units"/knowledge-auto-approve.{service,timer}
echo '# my edit' >>"$units/knowledge-nightly-review.service"
mv "$receipt"/approver-jobs-replaced/knowledge-nightly-review.service.* "$receipt/approver-jobs-replaced/knowledge-nightly-review.service.20200101-000000"
install_cli --uninstall
check "uninstall saves a unit edited by hand" grep -qx '# my edit' "$receipt"/approver-jobs-replaced/knowledge-nightly-review.service.*
check "uninstall stops the timer that exists" test "$(grep disable "$SYSTEMCTL_LOG")" = '--user disable --now knowledge-nightly-review.timer'
check "uninstall removes the carried checkout and keeps other drop-ins" test ! -e "${carried%/*}" -a -e "$units/knowledge-auto-approve.service.d/local.conf"
check "uninstall removes the units" test -z "$(find "$units" -maxdepth 1 -type f)"
check "uninstall removes the launchers and keeps only the replaced units" test ! -L "$bin/knowledge-auto-approve" -a ! -L "$bin/knowledge-nightly-review" -a "$(ls "$receipt")" = approver-jobs-replaced
check "uninstall names the replaced units" grep -qF "$receipt/approver-jobs-replaced" "$scratch/out"
install_cli
check "installs again beside the kept units" launchers_copied
require_no_failures
echo 'all approver job checks passed'
