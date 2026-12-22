#!/usr/bin/env bash
# Each approval commit on the server is alerted once, with its own commit and file, also after a
# failed push, a killed retry or a failed git log.
# shellcheck disable=SC2016
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/auto-approve-fixture.bash
source "$ROOT/tests/auto-approve-fixture.bash"
# shellcheck source=tests/kill-git.bash
source "$ROOT/tests/kill-git.bash"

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

require_no_failures
printf 'all checks passed\n'
