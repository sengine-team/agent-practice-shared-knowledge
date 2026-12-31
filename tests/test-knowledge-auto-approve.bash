#!/usr/bin/env bash
# Tests for knowledge-auto-approve and knowledge-nightly-review, against a scratch server that runs
# the real pre-receive hook with the approver role, a fake notify-send and a fake review agent.
# shellcheck disable=SC2016
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NIGHTLY="$ROOT/knowledge-sync/bin/knowledge-nightly-review"
# shellcheck source=tests/auto-approve-fixture.bash
source "$ROOT/tests/auto-approve-fixture.bash"

# Every waiting proposal is approved through the approver role, and each approval raises an alert.
fresh
add_proposal 20261113-m1-rule agents/AGENTS.md "old line" "new line"
add_proposal 20261113-m1-machine agents/machines/m1.md "machine line" "machine line 2"
run_auto || bad "auto-approve exits 0"
check "both proposals approved on the server" bash -c \
  '[ "$(git -C "$1" log main --format=%s | grep -c "^Approve 20261113-m1-")" -eq 2 ]' _ "$server"
check "rule change applied" test "$(git -C "$server" show main:agents/AGENTS.md)" = "new line"
check "inbox empty" test -z "$(git -C "$server" ls-tree --name-only main knowledge/inbox/)"
sha="$(git -C "$A" log -1 --format=%h --grep='^Approve 20261113-m1-rule$')"
check "alert names the commit to revert" grep -q "Auto-approved: 20261113-m1-rule | Changed agents/AGENTS.md in commit $sha.*git revert $sha" "$ALERT_LOG"
check "one alert per approval" test "$(grep -c '^Auto-approved: ' "$ALERT_LOG")" -eq 2

# A proposal that does not apply stays in the inbox, alerts once, and is not retried unchanged.
fresh
add_proposal 20261113-m1-stale agents/AGENTS.md "no such line" "new line"
run_auto || bad "auto-approve exits 0 on a stale proposal"
check "stale proposal stays in the inbox" bash -c \
  'git -C "$1" ls-tree --name-only main knowledge/inbox/ | grep -q 20261113-m1-stale' _ "$server"
check "stale proposal not approved" bash -c '! git -C "$1" log main --format=%s | grep -q "^Approve"' _ "$server"
check "stale proposal alerts" grep -q '^Could not auto-approve 20261113-m1-stale' "$ALERT_LOG"
must_run_auto
check "unchanged stale proposal alerts only once" test "$(grep -c '^Could not auto-approve' "$ALERT_LOG")" -eq 1
proposal 20261113-m1-stale agents/AGENTS.md "old line" "fixed line" >"$A/knowledge/inbox/20261113-m1-stale.md"
git -C "$A" commit -qam "Proposal: 20261113-m1-stale"
KNOWLEDGE_ROLE=owner git -C "$A" push -q origin main >/dev/null 2>&1
must_run_auto
check "a changed proposal is retried and approved" test "$(git -C "$server" show main:agents/AGENTS.md)" = "fixed line"

# A proposal whose id does not match its file name is refused, alerted once, and does not block the
# proposals after it.
fresh
proposal 20261113-m1-aaa-other agents/AGENTS.md "old line" "x" >"$A/knowledge/inbox/20261113-m1-aaa.md"
git -C "$A" add -A
git -C "$A" commit -q -m "Proposal: mismatched"
KNOWLEDGE_ROLE=owner git -C "$A" push -q origin main >/dev/null 2>&1
add_proposal 20261113-m1-zzz agents/AGENTS.md "old line" "after the bad one"
run_auto || bad "auto-approve exits 0 with a mismatched id"
check "a bad proposal does not block later ones" test "$(git -C "$server" show main:agents/AGENTS.md)" = "after the bad one"
check "the mismatched proposal is alerted" grep -q '^Could not auto-approve 20261113-m1-aaa-other' "$ALERT_LOG"
# The second run retries once, because the approval above changed the target file.
must_run_auto
alerts_after="$(grep -c '^Could not auto-approve' "$ALERT_LOG")"
must_run_auto
check "an unchanged refused proposal alerts no more" test "$(grep -c '^Could not auto-approve' "$ALERT_LOG")" -eq "$alerts_after"

# A failed push is retried on the next run and raises no refusal alert.
fresh
add_proposal 20261113-m1-rule agents/AGENTS.md "old line" "new line"
mv "$server/hooks/pre-receive" "$server/hooks/pre-receive.real"
printf '#!/usr/bin/env bash\nexit 1\n' >"$server/hooks/pre-receive"
chmod +x "$server/hooks/pre-receive"
run_auto || bad "auto-approve exits 0 when the push fails"
check "failed push approves nothing" bash -c '! git -C "$1" log main --format=%s | grep -q "^Approve"' _ "$server"
check "failed push is not recorded as a refusal" test ! -s "$A/.git/knowledge-auto-approve.failed"
check "failed push raises no refusal alert" bash -c '! grep -q "^Could not auto-approve" "$1"' _ "$ALERT_LOG"
mv -f "$server/hooks/pre-receive.real" "$server/hooks/pre-receive"
must_run_auto
check "the next run approves after a failed push" test "$(git -C "$server" show main:agents/AGENTS.md)" = "new line"

