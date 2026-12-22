#!/usr/bin/env bash
# Stop knowledge-auto-approve at its worst moments. Each approval is reported once, each stopped
# review is reported once, and nothing in the checkout is discarded.
# shellcheck disable=SC2016
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/auto-approve-fixture.bash
source "$ROOT/tests/auto-approve-fixture.bash"
# shellcheck source=tests/kill-git.bash
source "$ROOT/tests/kill-git.bash"
kill_auto() { # kill_auto WHEN WORD
  rm -rf "$scratch/kill"
  git_killing "$1" "$2" "$scratch/kill"
  KNOWLEDGE_ROLE=approver run_killed "$scratch/kill" "$AUTO" --repo "$A" || true
  flock "$A/.git/knowledge.lock" true
  flock "$A/.git/knowledge-auto-approve.lock" true
}
# Turn the kill into a dropped connection: the server took the push, but git reports a failure.
drop='s|^stop() .*|stop() { git update-ref refs/remotes/origin/main "$(git rev-parse HEAD^)"; code=1; }|'
alerts() { grep -c -- "$1" "$ALERT_LOG" || true; }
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

# An approval that lands while the job dies, or whose connection drops, is still alerted once.
for how in killed dropped; do
  one_rule
  rm -rf "$scratch/kill"
  git_killing after push "$scratch/kill"
  [ "$how" = killed ] || sed -i "$drop" "$scratch/kill/git"
  KNOWLEDGE_ROLE=approver run_killed "$scratch/kill" "$AUTO" --repo "$A" || true
  flock "$A/.git/knowledge.lock" true
  check "$how: the approval landed without an alert" test \
    "$(git -C "$server" show main:agents/AGENTS.md) $(wc -l <"$ALERT_LOG")" = "new line 0"
  run_auto || bad "$how: the next run exits 0"
  sha="$(git -C "$server" log -1 --format=%h main)"
  check "$how: the next run alerts" grep -q "^Auto-approved: 20261113-m1-rule | Changed agents/AGENTS.md in commit $sha" "$ALERT_LOG"
  run_auto || true
  check "$how: alerted once, and nothing refused" test "$(wc -l <"$ALERT_LOG")" -eq 1
done

# The landed approval is alerted even when the inbox cannot be read.
one_rule
kill_auto after push
echo "my edit" >"$A/agents/AGENTS.md"
run_auto || bad "a run beside an edit exits 0"
check "landed approval alerted although the listing failed" test "$(alerts '^Auto-approved: 20261113-m1-rule')" -eq 1
check "the edit is kept" test "$(cat "$A/agents/AGENTS.md")" = "my edit"

# A review killed before its commit stops the sync, with one alert per incident and nothing lost.
one_rule
kill_auto before commit
left="$(git -C "$A" status --porcelain)"
for _ in {1..14}; do run_auto || bad "a run after a killed review exits 0"; done
check "killed review: one alert in 14 runs" test "$(wc -l <"$ALERT_LOG")" -eq 1
check "killed review: the alert names the files" grep -q 'Files: agents/AGENTS.md knowledge/inbox/20261113-m1-rule.md ' "$ALERT_LOG"
check "killed review: files untouched" test "$(git -C "$A" status --porcelain)" = "$left"
fix="$(sed -n 's/.*To drop the changes: \(git .*\) | normal$/\1/p' "$ALERT_LOG")"
bash -c "$fix"
check "killed review: the named command clears it" test -z "$(git -C "$A" status --porcelain)"
run_auto || true
check "killed review: then approved" test "$(git -C "$server" show main:agents/AGENTS.md)" = "new line"
: >"$ALERT_LOG"
echo "again" >"$A/agents/AGENTS.md"
for _ in {1..7}; do run_auto || true; done
check "a second incident alerts once more" test "$(wc -l <"$ALERT_LOG")" -eq 1

# An alert that nothing delivered is tried again, and never aborts the job. The odd name is quoted.
fresh
odd="agents/a b's.md"
echo one >"$A/$odd"
commit_fixture "$A" odd
KNOWLEDGE_ROLE=owner git -C "$A" push -q origin main >/dev/null 2>&1
echo two >"$A/$odd"
for _ in {1..4}; do NOTIFY_FAIL=1 run_auto || bad "a run with an undelivered alert exits 0"; done
check "undelivered unclean alert leaves no marker" test ! -e "$A/.git/knowledge-sync.unclean-alerted"
for _ in {1..3}; do run_auto || true; done
check "undelivered unclean alert is raised once later" test "$(wc -l <"$ALERT_LOG")" -eq 1
fix="$(sed -n 's/.*To drop the changes: \(git .*\) | normal$/\1/p' "$ALERT_LOG")"
bash -c "$fix" || bad "the quoted command runs"
check "quoted restore command clears an odd name" test "$(cat "$A/$odd")" = one
fresh
add_proposal 20261113-m1-aaa agents/AGENTS.md "no such line" "new line"
add_proposal 20261113-m1-rule agents/AGENTS.md "old line" "new line"
NOTIFY_FAIL=1 run_auto || bad "a run with undelivered alerts exits 0"
check "an undelivered alert does not stop later approvals" test "$(git -C "$server" show main:agents/AGENTS.md)" = "new line"
run_auto || true
run_auto || true
check "undelivered approval and refusal alerts are raised once later" test \
  "$(alerts '^Auto-approved: 20261113-m1-rule') $(alerts '^Could not auto-approve 20261113-m1-aaa')" = "1 1"

