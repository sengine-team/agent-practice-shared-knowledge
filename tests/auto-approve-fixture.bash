# shellcheck shell=bash
# A scratch server that runs the real pre-receive hook, a managed checkout, and a fake notify-send.
# Source with ROOT set to the repository.
# shellcheck disable=SC2016

# shellcheck source=tests/test-lib.bash
source "$ROOT/tests/test-lib.bash"
AUTO="$ROOT/knowledge-sync/bin/knowledge-auto-approve"
failures=0
new_test_scratch
# The review leaves a read-only snapshot behind.
trap 'chmod -R u+w "$scratch" 2>/dev/null; rm -rf "$scratch"' EXIT
isolated_git_home
disable_git_maintenance
export XDG_STATE_HOME="$HOME/.local/state"
mkdir -p "$scratch/bin"
OWNER_EMAIL='owner@example.test'
export GIT_AUTHOR_NAME='Synthetic Owner' GIT_AUTHOR_EMAIL="$OWNER_EMAIL"
export GIT_COMMITTER_NAME='Synthetic Owner' GIT_COMMITTER_EMAIL="$OWNER_EMAIL"
export KNOWLEDGE_HOST=testhost KNOWLEDGE_HOSTNAME=testhost
# The scratch remote is a file:// URL, so the ssh command is never used; setting it stands in for
# the approver key.
export KNOWLEDGE_OWNER_SSH=unused
unset KNOWLEDGE_ALERT_COMMAND KNOWLEDGE_REPO KNOWLEDGE_REVIEW_AGENT XDG_CONFIG_HOME
export KNOWLEDGE_CONFIG="$scratch/managed.json"
printf '%s\n' '{"version":1,"sync":{"mode":"manual","transport":"managed"}}' >"$KNOWLEDGE_CONFIG"

export ALERT_LOG="$scratch/alerts.log"
# agent-quota names the review agent. By default this stub has no answer, so Claude is used.
export PICK_JSON="$scratch/pick.json"
cat >"$scratch/bin/agent-quota" <<'FAKE'
#!/usr/bin/env bash
[ "$1 $2 $3" = "pick --task knowledge-review" ] && [ -s "$PICK_JSON" ] && cat "$PICK_JSON" && exit 0
exit 1
FAKE
chmod +x "$scratch/bin/agent-quota"
cat >"$scratch/bin/notify-send" <<'FAKE'
#!/usr/bin/env bash
[ -z "${NOTIFY_FAIL-}" ] || exit 1
[[ -z ${NOTIFY_FAIL_ON-} || "$*" != *"$NOTIFY_FAIL_ON"* ]] || exit 1
urgency=normal
while [ "$#" -gt 2 ]; do
  case "$1" in
    -u) urgency="$2" ;;
  esac
  shift 2
done
printf '%s | %s | %s\n' "$1" "$2" "$urgency" >>"$ALERT_LOG"
FAKE
chmod +x "$scratch/bin/notify-send"
export PATH="$scratch/bin:$PATH"

server="$scratch/server.git"
A="$scratch/A"

proposal() { # proposal ID TARGET OLD NEW
  printf -- '---\nkind: proposal\nid: %s\ntarget: %s\nmachine: m1\ndate: 2026-11-13\nsession: s\nonboarding: true\ncases: []\n---\n' "$1" "$2"
  printf '## Change\n```diff\n--- a/%s\n+++ b/%s\n@@ -1 +1 @@\n-%s\n+%s\n```\n' "$2" "$2" "$3" "$4"
  printf '## Failure\nf\n## Cause\nc\n## Risk\nr\n## Case results\nn\n'
}

fresh() {
  rm -rf "$XDG_STATE_HOME"
  : >"$ALERT_LOG"
  reset_managed_fixture "$ROOT" "$server" "$A" "$OWNER_EMAIL"
  mkdir -p "$A/knowledge/facts" "$A/knowledge/inbox" "$A/agents/machines"
  echo "old line" >"$A/agents/AGENTS.md"
  echo "machine line" >"$A/agents/machines/m1.md"
  git -C "$A" add -A
  GIT_AUTHOR_DATE='2026-10-19T12:00:00' GIT_COMMITTER_DATE='2026-10-19T12:00:00' git -C "$A" commit -q -m old-seed
  KNOWLEDGE_ROLE=owner git -C "$A" push -q -u origin main >/dev/null 2>&1
}

add_proposal() { # add_proposal ID TARGET OLD NEW: an agent commit, pushed as owner for setup
  proposal "$@" >"$A/knowledge/inbox/$1.md"
  git -C "$A" add -A
  git -C "$A" commit -q -m "Proposal: $1"
  KNOWLEDGE_ROLE=owner git -C "$A" push -q origin main >/dev/null 2>&1
}

run_auto() { KNOWLEDGE_ROLE=approver "$AUTO" --repo "$A" >"$scratch/out" 2>&1; }
must_run_auto() { run_auto || bad "auto-approve exits 0"; }

# Stops and faults shared by the approval record suites; kill_auto needs tests/kill-git.bash.
kill_auto() { # kill_auto WHEN WORD
  rm -rf "$scratch/kill"
  git_killing "$1" "$2" "$scratch/kill"
  if KNOWLEDGE_ROLE=approver run_killed "$scratch/kill" "$AUTO" --repo "$A"; then bad "the job outlived the kill"; fi
  flock "$A/.git/knowledge.lock" true
  flock "$A/.git/knowledge-auto-approve.lock" true
}
# Turn the kill into a dropped connection: the server took the push, but git reports a failure.
drop='s|^stop() .*|stop() { git update-ref refs/remotes/origin/main "$(git rev-parse HEAD^)"; code=1; }|'
alerts() { count_matches "$1" "$ALERT_LOG"; }
one_rule() { fresh && add_proposal 20261113-m1-rule agents/AGENTS.md "old line" "new line"; }
reject_pushes() {
  mv "$server/hooks/pre-receive" "$server/hooks/pre-receive.real"
  printf '#!/usr/bin/env bash\nexit 1\n' >"$server/hooks/pre-receive"
  chmod +x "$server/hooks/pre-receive"
}
accept_pushes() { mv -f "$server/hooks/pre-receive.real" "$server/hooks/pre-receive"; }
# A commit dated after our review ended may still be ours, so it is alerted in neutral words.
neutral='^Approved, by hand or automatically: 20261113-m1-rule'
ahead() { GIT_COMMITTER_DATE="@$(($(date +%s) + $1)) +0000" "${@:2}"; }
