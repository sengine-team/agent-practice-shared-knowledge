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

# An approval that lands while the job dies, or whose connection drops, is still alerted once.
for how in killed dropped; do
  fresh
  add_proposal 20261113-m1-rule agents/AGENTS.md "old line" "new line"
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
fresh
add_proposal 20261113-m1-rule agents/AGENTS.md "old line" "new line"
kill_auto after push
echo "my edit" >"$A/agents/AGENTS.md"
run_auto || bad "a run beside an edit exits 0"
check "landed approval alerted although the listing failed" test "$(alerts '^Auto-approved: 20261113-m1-rule')" -eq 1
check "the edit is kept" test "$(cat "$A/agents/AGENTS.md")" = "my edit"

# A review killed before its commit stops the sync, with one alert per incident and nothing lost.
fresh
add_proposal 20261113-m1-rule agents/AGENTS.md "old line" "new line"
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
fresh
add_proposal 20261113-m1-rule agents/AGENTS.md "old line" "new line"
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
fresh
add_proposal 20261113-m1-rule agents/AGENTS.md "old line" "new line"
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
fresh
add_proposal 20261113-m1-rule agents/AGENTS.md "old line" "new line"
printf '#!/usr/bin/env bash\necho "knowledge-review: another knowledge-sync or knowledge-review is running" >&2\nexit 2\n' >"$killed/busy"
sed -i 's|kill -9 [$][$]|exec bash "${BASH_SOURCE[0]%/*}/../../busy"|' "$killed/knowledge-sync/bin/knowledge-review"
KNOWLEDGE_ROLE=approver "$killed/knowledge-sync/bin/knowledge-auto-approve" --repo "$A" >"$scratch/out" 2>&1 || true
check "nothing committed: no pending record" test ! -s "$A/.git/knowledge-auto-approve.pending"
KNOWLEDGE_ROLE=owner "$ROOT/knowledge-sync/bin/knowledge-review" --repo "$A" approve 20261113-m1-rule >/dev/null 2>&1 || bad "approve by hand"
run_auto || true
check "nothing committed: approval by hand is not automatic" test ! -s "$ALERT_LOG"

# One killed after its commit is saved on a conflict branch by the next agent sync, not lost.
fresh
add_proposal 20261113-m1-rule agents/AGENTS.md "old line" "new line"
kill_auto before push
git -C "$A" config user.name "$GIT_AUTHOR_NAME"
git -C "$A" config user.email "$OWNER_EMAIL"
sha="$(git -C "$A" rev-parse HEAD)"
KNOWLEDGE_ROLE=agent "$ROOT/knowledge-sync/bin/knowledge-sync" --repo "$A" >/dev/null 2>&1 || true
check "killed before the push: the commit is saved on the server" test \
  "$(git -C "$server" log -1 --format=%s "$sha") $(git -C "$server" for-each-ref --contains "$sha" --format='%(refname:short)' | cut -d/ -f1)" = "Approve 20261113-m1-rule conflict"
check "killed before the push: one alert" test "$(wc -l <"$ALERT_LOG")" -eq 1

# A proposal refused after retries and then approved by hand is not reported as automatic.
fresh
add_proposal 20261113-m1-rule agents/AGENTS.md "old line" "new line"
mv "$server/hooks/pre-receive" "$server/hooks/pre-receive.real"
printf '#!/usr/bin/env bash\nexit 1\n' >"$server/hooks/pre-receive"
chmod +x "$server/hooks/pre-receive"
for _ in {1..6}; do run_auto || true; done
check "refused after retries" test "$(alerts '^Could not auto-approve 20261113-m1-rule')" -eq 1
mv -f "$server/hooks/pre-receive.real" "$server/hooks/pre-receive"
KNOWLEDGE_ROLE=owner "$ROOT/knowledge-sync/bin/knowledge-review" --repo "$A" approve 20261113-m1-rule >/dev/null 2>&1 || bad "approve by hand"
run_auto || true
check "an approval by hand is not called automatic" test "$(alerts '^Auto-approved')" -eq 0

# After a failed or killed push, a later approval by hand is not reported as automatic.
for how in refused killed; do
  fresh
  add_proposal 20261113-m1-rule agents/AGENTS.md "old line" "new line"
  if [ "$how" = refused ]; then
    mv "$server/hooks/pre-receive" "$server/hooks/pre-receive.real"
    printf '#!/usr/bin/env bash\nexit 1\n' >"$server/hooks/pre-receive"
    chmod +x "$server/hooks/pre-receive"
    run_auto || true
    mv -f "$server/hooks/pre-receive.real" "$server/hooks/pre-receive"
  else
    kill_auto before push
    git -C "$A" reset -q --keep HEAD^
    git -C "$A" remote set-url origin "file://$scratch/nowhere.git"
    run_auto || true
    git -C "$A" remote set-url origin "file://$server"
  fi
  sleep 1 # commit times are whole seconds
  KNOWLEDGE_ROLE=owner "$ROOT/knowledge-sync/bin/knowledge-review" --repo "$A" approve 20261113-m1-rule >/dev/null 2>&1 || bad "approve by hand"
  run_auto || true
  check "$how push: approval by hand is not automatic" test "$(alerts '^Auto-approved') $(wc -c <"$A/.git/knowledge-auto-approve.pending")" = "0 0"
done

# A retry that is killed after its push landed is alerted, despite the earlier attempt's end time.
fresh
add_proposal 20261113-m1-rule agents/AGENTS.md "old line" "new line"
mv "$server/hooks/pre-receive" "$server/hooks/pre-receive.real"
printf '#!/usr/bin/env bash\nexit 1\n' >"$server/hooks/pre-receive"
chmod +x "$server/hooks/pre-receive"
run_auto || true
mv -f "$server/hooks/pre-receive.real" "$server/hooks/pre-receive"
sleep 1 # commit times are whole seconds
kill_auto after push
check "killed retry: landed without an alert" test "$(git -C "$server" show main:agents/AGENTS.md) $(alerts '^Auto-approved')" = "new line 0"
run_auto || true
check "killed retry: the next run alerts" test "$(alerts '^Auto-approved: 20261113-m1-rule')" -eq 1

# The last retry's push landed but its connection dropped: that is an approval, not a refusal.
fresh
add_proposal 20261113-m1-rule agents/AGENTS.md "old line" "new line"
printf '20261113-m1-rule 5\n' >"$A/.git/knowledge-auto-approve.transient"
rm -rf "$scratch/kill"
git_killing after push "$scratch/kill"
sed -i "$drop" "$scratch/kill/git"
KNOWLEDGE_ROLE=approver run_killed "$scratch/kill" "$AUTO" --repo "$A" || true
check "a landed last retry is reported as approved" test "$(alerts '^Auto-approved') $(alerts '^Could not')" = "1 0"

# Two runs never overlap.
fresh
add_proposal 20261113-m1-rule agents/AGENTS.md "old line" "new line"
flock "$A/.git/knowledge-auto-approve.lock" "$AUTO" --repo "$A" >"$scratch/out" 2>&1 || bad "a second run exits 0"
check "a second run does nothing" grep -q 'another run is still going' "$scratch/out"

require_no_failures
printf 'all checks passed\n'