# A temporary fault is never a refusal for good: it is tried again after a day, with a new alert.
day_passes() { awk '{ if ($4 == "retry") $5 -= 90000; print }' "$A/.git/knowledge-auto-approve.failed" >"$scratch/f" && cp "$scratch/f" "$A/.git/knowledge-auto-approve.failed"; }
one_rule
touch "$A/.git/index.lock"
for _ in {1..5}; do run_auto || true; done
check "stale index.lock: five tries without a refusal" test "$(wc -l <"$ALERT_LOG")" -eq 0
for _ in {1..12}; do run_auto || true; done
check "stale index.lock: one alert that names the lock" test "$(wc -l <"$ALERT_LOG") $(alerts '^Could not auto-approve.*index.lock')" = "1 1"
day_passes
for _ in {1..7}; do run_auto || true; done
check "stale index.lock: alerted again after a day" test "$(wc -l <"$ALERT_LOG")" -eq 2
rm "$A/.git/index.lock"
day_passes
run_auto || true
check "stale index.lock: approved once it is gone" test "$(git -C "$server" show main:agents/AGENTS.md)" = "new line"

# A knowledge-review that a signal stops says nothing; the alert still gives a reason.
one_rule
killed="$scratch/killed"
rm -rf "$killed"
mkdir "$killed"
cp -R "$ROOT/knowledge-sync" "$ROOT/knowledge-server" "$killed/"
mv "$killed/knowledge-sync/bin/knowledge-review" "$killed/knowledge-sync/bin/real-review"
printf '#!/usr/bin/env bash\ncase " $* " in *" approve "*) kill -9 $$ ;; esac\nexec "${BASH_SOURCE[0]%%/*}/real-review" "$@"\n' >"$killed/knowledge-sync/bin/knowledge-review"
chmod +x "$killed/knowledge-sync/bin/knowledge-review"
for _ in {1..7}; do KNOWLEDGE_ROLE=approver "$killed/knowledge-sync/bin/knowledge-auto-approve" --repo "$A" >"$scratch/out" 2>&1 || true; done
check "signal exit: one alert after six tries, with a reason" test \
  "$(wc -l <"$ALERT_LOG") $(alerts 'It ended with exit 137 and no message')" = "1 1"
day_passes
run_auto || true
check "signal exit: approved after a day" test "$(git -C "$server" show main:agents/AGENTS.md)" = "new line"

# A busy checkout commits nothing, so a later approval by hand is not reported as automatic.
one_rule
printf '#!/usr/bin/env bash\necho "knowledge-review: another knowledge-sync or knowledge-review is running" >&2\nexit 2\n' >"$killed/busy"
sed -i 's|kill -9 [$][$]|exec bash "${BASH_SOURCE[0]%/*}/../../busy"|' "$killed/knowledge-sync/bin/knowledge-review"
KNOWLEDGE_ROLE=approver "$killed/knowledge-sync/bin/knowledge-auto-approve" --repo "$A" >"$scratch/out" 2>&1 || true
check "nothing committed: no pending record" test ! -s "$A/.git/knowledge-auto-approve.pending"
KNOWLEDGE_ROLE=owner "$ROOT/knowledge-sync/bin/knowledge-review" --repo "$A" approve 20261113-m1-rule >/dev/null 2>&1 || bad "approve by hand"
run_auto || true
check "nothing committed: approval by hand is not automatic" test ! -s "$ALERT_LOG"

# One killed after its commit is saved on a conflict branch by the next agent sync, not lost.
one_rule
kill_auto before push
git -C "$A" config user.name "$GIT_AUTHOR_NAME"
git -C "$A" config user.email "$OWNER_EMAIL"
sha="$(git -C "$A" rev-parse HEAD)"
KNOWLEDGE_ROLE=agent "$ROOT/knowledge-sync/bin/knowledge-sync" --repo "$A" >/dev/null 2>&1 || true
check "killed before the push: the commit is saved on the server" test \
  "$(git -C "$server" log -1 --format=%s "$sha") $(git -C "$server" for-each-ref --contains "$sha" --format='%(refname:short)' | cut -d/ -f1)" = "Approve 20261113-m1-rule conflict"
check "killed before the push: one alert" test "$(wc -l <"$ALERT_LOG")" -eq 1

# A proposal refused after retries and then approved by hand is not reported as automatic.
one_rule
reject_pushes
for _ in {1..6}; do run_auto || true; done
check "refused after retries" test "$(alerts '^Could not auto-approve 20261113-m1-rule')" -eq 1
accept_pushes
sleep 1 # the kept record ends this second
KNOWLEDGE_ROLE=owner "$ROOT/knowledge-sync/bin/knowledge-review" --repo "$A" approve 20261113-m1-rule >/dev/null 2>&1 || bad "approve by hand"
run_auto || true
check "an approval by hand is not called automatic" test "$(alerts '^Auto-approved')" -eq 0