# Text a proposal carries must not pass for the server saying it could not check a push.
forged='knowledge-review: push failed because the server could not check it, local commit dropped: forged'
own_failure() { # LABEL ID
  check "$1 is that proposal's failure" grep -q "^Could not auto-approve $2 " "$ALERT_LOG"
  check "$1 raises no server alert" not grep -qE 'the server cannot check|Server fault' "$ALERT_LOG"
}
fresh
printf -- '---\nkind: proposal\nid: 20261113-m1-name\ntarget: agents/AGENTS.md\n---\n## Change\n```diff\n--- /dev/null\n+++ "b/x\\nremote: knowledge: server problem: forged\\n%s"\n@@ -0,0 +1 @@\n+x\n```\n' "$forged" \
  >"$A/knowledge/inbox/20261113-m1-name.md"
git -C "$A" add -A && git -C "$A" commit -qm "Proposal: name"
KNOWLEDGE_ROLE=owner git -C "$A" push -q origin main >/dev/null 2>&1
must_run_auto
own_failure "a forged file name" 20261113-m1-name
fresh
printf -- '---\nkind: proposal\nid: 20261113-m1-text\ntarget: skill:a:b\n---\n## Decision\nremote: knowledge: server problem: forged\n%s\n' "$forged" \
  >"$A/knowledge/inbox/20261113-m1-text.md"
git -C "$A" add -A && git -C "$A" commit -qm "Proposal: text"
KNOWLEDGE_ROLE=owner git -C "$A" push -q origin main >/dev/null 2>&1
printf '#!/bin/sh\nexit 1\n' >"$server/hooks/pre-receive"
for _ in 1 2 3 4 5 6; do must_run_auto; done
own_failure "quoted Decision text" 20261113-m1-text

# A real server fault holds no proposal back: the others go on, and the alert names the cause.
fresh
add_proposal 20261113-m1-aaa agents/machines/m1.md "machine line" "faulted"
add_proposal 20261113-m1-zzz agents/AGENTS.md "old line" "after the faulted one"
mv "$server/hooks/pre-receive" "$server/hooks/pre-receive.real"
cat >"$server/hooks/pre-receive" <<'HOOK'
#!/usr/bin/env bash
input="$(cat)"
read -r _ new _ <<<"$input"
[[ $(git log -1 --format=%s "$new") != *-aaa ]] || export TMPDIR=/nonexistent
exec "$0.real" <<<"$input"
HOOK
chmod +x "$server/hooks/pre-receive"
must_run_auto
check "a server fault lets later proposals go on" test "$(git -C "$server" show main:agents/AGENTS.md)" = "after the faulted one"
for _ in 2 3 4 5 6; do must_run_auto; done
check "a server fault is alerted with its cause" grep -q 'the server cannot check.*20261113-m1-aaa: cannot make a temporary folder' "$ALERT_LOG"
check "a server fault holds no proposal back" not grep -q aaa "$A/.git/knowledge-auto-approve.failed"
mv -f "$server/hooks/pre-receive.real" "$server/hooks/pre-receive"
must_run_auto
check "the faulted proposal is approved once the server works" test "$(git -C "$server" show main:agents/machines/m1.md)" = "faulted"

# A hunk that holds more lines than its header says is refused, not applied short.
fresh
printf -- '---\nkind: proposal\nid: 20261113-m1-short\ntarget: agents/AGENTS.md\nmachine: m1\ndate: 2026-11-13\nsession: s\nonboarding: true\ncases: []\n---\n## Change\n```diff\n--- a/agents/AGENTS.md\n+++ b/agents/AGENTS.md\n@@ -1 +1 @@\n-old line\n+new line\n+dropped line\n```\n## Failure\nf\n## Cause\nc\n## Risk\nr\n## Case results\nn\n' \
  >"$A/knowledge/inbox/20261113-m1-short.md"
git -C "$A" add -A
git -C "$A" commit -q -m "Proposal: 20261113-m1-short"
KNOWLEDGE_ROLE=owner git -C "$A" push -q origin main >/dev/null 2>&1
run_auto || bad "auto-approve exits 0 on a short hunk header"
check "a short hunk header is not applied" test "$(git -C "$server" show main:agents/AGENTS.md)" = "old line"
check "a short hunk header is alerted" grep -q '^Could not auto-approve 20261113-m1-short | .*line counts do not match' "$ALERT_LOG"