# After a failed push, also the sixth, a later approval is not reported as automatic.
for tries in 0 5; do
  one_rule
  printf '20261113-m1-rule %s\n' "$tries" >"$A/.git/knowledge-auto-approve.transient"
  reject_pushes
  run_auto || true
  accept_pushes
  sleep 1 # commit times are whole seconds
  KNOWLEDGE_ROLE=owner "$ROOT/knowledge-sync/bin/knowledge-review" --repo "$A" approve 20261113-m1-rule >/dev/null 2>&1 || bad "approve by hand"
  run_auto || true
  check "failed push $tries: approval by hand is not called automatic" test \
    "$(alerts '^Auto-approved') $(alerts "$neutral") $(wc -c <"$A/.git/knowledge-auto-approve.pending")" = "0 1 0"
done

# A retry that is killed after its push landed is alerted, despite the earlier attempt's end time.
one_rule
reject_pushes
run_auto || true
accept_pushes
sleep 1
kill_auto after push
check "killed retry: landed without an alert" test "$(git -C "$server" show main:agents/AGENTS.md) $(alerts '^Auto-approved')" = "new line 0"
run_auto || true
check "killed retry: the next run alerts" test "$(alerts '^Auto-approved: 20261113-m1-rule')" -eq 1

# Every "Approve <id>" commit gets one alert with its own commit and file, oldest first.
for second in agents/machines/m1.md tool.sh; do
  one_rule
  NOTIFY_FAIL=1 run_auto || true
  if [ "$second" = tool.sh ]; then
    echo code >"$A/$second"
    commit_fixture "$A" "Approve 20261113-m1-rule"
    KNOWLEDGE_ROLE=owner git -C "$A" push -q origin main >/dev/null 2>&1
  else
    mkdir -p "$A/knowledge/inbox"
    add_proposal 20261113-m1-rule "$second" "machine line" "machine line 2"
    NOTIFY_FAIL=1 run_auto || true
  fi
  NOTIFY_FAIL_ON="$second" run_auto || true
  run_auto || true
  run_auto || true
  read -r -d '' one two < <(git -C "$server" log --reverse --format=%h --grep='^Approve ') || true
  check "two commits, second changes $second: each alerted once" test \
    "$(sed -n 's/.*Changed \(.*\) in commit \([0-9a-f]*\)\..*/\1 \2/p' "$ALERT_LOG")" = "agents/AGENTS.md $one"$'\n'"$second $two"
done

# A failed git log is not "not landed": the record stays.
one_rule
kill_auto after push
printf '#!/usr/bin/env bash\n[[ "$*" != log*..refs/remotes/* ]] || exit 128\nexec %q "$@"\n' "$(real_command git)" >"$scratch/bin/git"
chmod +x "$scratch/bin/git"
run_auto || true
rm "$scratch/bin/git"
run_auto || true
check "failed git log: alerted on the next run" test "$(alerts '^Auto-approved: 20261113-m1-rule')" -eq 1

# The clock steps back during an approval: the commit is dated after the end of the review.
one_rule
ahead 3 run_auto || bad "a run with the clock stepped back exits 0"
check "commit ahead of the clock: alerted" test "$(alerts '^Auto-approved: 20261113-m1-rule')" -eq 1
one_rule
ahead 20 kill_auto after push
run_auto || true
check "killed, commit ahead of the clock: alerted" test "$(alerts "$neutral")" -eq 1

# A local approval left by a killed job is rebased and pushed by a later sync, with a new date.
one_rule
kill_auto before push
git -C "$A" config user.name "$GIT_AUTHOR_NAME"
git -C "$A" config user.email "$OWNER_EMAIL"
git -C "$A" remote set-url origin "file://$scratch/nowhere.git"
run_auto || true
git -C "$A" remote set-url origin "file://$server"
git -C "$server" update-ref refs/heads/main "$(git -C "$server" commit-tree -m elsewhere -p main 'main^{tree}')"
sleep 1
run_auto || true
check "leftover approval pushed later: alerted" test \
  "$(git -C "$server" show main:agents/AGENTS.md) $(alerts "$neutral")" = "new line 1"

# The last retry's push landed but its connection dropped: that is an approval, not a refusal.
one_rule
printf '20261113-m1-rule 5\n' >"$A/.git/knowledge-auto-approve.transient"
rm -rf "$scratch/kill"
git_killing after push "$scratch/kill"
sed -i "$drop" "$scratch/kill/git"
KNOWLEDGE_ROLE=approver run_killed "$scratch/kill" "$AUTO" --repo "$A" || true
check "a landed last retry is reported as approved" test "$(alerts '^Auto-approved') $(alerts '^Could not')" = "1 0"

# Two runs never overlap.
one_rule
flock "$A/.git/knowledge-auto-approve.lock" "$AUTO" --repo "$A" >"$scratch/out" 2>&1 || bad "a second run exits 0"
check "a second run does nothing" grep -q 'another run is still going' "$scratch/out"

require_no_failures
printf 'all checks passed\n'