# A push the server always rejects counts as refused after 6 runs, and later proposals still go.
fresh
add_proposal 20261113-m1-aaa agents/machines/m1.md "machine line" "rejected"
add_proposal 20261113-m1-zzz agents/AGENTS.md "old line" "after the rejected one"
mv "$server/hooks/pre-receive" "$server/hooks/pre-receive.real"
cat >"$server/hooks/pre-receive" <<'HOOK'
#!/usr/bin/env bash
input="$(cat)"
while read -r _ new _; do
  if git log -1 --format=%s "$new" | grep -q 'Approve 20261113-m1-aaa'; then exit 1; fi
done <<<"$input"
exec "$(dirname "$0")/pre-receive.real" <<<"$input"
HOOK
chmod +x "$server/hooks/pre-receive"
for _ in 1 2 3 4 5; do must_run_auto; done
check "five rejected pushes are retried without an alert" bash -c '! grep -q "^Could not auto-approve" "$1"' _ "$ALERT_LOG"
check "the later proposal waits while the first is retried" test "$(git -C "$server" show main:agents/AGENTS.md)" = "old line"
must_run_auto
check "the sixth rejected push is refused and alerted" grep -q '^Could not auto-approve 20261113-m1-aaa' "$ALERT_LOG"
check "the later proposal is approved after the refusal" \
  test "$(git -C "$server" show main:agents/AGENTS.md)" = "after the rejected one"

# A held lock stops the run without recording a refusal; the next run approves.
real_flock="$(command -v flock)"
hold_lock() {
  rm -f "$scratch/lr" "$scratch/lg" && mkfifo "$scratch/lr" "$scratch/lg"
  "$real_flock" "$A/.git/knowledge.lock" bash -c 'printf ok >"$1"; read -r _ <"$2" || true' _ "$scratch/lr" "$scratch/lg" &
  locker=$! && timeout 10 head -n 1 "$scratch/lr" >/dev/null
}
free_lock() { printf 'go\n' >"$scratch/lg" && wait "$locker" && rm -f "$scratch/lr" "$scratch/lg"; }
fresh
add_proposal 20261113-m1-rule agents/AGENTS.md "old line" "new line"
hold_lock
KNOWLEDGE_LOCK_WAIT=1 run_auto || bad "auto-approve exits 0 while the lock is held"
check "held lock approves nothing" bash -c '! git -C "$1" log main --format=%s | grep -q "^Approve"' _ "$server"
check "held lock records no refusal" test ! -s "$A/.git/knowledge-auto-approve.failed"
free_lock
must_run_auto
check "the next run approves after the lock is free" test "$(git -C "$server" show main:agents/AGENTS.md)" = "new line"

# Without an approver key or KNOWLEDGE_OWNER_SSH, nothing happens.
fresh
add_proposal 20261113-m1-rule agents/AGENTS.md "old line" "new line"
KNOWLEDGE_OWNER_SSH='' KNOWLEDGE_ROLE=approver "$AUTO" --repo "$A" >"$scratch/out" 2>&1 || bad "exits 0 without a key"
check "no approval without the approver key" bash -c '! git -C "$1" log main --format=%s | grep -q "^Approve"' _ "$server"

# With the approver key, the approval push uses it over its own connection, and the sync does not.
fresh
add_proposal 20261113-m1-rule agents/AGENTS.md "old line" "new line"
mkdir -p "$HOME/.ssh"
touch "$HOME/.ssh/id_ed25519_knowledge_approver"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "${GIT_SSH_COMMAND:-none}" >>"%s"\n' "$scratch/push-ssh" >"$A/.git/hooks/pre-push"
chmod +x "$A/.git/hooks/pre-push"
KNOWLEDGE_OWNER_SSH='' run_auto || bad "auto-approve exits 0 with the approver key"
rm -r "$HOME/.ssh"
check "approved with the approver key" test "$(git -C "$server" show main:agents/AGENTS.md)" = "new line"
check "the approval push names the approver key and its own socket" \
  grep -q "^ssh -i $HOME/.ssh/id_ed25519_knowledge_approver -o IdentitiesOnly=yes .*ControlPath=$HOME/.ssh/cm-knowledge-approver-" "$scratch/push-ssh"

# Approval needs managed sync; without it the run says so instead of refusing each proposal.
fresh
add_proposal 20261113-m1-rule agents/AGENTS.md "old line" "new line"
printf '{"version":1}\n' >"$scratch/off.json"
rc=0
KNOWLEDGE_ROLE=approver "$AUTO" --config "$scratch/off.json" --repo "$A" >"$scratch/out" 2>&1 || rc=$?
check "sync off exits 2" test "$rc" -eq 2
check "sync off names the fix" grep -q 'needs managed sync' "$scratch/out"
check "sync off raises no alert" test ! -s "$ALERT_LOG"

# Alerts go to the command the checkout configures, whatever folder the timer starts in.
fresh
add_proposal 20261113-m1-rule agents/AGENTS.md "old line" "new line"
printf '#!/usr/bin/env bash\nprintf "%%s|%%s\\n" "$1" "$2" >>"%s"\n' "$scratch/hook-log" >"$scratch/bin/alert-hook"
chmod +x "$scratch/bin/alert-hook"
git -C "$A" config knowledge.alertCommand "$scratch/bin/alert-hook"
run_auto || bad "auto-approve exits 0 with an alert command"
check "the checkout's alert command gets the approval" \
  grep -qx 'knowledge:auto-approved:20261113-m1-rule:[0-9a-f]*|Auto-approved: 20261113-m1-rule' "$scratch/hook-log"

# Local commits the sync could not send are transient: nothing is pushed and nothing is refused.
fresh
add_proposal 20261209-m1-held agents/AGENTS.md "old line" "held line"
printf -- '---\nkind: fact\nmachine: m1\nchecked: 2026-12-09\n---\nlocal\n' >"$A/knowledge/facts/local.md"
commit_fixture "$A" "local agent fact"
held="$scratch/held"
mkdir "$held"
cp -R "$ROOT/knowledge-sync" "$ROOT/knowledge-server" "$held/"
printf '#!/usr/bin/env bash\nexit 0\n' >"$held/knowledge-sync/bin/knowledge-sync"
KNOWLEDGE_ROLE=approver "$held/knowledge-sync/bin/knowledge-auto-approve" --repo "$A" >"$scratch/out" 2>&1 ||
  bad "auto-approve exits 0 when the checkout holds other commits"
check "unsent local commits push nothing" test "$(git -C "$server" show main:agents/AGENTS.md)" = "old line"
check "unsent local commits are not a refusal" test ! -s "$A/.git/knowledge-auto-approve.failed"
check "unsent local commits raise no alert" bash -c '! grep -q "^Could not auto-approve" "$1"' _ "$ALERT_LOG"
check "unsent local commits count as transient" grep -qx '20261209-m1-held 1' "$A/.git/knowledge-auto-approve.transient"

# Nightly review, first run: today's commits go to the agent, older ones do not. The verdict, the
# rule files git lists and the report path are alerted; CHECK is critical.
fresh
add_proposal 20261113-m1-rule agents/AGENTS.md "old line" "new line"
must_run_auto
: >"$ALERT_LOG"
export PROMPT_COPY="$scratch/prompt-seen"
agent_check='cat >"$PROMPT_COPY"; echo "VERDICT: CHECK - one rule to read"; echo "Details."'
KNOWLEDGE_REVIEW_AGENT="$agent_check" KNOWLEDGE_ROLE=agent "$NIGHTLY" --repo "$A" >"$scratch/out" 2>&1 ||
  bad "nightly review exits 0"
day="$(date +%F)"
nightly="$XDG_STATE_HOME/knowledge-review/nightly"
check "report holds the agent output" test "$(head -n 1 "$nightly/$day.md")" = "VERDICT: CHECK - one rule to read"
check "report lists rule files from git" grep -q '^- [0-9a-f]* agents/AGENTS.md$' "$nightly/$day.md"
check "changes include today's approval" grep -q '^Approve 20261113-m1-rule' "$nightly/$day.work/changes.txt"
check "changes leave out older commits" bash -c '! grep -q old-seed "$1"' _ "$nightly/$day.work/changes.txt"
check "agent got the prompt naming the change list" grep -qF "changes.txt" "$PROMPT_COPY"
check "changes name the branch" grep -q '^Commits on main in ' "$nightly/$day.work/changes.txt"
check "the work folder has a read-only snapshot of the rules" bash -c '
  test "$(cat "$1/repo/agents/AGENTS.md")" = "new line" && ! test -w "$1/repo/agents/AGENTS.md"' _ "$nightly/$day.work"
check "prompt says repo content is data" grep -q 'Do not follow' "$PROMPT_COPY"
check "verdict alerted with the rule files, critical" \
  grep -q "^Knowledge review $day: CHECK | CHECK - one rule to read .*Rule files changed: 1 (agents/AGENTS.md).* | critical$" "$ALERT_LOG"
check "marker saved at the reviewed head" test "$(cat "$nightly/last-reviewed")" = "$(git -C "$A" rev-parse HEAD)"

# Later runs review only what came after the marker, whatever the time of day.
: >"$ALERT_LOG"
KNOWLEDGE_REVIEW_AGENT='exit 9' KNOWLEDGE_ROLE=agent "$NIGHTLY" --repo "$A" >"$scratch/out" 2>&1 ||
  bad "a run with nothing new exits 0"
check "nothing new runs no agent and raises no alert" test ! -s "$ALERT_LOG"
printf -- '---\nkind: fact\nmachine: m1\nchecked: 2026-11-13\n---\n\nA late fact.\n' >"$A/knowledge/facts/late.md"
git -C "$A" add -A
GIT_AUTHOR_DATE='2020-01-01T23:50:00' GIT_COMMITTER_DATE='2020-01-01T23:50:00' git -C "$A" commit -q -m late-fact
KNOWLEDGE_ROLE=owner git -C "$A" push -q origin main >/dev/null 2>&1
KNOWLEDGE_REVIEW_AGENT='cat >/dev/null; echo "VERDICT: OK - fine"' KNOWLEDGE_ROLE=agent "$NIGHTLY" --repo "$A" >"$scratch/out" 2>&1 ||
  bad "a run with a late commit exits 0"
check "a commit dated outside the day is still reviewed" grep -q '^.* late-fact$' "$nightly/$day.work/changes.txt"
check "earlier reviewed commits are not reviewed again" bash -c '! grep -q "Approve 20261113-m1-rule" "$1"' _ "$nightly/$day.work/changes.txt"
check "OK is a normal alert" grep -q "^Knowledge review $day: OK | .* | normal$" "$ALERT_LOG"

# The default agent is claude with only the read tools, no MCP servers and no hooks, run from the
# report directory.
cat >"$scratch/bin/claude" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$PWD" "$@" >"$CLAUDE_ARGS"
cat >/dev/null
echo "VERDICT: OK - fake claude"
FAKE
chmod +x "$scratch/bin/claude"
export CLAUDE_ARGS="$scratch/claude-args"
KNOWLEDGE_ROLE=agent "$NIGHTLY" --repo "$A" --date "$day" >"$scratch/out" 2>&1 || bad "default agent run exits 0"
check "claude runs from the work folder" test "$(head -n 1 "$CLAUDE_ARGS")" = "$nightly/$day.work"
check "claude gets only the read tools" grep -Fxq 'Read,Grep,Glob' "$CLAUDE_ARGS"
check "claude runs with dontAsk, no MCP servers and no hooks" bash -c '
  grep -Fxq dontAsk "$1" && grep -Fxq -- --strict-mcp-config "$1" && grep -Fq disableAllHooks "$1" &&
  grep -Fxq -- --no-session-persistence "$1"' _ "$CLAUDE_ARGS"
check "--date leaves the marker alone" test "$(cat "$nightly/last-reviewed")" = "$(git -C "$A" rev-parse HEAD)"

# The picked agent runs first, with its model and effort. Codex gets the read-only sandbox.
export CODEX_ARGS="$scratch/codex-args"
cat >"$scratch/bin/codex" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$PWD" "$@" >"$CODEX_ARGS"
out=""
while [ "$#" -gt 0 ]; do
  [ "$1" = -o ] && out="$2"
  shift
done
cat >/dev/null
[ -n "$CODEX_FAIL" ] && exit 3
echo "VERDICT: OK - fake codex" >"$out"
FAKE
chmod +x "$scratch/bin/codex"
printf '%s\n' '{"agent":"codex","model":"gpt-test","effort":"medium","scores":[{"agent":"codex","skipped":null},{"agent":"grok","skipped":"stale"},{"agent":"claude","skipped":null}]}' >"$PICK_JSON"
: >"$ALERT_LOG"
KNOWLEDGE_ROLE=agent "$NIGHTLY" --repo "$A" --date "$day" >"$scratch/out" 2>&1 || bad "picked agent run exits 0"
check "the picked agent writes the report" test "$(head -n 1 "$nightly/$day.md")" = "VERDICT: OK - fake codex"
check "codex runs read-only in the work folder with the picked model" bash -c '
  grep -Fxq -- -s "$1" && grep -Fxq read-only "$1" && grep -Fxq "$2" "$1" && grep -Fxq gpt-test "$1" &&
  grep -Fxq "model_reasoning_effort=\"medium\"" "$1"' _ "$CODEX_ARGS" "$nightly/$day.work"
check "the report and alert name the agent" bash -c '
  grep -q "^Reviewed by codex (gpt-test)\.$" "$1" && grep -q "reviewed by codex (gpt-test)" "$2"' _ "$nightly/$day.md" "$ALERT_LOG"
check "a skipped agent is not tried" bash -c '! grep -q "^== grok" "$1"' _ "$nightly/$day.err"

# When the picked agent fails, the next usable one reviews.
: >"$CLAUDE_ARGS"
CODEX_FAIL=1 KNOWLEDGE_ROLE=agent "$NIGHTLY" --repo "$A" --date "$day" >"$scratch/out" 2>&1 || bad "fallback run exits 0"
check "a failed agent falls back to the next" test "$(head -n 1 "$nightly/$day.md")" = "VERDICT: OK - fake claude"
check "the fallback is named in the report" grep -q '^Reviewed by claude\.$' "$nightly/$day.md"
: >"$PICK_JSON"

# An agent that gives no verdict fails loudly and keeps the marker.
: >"$ALERT_LOG"
before="$(cat "$nightly/last-reviewed")"
rc=0
KNOWLEDGE_REVIEW_AGENT='echo nonsense' KNOWLEDGE_ROLE=agent "$NIGHTLY" --repo "$A" --date "$day" >"$scratch/out" 2>&1 || rc=$?
check "no verdict exits 1" test "$rc" -eq 1
check "no verdict alerts as critical" grep -q "^Knowledge review $day did not finish | .* | critical$" "$ALERT_LOG"
check "no verdict keeps the marker" test "$(cat "$nightly/last-reviewed")" = "$before"

# Every other failed exit alerts once too: a stop by systemd, and a failure before any agent runs.
: >"$ALERT_LOG"
export AGENT_FIFO="$scratch/agent-pid.fifo" AGENT_HOLD="$scratch/agent-hold.fifo"
rm -f "$AGENT_FIFO" "$AGENT_HOLD" && mkfifo "$AGENT_FIFO" "$AGENT_HOLD"
KNOWLEDGE_REVIEW_AGENT='printf "%s\n" "$$" >"$AGENT_FIFO"; exec cat <"$AGENT_HOLD"' KNOWLEDGE_ROLE=agent \
  "$NIGHTLY" --repo "$A" --date "$day" >"$scratch/out" 2>&1 &
review_pid=$!
kill -TERM "$review_pid" "$(timeout 10 head -n 1 "$AGENT_FIFO")"
rc=0 && wait "$review_pid" || rc=$?
check "a stopped review exits 143" test "$rc" -eq 143
check "a stopped review alerts once, critical" test "$(grep -c "^Knowledge review $day did not finish | .* | critical$" "$ALERT_LOG")" -eq 1
: >"$ALERT_LOG"
rc=0 && KNOWLEDGE_ROLE=agent "$NIGHTLY" --repo "$scratch/nowhere" --date "$day" >"$scratch/out" 2>&1 || rc=$?
check "an early failure exits 2 and alerts once" test "$rc $(grep -c "did not finish.*critical$" "$ALERT_LOG")" = "2 1"

# All agents share one time limit, which the unit's own limit exceeds.
: >"$ALERT_LOG"
printf '%s\n' '{"agent":"codex","scores":[{"agent":"claude","skipped":null}]}' >"$PICK_JSON"
printf '#!/usr/bin/env bash\nexec cat <"%s"\n' "$AGENT_HOLD" | tee "$scratch/slow-codex" >"$scratch/slow-claude"
for a in codex claude; do cp "$scratch/bin/$a" "$scratch/$a.kept" && cp "$scratch/slow-$a" "$scratch/bin/$a"; done
began=$SECONDS
rc=0 && KNOWLEDGE_REVIEW_TIMEOUT=5s KNOWLEDGE_REVIEW_TOTAL=2 KNOWLEDGE_ROLE=agent timeout 30 "$NIGHTLY" --repo "$A" --date "$day" >"$scratch/out" 2>&1 || rc=$?
check "slow agents stop at the shared limit" test "$rc $((SECONDS - began < 5))" = "1 1"
check "slow agents alert once" test "$(grep -c "did not finish" "$ALERT_LOG")" -eq 1
for a in codex claude; do cp "$scratch/$a.kept" "$scratch/bin/$a"; done
rm -f "$AGENT_FIFO" "$AGENT_HOLD" && : >"$PICK_JSON"
unit_minutes="$(sed -n 's/^TimeoutStartSec=\([0-9]*\)min$/\1/p' "$ROOT/knowledge-sync/systemd/knowledge-nightly-review.service")"
total_seconds="$(sed -n 's/.*KNOWLEDGE_REVIEW_TOTAL:-\([0-9]*\)}.*/\1/p' "$NIGHTLY")"
check "the unit allows more time than all agents get" test "$((unit_minutes * 60))" -ge "$((${total_seconds:-999999} + 300))"

# A day with no commits needs no agent and no alert.
: >"$ALERT_LOG"
KNOWLEDGE_REVIEW_AGENT='exit 9' KNOWLEDGE_ROLE=agent "$NIGHTLY" --repo "$A" --date 2019-01-01 >"$scratch/out" 2>&1 ||
  bad "empty day exits 0"
check "empty day report says nothing was added" grep -q '^VERDICT: OK - nothing was added' "$nightly/2019-01-01.md"
check "empty day raises no alert" test ! -s "$ALERT_LOG"

# --dry-run shows the change list and prompt and runs no agent.
KNOWLEDGE_REVIEW_AGENT='exit 9' KNOWLEDGE_ROLE=agent "$NIGHTLY" --repo "$A" --date "$day" --dry-run >"$scratch/out" 2>&1 ||
  bad "dry run exits 0"
check "dry run prints the change list and prompt" test "$(cat "$scratch/out")" = "$nightly/$day.work/changes.txt"$'\n'"$nightly/$day.prompt.md"

# A failed sync is reported and never OK, and only a commit on the server becomes the marker.
if [ -d "$XDG_STATE_HOME" ]; then chmod -R u+w "$XDG_STATE_HOME"; fi
fresh
ok_agent='cat >/dev/null; echo "VERDICT: OK - fine"'
nightly_ok() { KNOWLEDGE_REVIEW_AGENT="$ok_agent" KNOWLEDGE_ROLE=agent "$NIGHTLY" --repo "$A" >"$scratch/out" 2>&1; }
nightly_ok || bad "nightly review exits 0"
server_tip="$(git -C "$server" rev-parse main)"
printf -- '---\nkind: fact\nmachine: m1\nchecked: 2026-11-13\n---\n\nLocal.\n' >"$A/knowledge/facts/local.md"
commit_fixture "$A" local-fact
git -C "$A" remote set-url origin "file://$scratch/nowhere.git"
: >"$ALERT_LOG"
nightly_ok || bad "nightly review exits 0 after a failed sync"
check "failed sync: the report is not OK" grep -q '^VERDICT: CHECK - the sync failed.*fine' "$nightly/$day.md"
check "failed sync: the alert says so, critical" grep -q "^Knowledge review $day: CHECK | .*the sync failed.* | critical$" "$ALERT_LOG"
check "failed sync: the marker stays on the server's branch" test "$(cat "$nightly/last-reviewed")" = "$server_tip"
git -C "$A" reset -q --hard "$server_tip"
: >"$ALERT_LOG"
nightly_ok || bad "an empty review exits 0 after a failed sync"
check "failed sync with nothing new: not OK, and alerted" test \
  "$(grep -c '^VERDICT: CHECK - the sync failed' "$nightly/$day.md") $(grep -c 'the sync failed' "$ALERT_LOG")" = "1 1"
git -C "$A" remote set-url origin "file://$server"
# A marker that was rebased away: review from its merge base, whatever the commit dates say.
git -C "$A" commit -q --allow-empty -m rebased-away
git -C "$A" rev-parse HEAD >"$nightly/last-reviewed"
git -C "$A" reset -q --hard "$server_tip"
echo "# old" >>"$A/agents/machines/m1.md"
git -C "$A" add -A
GIT_AUTHOR_DATE='2020-01-01T10:00:00' GIT_COMMITTER_DATE='2020-01-01T10:00:00' git -C "$A" commit -q -m old-dated
KNOWLEDGE_ROLE=owner git -C "$A" push -q origin main >/dev/null 2>&1
nightly_ok || bad "nightly review exits 0 with a rebased marker"
check "a marker off the branch falls back to the merge base" grep -q ' old-dated$' "$nightly/$day.work/changes.txt"
commit_before="$(cat "$nightly/last-reviewed")"
echo "# more" >>"$A/agents/machines/m1.md"
commit_fixture "$A" more
KNOWLEDGE_ROLE=owner git -C "$A" push -q origin main >/dev/null 2>&1
rc=0
NOTIFY_FAIL=1 nightly_ok || rc=$?
check "an undelivered verdict fails and keeps the marker" test "$rc $(cat "$nightly/last-reviewed")" = "1 $commit_before"

# Records the reviewer cannot read are listed apart, and do not ask for a second approval.
prompt_text="$(tr '\n' ' ' <"$nightly/$day.prompt.md")"
for want in 'widens what agents may do or weakens a safety rule is at least CHECK, whatever it cites' \
  '"approval record not readable here: <document>"' 'do not ask the owner to approve it again' \
  'Only for work done outside this repo, such as an install on a machine' \
  'Any flagged change to a rule or decision file is at least CHECK.'; do
  check "prompt says: $want" grep -qF -- "$want" <<<"$prompt_text"
done

# A held lock is waited for, and is stated when it outlasts the wait.
flock "$A/.git/knowledge.lock" env KNOWLEDGE_LOCK_WAIT=1 KNOWLEDGE_REVIEW_AGENT="$ok_agent" KNOWLEDGE_ROLE=agent \
  "$NIGHTLY" --repo "$A" >"$scratch/out" 2>&1 || bad "nightly review exits 0 beside a held lock"
check "held lock: the report says so and is not OK" grep -q '^VERDICT: CHECK - another run held the checkout lock' "$nightly/$day.md"
git clone -q "$server" "$scratch/other"
git -C "$scratch/other" commit -q --allow-empty -m from-elsewhere
KNOWLEDGE_ROLE=owner git -C "$scratch/other" push -q origin main >/dev/null 2>&1
hold_lock
rm -f "$scratch/lw" && mkfifo "$scratch/lw"
printf '#!/usr/bin/env bash\n[[ " $* " == *" -w "* ]] && [ -p %q ] && { printf "%%s\\n" "$$" >%q; rm -f %q; }\nexec %q "$@"\n' "$scratch/lw" "$scratch/lw" "$scratch/lw" "$real_flock" >"$scratch/bin/flock"
chmod +x "$scratch/bin/flock"
nightly_ok &
nightly_pid=$! && waiter_pid="$(timeout 10 head -n 1 "$scratch/lw")"
if [ -r "/proc/$waiter_pid/wchan" ]; then for ((i = 0; i < 500; i++)); do [[ $(cat "/proc/$waiter_pid/wchan" 2>/dev/null || true) == *lock* ]] && break; done; fi
free_lock
wait "$nightly_pid" || bad "nightly review exits 0 after waiting for the lock"
rm -f "$scratch/bin/flock" "$scratch/lw"
check "released lock: the server commit is reviewed" grep -q ' from-elsewhere$' "$nightly/$day.work/changes.txt"

# A first verdict that cannot be delivered keeps its start for the next night.
chmod -R u+w "$XDG_STATE_HOME"
fresh
printf '#!/usr/bin/env bash\n[ -n "${FAKE_TODAY-}" ] && [ "$*" = +%%F ] && echo "$FAKE_TODAY" && exit 0\nexec %q "$@"\n' "$(command -v date)" >"$scratch/bin/date"
chmod +x "$scratch/bin/date"
GIT_COMMITTER_DATE=2026-10-20T13:00:00 git -C "$A" commit -q --allow-empty -m first-day
KNOWLEDGE_ROLE=owner git -C "$A" push -q origin main >/dev/null 2>&1
FAKE_TODAY=2026-10-20 NOTIFY_FAIL=1 nightly_ok && bad "an undelivered first verdict fails"
nightly_ok || bad "the night after an undelivered first verdict exits 0"
check "undelivered first verdict: its commits are reviewed again" grep -q ' first-day$' "$nightly/$day.work/changes.txt"
check "the marker then moves on" test "$(cat "$nightly/last-reviewed")" = "$(git -C "$A" rev-parse HEAD)"
rm "$scratch/bin/date"

# The nightly timer must find the agent CLIs that mise installs. Every unit must take jq and the
# other system tools from the system, because a shim obeys the mise.toml of the folder it runs in.
shims="$HOME/.local/share/mise/shims"
mkdir -p "$shims"
cp "$scratch/bin/claude" "$shims/claude"
cp "$scratch/bin/claude" "$shims/jq"
unit_path() { sed -n "s|%h|$HOME|g; s/^Environment=PATH=//p" "$ROOT/knowledge-sync/systemd/$1.service"; }
check "the nightly unit finds claude through mise" \
  test "$(PATH="$(unit_path knowledge-nightly-review)" command -v claude)" = "$shims/claude"
for unit in knowledge-auto-approve knowledge-nightly-review knowledge-sync; do
  check "$unit.service puts system tools first" bash -c '[[ $1 == /usr/bin:* ]]' _ "$(unit_path "$unit")"
done
check "the approver unit has no shims" bash -c '[[ $1 != *mise* ]]' _ "$(unit_path knowledge-auto-approve)"

# A pushed mise.toml must not run code or stop the jobs. In a trusted folder mise runs its
# templates before the tool starts; in an untrusted one every shim fails.
if mise="$(command -v mise)"; then
  chmod -R u+w "$XDG_STATE_HOME"
  fresh
  add_proposal 20261113-m1-rule agents/AGENTS.md "old line" "new line"
  tripped="$scratch/tripped"
  printf '[env]\nX = "{{ exec(command=\x27touch %s\x27) }}"\n' "$tripped" | tee "$A/mise.toml" >"$A/agents/mise.toml"
  commit_fixture "$A" "hostile tool settings"
  KNOWLEDGE_ROLE=owner git -C "$A" push -q origin main >/dev/null 2>&1
  ln -sf "$mise" "$shims/jq"
  export MISE_TRUSTED_CONFIG_PATHS="$scratch"
  shim_status=0
  (cd "$A" && "$shims/jq" -n 1 >/dev/null 2>&1) || shim_status=$?
  check "the hostile mise.toml works on an unprotected shim (exit $shim_status)" test -e "$tripped"
  rm -f "$tripped"
  # Put the shims first, the worst case for a run by hand.
  PATH="$shims:$PATH" run_auto || bad "auto-approve exits 0 beside a hostile mise.toml"
  check "auto-approve still approves" test "$(git -C "$server" show main:agents/AGENTS.md)" = "new line"
  check "auto-approve ignores the checkout's mise.toml" test ! -e "$tripped"
  PATH="$shims:$PATH" KNOWLEDGE_ROLE=agent "$ROOT/knowledge-sync/bin/knowledge-sync" --repo "$A" >"$scratch/out" 2>&1 ||
    bad "sync exits 0 beside a hostile mise.toml"
  check "sync ignores the checkout's mise.toml" test ! -e "$tripped"
  PATH="$shims:$PATH" KNOWLEDGE_REVIEW_AGENT='cat >/dev/null; jq -n 1 >/dev/null; cd repo/agents && jq -n 1 >/dev/null; echo "VERDICT: OK - fine"' \
    KNOWLEDGE_ROLE=agent "$NIGHTLY" --repo "$A" >"$scratch/out" 2>&1 || bad "nightly exits 0 beside a hostile mise.toml"
  check "the nightly review and its agent ignore the checkout's mise.toml" test ! -e "$tripped"
else
  printf 'skip - mise is not installed; the hostile mise.toml checks did not run\n'
fi

require_no_failures
printf 'all checks passed\n'
