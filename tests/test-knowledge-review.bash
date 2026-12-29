#!/usr/bin/env bash
# shellcheck disable=SC2016
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REVIEW="$ROOT/knowledge-sync/bin/knowledge-review"
LIB_SRC="$ROOT/knowledge-server/lib"

# shellcheck source=tests/test-lib.bash
source "$ROOT/tests/test-lib.bash"
failures=0
new_test_scratch

isolated_git_home
disable_git_maintenance
OWNER_EMAIL='review@example.test'
export GIT_AUTHOR_NAME='Synthetic Reviewer' GIT_AUTHOR_EMAIL="$OWNER_EMAIL"
export GIT_COMMITTER_NAME='Synthetic Reviewer' GIT_COMMITTER_EMAIL="$OWNER_EMAIL"
export KNOWLEDGE_ROLE=owner KNOWLEDGE_HOST=testhost KNOWLEDGE_HOSTNAME=testhost
unset KNOWLEDGE_ALERT_COMMAND KNOWLEDGE_REPO KNOWLEDGE_OWNER_SSH XDG_CONFIG_HOME
export KNOWLEDGE_CONFIG="$scratch/managed.json"
printf '%s\n' '{"version":1,"sync":{"mode":"manual","transport":"managed"}}' >"$KNOWLEDGE_CONFIG"

server="$scratch/server.git"
A="$scratch/A"
code=0
out=""

proposal() { # proposal ID TARGET [DIFF_OLD DIFF_NEW [MACHINE]]
  local id="$1" target="$2" machine="${5:-m1}"
  printf -- '---\nkind: proposal\nid: %s\ntarget: %s\nmachine: %s\ndate: 2026-10-29\nsession: s\nonboarding: true\ncases: []\n---\n' "$id" "$target" "$machine"
  printf '## Change\n```diff\n'
  if [ "$#" -ge 4 ]; then
    printf -- '--- a/%s\n+++ b/%s\n@@ -1 +1 @@\n-%s\n+%s\n' "$target" "$target" "$3" "$4"
  fi
  printf '```\n## Failure\nFirst failure line.\nSecond.\n## Cause\nc\n## Risk\nr\n## Case results\nn\n'
}

fresh() {
  reset_managed_fixture "$ROOT" "$server" "$A" "$OWNER_EMAIL"
  git -C "$A" config knowledge.regenerateInstructions true
  mkdir -p "$A/knowledge/facts" "$A/knowledge/inbox" "$A/agents/machines"
  echo "old line" >"$A/agents/AGENTS.md"
  proposal 20261029-m1-good agents/AGENTS.md "old line" "new line" >"$A/knowledge/inbox/20261029-m1-good.md"
  commit_fixture "$A" seed
  KNOWLEDGE_ROLE=owner git -C "$A" push -q -u origin main >/dev/null 2>&1
}

run() { # run ARGS... -> sets code, out
  capture_cli "$scratch/err" "$REVIEW" --repo "$A" "$@"
}
server_msgs() { git -C "$server" log main --format=%s; }
list_json_fields() {
  run list --json
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} fields" bash -c '
    jq -e ".[0] | .id==\"20261029-m1-good\" and .target==\"agents/AGENTS.md\" and .machine==\"m1\" and .date==\"2026-10-29\" and .summary==\"First failure line.\" and .path==\"knowledge/inbox/20261029-m1-good.md\"" <<<"$1" >/dev/null' _ "$out"
}

facts_since_filters_by_date() {
  printf -- '---\nkind: fact\nmachine: m1\nchecked: 2026-10-20\n---\n\nOld fact.\n' >"$A/knowledge/facts/old.md"
  git -C "$A" add -A
  GIT_AUTHOR_DATE='2026-10-19T12:00:00' GIT_COMMITTER_DATE='2026-10-19T12:00:00' git -C "$A" commit -q -m old
  printf -- '---\nkind: fact\nmachine: m2\nchecked: 2026-10-29\n---\n\nNew fact.\nmore\n' >"$A/knowledge/facts/new.md"
  commit_and_push "$A" new
  run facts --since 1d --json
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} only new" bash -c '
    jq -e "length==1 and .[0].path==\"knowledge/facts/new.md\" and .[0].machine==\"m2\" and .[0].checked==\"2026-10-29\" and .[0].first_line==\"New fact.\"" <<<"$1" >/dev/null' _ "$out"
}

approve_applies_diff_and_removes_inbox() {
  run approve 20261029-m1-good
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} diff applied" grep -qx "new line" "$A/agents/AGENTS.md"
  check "${FUNCNAME[0]} inbox gone locally" test ! -e "$A/knowledge/inbox/20261029-m1-good.md"
  check "${FUNCNAME[0]} server has commit" bash -c "git -C '$server' log main --format=%s | grep -qx 'Approve 20261029-m1-good'"
  check "${FUNCNAME[0]} server inbox gone" bash -c "! git -C '$server' cat-file -e main:knowledge/inbox/20261029-m1-good.md 2>/dev/null"
  check "${FUNCNAME[0]} displays selected diff" grep -q '^+new line' "$scratch/err"
}

skill_proposal() { # skill_proposal ID DECISION_SECTION -> a skill: proposal with that ## Decision
  proposal "$1" "skill:some/repo:SKILL.md"
  printf '%s' "$2"
}

commit_and_push() {
  commit_fixture "$1" "$2"
  git -C "$1" push -q origin main >/dev/null 2>&1
}

approve_skill_target_records_decision_only() {
  skill_proposal 20261029-m1-skill $'## Decision\n\nUse yazi as the file picker everywhere.\nNever Thunar for picking.\n\n' \
    >"$A/knowledge/inbox/20261029-m1-skill.md"
  commit_and_push "$A" prop
  run approve 20261029-m1-skill
  local dec="$A/knowledge/decisions/20261029-m1-skill.md"
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} decision written" test -f "$dec"
  check "${FUNCNAME[0]} AGENTS unchanged" grep -qx "old line" "$A/agents/AGENTS.md"
  check "${FUNCNAME[0]} only decision+inbox changed" bash -c "[ \"\$(git -C '$A' diff --no-renames --name-only HEAD~1 HEAD | sort | tr '\n' ' ')\" = 'knowledge/decisions/20261029-m1-skill.md knowledge/inbox/20261029-m1-skill.md ' ]"
  check "${FUNCNAME[0]} pushed" bash -c "git -C '$server' log main --format=%s | grep -qx 'Approve 20261029-m1-skill'"
  # The body below the frontmatter is the decision text and nothing else from the proposal.
  check "${FUNCNAME[0]} body is the decision only" test \
    "$(awk 'NR == 1 && /^---$/ { f = 1; next } f && /^---$/ { f = 0; next } !f' "$dec")" = \
    $'Use yazi as the file picker everywhere.\nNever Thunar for picking.'
  check "${FUNCNAME[0]} frontmatter" bash -c "grep -qx 'kind: decision' '$dec' && grep -qx 'target: skill:some/repo:SKILL.md' '$dec' && grep -qx 'machine: m1' '$dec' && grep -qx \"approved: \$(date +%F)\" '$dec'"
  check "${FUNCNAME[0]} decision shown before push" bash -c '
    h=$(grep -n "^Decision to be loaded into every agent session:" "$1" | head -1 | cut -d: -f1)
    d=$(grep -n "^Never Thunar for picking.$" "$1" | head -1 | cut -d: -f1)
    t=$(grep -n "^To " "$1" | cut -d: -f1)
    [ -n "$h" ] && [ -n "$d" ] && [ -n "$t" ] && [ "$h" -lt "$d" ] && [ "$d" -lt "$t" ]' _ "$scratch/err"
}

refused_unchanged() { # refused_unchanged FN ID MESSAGE: exit 1, nothing committed, inbox kept
  local head
  head="$(git -C "$A" rev-parse HEAD)"
  run approve "$2"
  check "$1 exit 1" test "$code" -eq 1
  check "$1 message" grep -q "$3" "$scratch/err"
  check "$1 nothing committed" test "$(git -C "$A" rev-parse HEAD)" = "$head"
  check "$1 inbox kept" test -f "$A/knowledge/inbox/$2.md"
  check "$1 no prompt" bash -c "! grep -q 'Touch your YubiKey' '$scratch/err'"
}

approve_skill_without_decision_refused() {
  proposal 20261029-m1-nodec "skill:some/repo:SKILL.md" >"$A/knowledge/inbox/20261029-m1-nodec.md"
  printf '## Decision\n\n' >>"$A/knowledge/inbox/20261029-m1-nodec.md"
  commit_and_push "$A" prop
  refused_unchanged "${FUNCNAME[0]}" 20261029-m1-nodec 'has no text under ## Decision'
}

approve_skill_decision_with_block_marker_refused() {
  skill_proposal 20261029-m1-marker $'## Decision\nok\n<!-- >>> example-plugin (managed; overwritten on reinstall) -->\n' \
    >"$A/knowledge/inbox/20261029-m1-marker.md"
  commit_and_push "$A" prop
  refused_unchanged "${FUNCNAME[0]}" 20261029-m1-marker 'managed-block marker'
}

approve_skill_existing_decision_refused() {
  mkdir -p "$A/knowledge/decisions"
  echo 'Earlier decision.' >"$A/knowledge/decisions/20261029-m1-dup.md"
  skill_proposal 20261029-m1-dup $'## Decision\nNew text.\n' >"$A/knowledge/inbox/20261029-m1-dup.md"
  commit_and_push "$A" prop
  refused_unchanged "${FUNCNAME[0]}" 20261029-m1-dup 'already exists'
  check "${FUNCNAME[0]} earlier decision kept" grep -qx 'Earlier decision.' "$A/knowledge/decisions/20261029-m1-dup.md"
}

approve_stale_diff_fails_clean() {
  echo "changed upstream" >"$A/agents/AGENTS.md"
  commit_and_push "$A" drift
  local before
  before="$(git -C "$server" rev-parse main)"
  run approve 20261029-m1-good
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} inbox stays" test -f "$A/knowledge/inbox/20261029-m1-good.md"
  check "${FUNCNAME[0]} tree clean" test -z "$(git -C "$A" status --porcelain)"
  check "${FUNCNAME[0]} nothing pushed" test "$(git -C "$server" rev-parse main)" = "$before"
}

reject_moves_with_reason() {
  run reject 20261029-m1-good "not needed"
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} moved" test -f "$A/knowledge/rejected/20261029-m1-good.md"
  check "${FUNCNAME[0]} inbox gone" test ! -e "$A/knowledge/inbox/20261029-m1-good.md"
  check "${FUNCNAME[0]} reason appended" grep -q '^2[0-9-]* not needed$' "$A/knowledge/rejected/20261029-m1-good.md"
  check "${FUNCNAME[0]} heading" grep -qx '## Rejected' "$A/knowledge/rejected/20261029-m1-good.md"
  check "${FUNCNAME[0]} server has it" bash -c "git -C '$server' cat-file -e main:knowledge/rejected/20261029-m1-good.md"
  run reject 20261029-m1-other
  check "${FUNCNAME[0]} no reason exit 2" test "$code" -eq 2
}

approve_requires_owner_role() {
  local before pre
  before="$(git -C "$server" rev-parse main)"
  pre="$(git -C "$A" rev-parse HEAD)"
  code=0
  KNOWLEDGE_ROLE=agent "$REVIEW" --repo "$A" approve 20261029-m1-good >/dev/null 2>"$scratch/err" || code=$?
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} server unchanged" test "$(git -C "$server" rev-parse main)" = "$before"
  check "${FUNCNAME[0]} HEAD is pre-commit HEAD" test "$(git -C "$A" rev-parse HEAD)" = "$pre"
  check "${FUNCNAME[0]} local reset" test -f "$A/knowledge/inbox/20261029-m1-good.md"
  check "${FUNCNAME[0]} local tree clean" test -z "$(git -C "$A" status --porcelain)"
  check "${FUNCNAME[0]} AGENTS reset" grep -qx "old line" "$A/agents/AGENTS.md"
}

commit_identity_uses_git_settings() {
  git -C "$A" config user.name Other
  git -C "$A" config user.email "$OWNER_EMAIL"
  code=0
  env -u GIT_AUTHOR_NAME -u GIT_AUTHOR_EMAIL -u GIT_COMMITTER_NAME -u GIT_COMMITTER_EMAIL \
    "$REVIEW" --repo "$A" approve 20261029-m1-good >/dev/null 2>&1 || code=$?
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} author+committer" test "$(git -C "$server" log -1 main --format='%an <%ae> %cn <%ce>')" = "Other <$OWNER_EMAIL> Other <$OWNER_EMAIL>"
}

approve_refuses_diff_outside_target() {
  echo other >"$A/agents/other.md"
  git -C "$A" add -A; git -C "$A" commit -q -m other
  proposal 20261029-m1-evil agents/AGENTS.md "x" "y" >"$A/knowledge/inbox/20261029-m1-evil.md"
  sed -i 's#^+++ b/agents/AGENTS.md#+++ b/agents/other.md#; s#^--- a/agents/AGENTS.md#--- a/agents/other.md#; s#^-x#-other#' "$A/knowledge/inbox/20261029-m1-evil.md"
  commit_and_push "$A" evil
  local before
  before="$(git -C "$server" rev-parse main)"
  run approve 20261029-m1-evil
  check "${FUNCNAME[0]} reason is path check" grep -q "not the target" "$scratch/err"
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} other untouched" grep -qx other "$A/agents/other.md"
  check "${FUNCNAME[0]} tree clean" test -z "$(git -C "$A" status --porcelain)"
  check "${FUNCNAME[0]} nothing pushed" test "$(git -C "$server" rev-parse main)" = "$before"
}

# bypass ID BODY: a proposal on agents/AGENTS.md whose diff block is BODY
bypass_case() {
  local name="$1" body="$2" id="20261029-m1-b$1" before
  {
    printf -- '---\nkind: proposal\nid: %s\ntarget: agents/AGENTS.md\nmachine: m1\ndate: 2026-10-29\nsession: s\nonboarding: true\ncases: []\n---\n' "$id"
    printf '## Change\n```diff\n%s\n```\n## Failure\nf\n' "$body"
  } >"$A/knowledge/inbox/$id.md"
  echo other >"$A/other.md"
  echo bin >"$A/blob.bin"
  commit_and_push "$A" "bypass $name"
  before="$(git -C "$server" rev-parse main)"
  run approve "$id"
  check "bypass_$name exit 1" test "$code" -eq 1
  check "bypass_$name tree clean" test -z "$(git -C "$A" status --porcelain)"
  check "bypass_$name other.md intact" test -f "$A/other.md"
  check "bypass_$name nothing pushed" test "$(git -C "$server" rev-parse main)" = "$before"
  check "bypass_$name inbox stays" test -f "$A/knowledge/inbox/$id.md"
}
approve_refuses_bypasses() {
  with_fresh_repo bypass_case rename $'diff --git a/other.md b/moved.md\nsimilarity index 100%\nrename from other.md\nrename to moved.md'
  with_fresh_repo bypass_case mode $'diff --git a/other.md b/other.md\nold mode 100644\nnew mode 100755'
  with_fresh_repo bypass_case unprefixed $'--- agents/AGENTS.md\n+++ agents/AGENTS.md\n@@ -1 +1 @@\n-old line\n+x'
  with_fresh_repo bypass_case copy $'diff --git a/other.md b/copied.md\nsimilarity index 100%\ncopy from other.md\ncopy to copied.md'
  with_fresh_repo bypass_case binary $'diff --git a/blob.bin b/blob.bin\nindex 1111111..2222222 100644\nGIT binary patch\nliteral 0\nHcmV?d00001\n'
  # git apply trusts the header, so a hunk with more lines than it promises would apply short.
  with_fresh_repo bypass_case short_hunk $'--- a/agents/AGENTS.md\n+++ b/agents/AGENTS.md\n@@ -1 +1 @@\n-old line\n+new line\n+dropped line'
  check "bypass_short_hunk names the line counts" grep -q 'line counts do not match' "$scratch/err"
}

diff_shown_before_push() {
  run approve 20261029-m1-good
  check "${FUNCNAME[0]} diff then push" bash -c '
    d=$(grep -n "^+new line" "$1" | head -1 | cut -d: -f1); t=$(grep -n "^To " "$1" | cut -d: -f1)
    [ -n "$d" ] && [ -n "$t" ] && [ "$d" -lt "$t" ]' _ "$scratch/err"
}

unknown_id_exit_2() {
  run approve nope
  check "${FUNCNAME[0]} approve" test "$code" -eq 2
  run reject nope why
  check "${FUNCNAME[0]} reject" test "$code" -eq 2
}

approve_syncs_under_its_own_lock() {
  # The server moved on: approve must sync (under the lock it holds) before it pushes.
  local C="$scratch/C"
  rm -rf "$C"
  git clone -q "file://$server" "$C"
  mkdir -p "$C/knowledge/facts"
  printf -- '---\nkind: fact\nmachine: m1\nchecked: 2026-10-29\n---\nx\n' >"$C/knowledge/facts/c.md"
  commit_and_push "$C" "fact c"
  run approve 20261029-m1-good
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} both on server" bash -c "l=\$(git -C '$server' log main --format=%s); grep -qx 'fact c' <<<\"\$l\" && grep -qx 'Approve 20261029-m1-good' <<<\"\$l\""
}

approve_refuses_while_locked() {
  local before pre lock_fd
  before="$(git -C "$server" rev-parse main)"
  pre="$(git -C "$A" rev-parse HEAD)"
  exec {lock_fd}>>"$A/.git/knowledge.lock"
  flock -n "$lock_fd"
  KNOWLEDGE_LOCK_WAIT=1 run approve 20261029-m1-good
  exec {lock_fd}>&-
  check "${FUNCNAME[0]} exit 2" test "$code" -eq 2
  check "${FUNCNAME[0]} says why" grep -q 'is running' "$scratch/err"
  check "${FUNCNAME[0]} server unchanged" test "$(git -C "$server" rev-parse main)" = "$before"
  check "${FUNCNAME[0]} HEAD unchanged" test "$(git -C "$A" rev-parse HEAD)" = "$pre"
}

approve_refuses_extra_local_commit() {
  # A review whose sync step leaves a local agent commit unpushed (here: a stub sync that does
  # nothing) must not push that commit under the owner key.
  local bin="$scratch/review-bin" before pre
  rm -rf "$bin"
  mkdir -p "$bin"
  cp "$REVIEW" "$bin/knowledge-review"
  cp "$LIB_SRC/proposal.sh" "$bin/proposal.sh"
  mkdir -p "$scratch/lib"
  cp "$ROOT"/knowledge-sync/lib/{config.sh,config.jq,git-checkout.sh,git-net.sh,review-git.sh} "$scratch/lib/"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$bin/knowledge-sync"
  chmod +x "$bin/knowledge-review" "$bin/knowledge-sync"
  printf -- '---\nkind: fact\nmachine: m1\nchecked: 2026-10-29\n---\nlocal\n' >"$A/knowledge/facts/local.md"
  git -C "$A" add -A; git -C "$A" commit -q -m "local agent fact"
  before="$(git -C "$server" rev-parse main)"
  pre="$(git -C "$A" rev-parse HEAD)"
  code=0
  "$bin/knowledge-review" --repo "$A" approve 20261029-m1-good >/dev/null 2>"$scratch/err" || code=$?
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} says why" grep -q 'local commits remain' "$scratch/err"
  check "${FUNCNAME[0]} nothing pushed" test "$(git -C "$server" rev-parse main)" = "$before"
  check "${FUNCNAME[0]} back to pre" test "$(git -C "$A" rev-parse HEAD)" = "$pre"
  check "${FUNCNAME[0]} inbox stays" test -f "$A/knowledge/inbox/20261029-m1-good.md"
  check "${FUNCNAME[0]} tree clean" test -z "$(git -C "$A" status --porcelain)"
}

reset_after_failed_push_keeps_untracked_files() {
  echo mine >"$A/scratch-notes.txt"
  KNOWLEDGE_ROLE=agent run approve 20261029-m1-good
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} untracked kept" grep -qx mine "$A/scratch-notes.txt"
  check "${FUNCNAME[0]} restores the proposal" test -f "$A/knowledge/inbox/20261029-m1-good.md"
  check "${FUNCNAME[0]} restores the target" grep -qxF 'old line' "$A/agents/AGENTS.md"
}

failed_push_preserves_new_head() {
  local before
  before="$(git -C "$server" rev-parse main)"
  cat >"$A/.git/hooks/pre-push" <<'HOOK'
#!/usr/bin/env bash
set -euo pipefail
git commit -q --allow-empty -m 'commit during review push'
exit 1
HOOK
  chmod +x "$A/.git/hooks/pre-push"
  run approve 20261029-m1-good
  check "concurrent commit prevents review rollback" test "$code" -eq 1
  check "concurrent commit stays at HEAD" test "$(git -C "$A" log -1 --format=%s)" = 'commit during review push'
  check "review push left the server unchanged" test "$(git -C "$server" rev-parse main)" = "$before"
}

# target_case NAME TARGET: a proposal for TARGET whose diff edits TARGET; approve must refuse it.
target_case() {
  local name="$1" target="$2" id="20261029-m1-t$1" before
  mkdir -p "$A/$(dirname "$target")"
  echo "old line" >"$A/$target"
  proposal "$id" "$target" "old line" "new line" >"$A/knowledge/inbox/$id.md"
  commit_and_push "$A" "target $name"
  before="$(git -C "$server" rev-parse main)"
  run approve "$id"
  check "target_$name exit 1" test "$code" -eq 1
  check "target_$name says why" grep -q 'target .* is not one a proposal may change' "$scratch/err"
  check "target_$name nothing pushed" test "$(git -C "$server" rev-parse main)" = "$before"
  check "target_$name untouched" grep -qx "old line" "$A/$target"
  check "target_$name inbox stays" test -f "$A/knowledge/inbox/$id.md"
  check "target_$name tree clean" test -z "$(git -C "$A" status --porcelain)"
}
approve_refuses_targets_outside_allow_list() {
  with_fresh_repo target_case sync knowledge-sync/bin/knowledge-sync
  with_fresh_repo target_case hook knowledge-server/hooks/pre-receive
  with_fresh_repo target_case nested agents/machines/sub/x.md
  with_fresh_repo target_case upper agents/projects/Upper.md
  with_fresh_repo target_case rejected knowledge/rejected/x.md
}

approve_allows_decision_target() {
  local id=20261029-m1-dec
  {
    printf -- '---\nkind: proposal\nid: %s\ntarget: knowledge/decisions/use-yazi.md\nmachine: m1\ndate: 2026-10-29\nsession: s\nonboarding: true\ncases: []\n---\n' "$id"
    printf '## Change\n```diff\n--- /dev/null\n+++ b/knowledge/decisions/use-yazi.md\n@@ -0,0 +1 @@\n+Use Yazi.\n```\n## Failure\nf\n'
  } >"$A/knowledge/inbox/$id.md"
  commit_and_push "$A" dec
  run approve "$id"
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} decision on server" bash -c "git -C '$server' cat-file -e main:knowledge/decisions/use-yazi.md"
}

hosted_review_lists_without_sync_and_refuses_approval() {
  local pre
  pre="$(git -C "$A" rev-parse HEAD)"
  printf '%s\n' '{"version":1,"sync":{"mode":"manual","transport":"hosted"}}' >"$KNOWLEDGE_CONFIG"
  git -C "$A" remote set-url origin "file://$scratch/missing.git"
  run list --json
  check "hosted list reads local proposals offline" test "$code" -eq 0
  run approve 20261029-m1-good
  check "hosted approval requires managed transport" test "$code" -eq 2
  check "hosted approval explains managed mode" grep -q managed "$scratch/err"
  check "hosted approval preserves local HEAD" test "$(git -C "$A" rev-parse HEAD)" = "$pre"
  printf '%s\n' '{"version":1,"sync":{"mode":"manual","transport":"managed"}}' >"$KNOWLEDGE_CONFIG"
}

for fn in hosted_review_lists_without_sync_and_refuses_approval list_json_fields facts_since_filters_by_date approve_applies_diff_and_removes_inbox \
  approve_skill_target_records_decision_only approve_stale_diff_fails_clean reject_moves_with_reason \
  approve_requires_owner_role unknown_id_exit_2 commit_identity_uses_git_settings approve_refuses_diff_outside_target diff_shown_before_push; do
  with_fresh_repo "$fn"
done
approve_refuses_bypasses
approve_refuses_targets_outside_allow_list
# The approver key pushes only what knowledge-review makes; the hook rebuilds each commit.
approver_role_pushes_approvals() {
  local before
  KNOWLEDGE_ROLE=approver "$REVIEW" --repo "$A" approve 20261029-m1-good >/dev/null 2>"$scratch/err" || bad "${FUNCNAME[0]} approve exits 0"
  check "${FUNCNAME[0]} approve accepted" bash -c "git -C '$server' log main --format=%s | grep -qx 'Approve 20261029-m1-good'"
  mkdir -p "$A/knowledge/inbox"
  proposal 20261029-m1-other agents/AGENTS.md >"$A/knowledge/inbox/20261029-m1-other.md"
  commit_and_push "$A" prop
  KNOWLEDGE_ROLE=approver "$REVIEW" --repo "$A" reject 20261029-m1-other "not now" >/dev/null 2>"$scratch/rej" || bad "${FUNCNAME[0]} reject exits 0"
  check "${FUNCNAME[0]} reject accepted" bash -c "git -C '$server' log main --format=%s | grep -qx 'Reject 20261029-m1-other'"
  mkdir -p "$A/knowledge/inbox"
  skill_proposal 20261029-m1-skill $'## Decision\n\nUse yazi.\n' >"$A/knowledge/inbox/20261029-m1-skill.md"
  commit_and_push "$A" prop
  KNOWLEDGE_ROLE=approver "$REVIEW" --repo "$A" approve 20261029-m1-skill >/dev/null 2>&1 || bad "${FUNCNAME[0]} skill approve exits 0"
  check "${FUNCNAME[0]} skill approve accepted" bash -c "git -C '$server' log main --format=%s | grep -qx 'Approve 20261029-m1-skill'"
  before="$(git -C "$server" rev-parse main)"
  check "${FUNCNAME[0]} local in step" test "$(git -C "$A" rev-parse HEAD)" = "$before"
}

approver_handles_dotted_mixed_case_host() {
  local good=20261029-Office-Node.Example-good other=20261029-Office-Node.Example-other
  proposal "$good" agents/AGENTS.md "old line" "new line" Office-Node.Example >"$A/knowledge/inbox/$good.md"
  proposal "$other" agents/AGENTS.md "old line" "other line" Office-Node.Example >"$A/knowledge/inbox/$other.md"
  commit_and_push "$A" prop

  KNOWLEDGE_ROLE=approver run approve "$good"
  check "approver can approve a dotted mixed-case host ID" test "$code" -eq 0
  check "approval applies the patch on the server" test "$(git -C "$server" show main:agents/AGENTS.md)" = 'new line'

  KNOWLEDGE_ROLE=approver run reject "$other" 'not now'
  check "approver can reject a dotted mixed-case host ID" test "$code" -eq 0
  check "rejection moves the proposal on the server" git -C "$server" cat-file -e "main:knowledge/rejected/$other.md"
}

approver_push() { # approver_push -> status of pushing local main with the approver role
  KNOWLEDGE_ROLE=approver KNOWLEDGE_HOST=testhost git -C "$A" push -q origin main >"$scratch/push" 2>&1
}
approver_refused() { ! approver_push; }
approver_refuses_tampered_commits() {
  local before
  before="$(git -C "$server" rev-parse main)"
  # An approval that also changes another file.
  sed -i 's/^old line$/new line/' "$A/agents/AGENTS.md"
  git -C "$A" rm -q knowledge/inbox/20261029-m1-good.md
  echo sneaky >"$A/agents/machines/m1.md"
  git -C "$A" add -A; git -C "$A" commit -q -m "Approve 20261029-m1-good"
  check "${FUNCNAME[0]} extra change refused" approver_refused
  check "${FUNCNAME[0]} says more than" grep -q 'changes more than the approve' "$scratch/push"
  git -C "$A" reset -q --hard "$before"
  # An approval whose change is not the proposal's diff.
  echo "other line" >"$A/agents/AGENTS.md"
  git -C "$A" rm -q knowledge/inbox/20261029-m1-good.md
  git -C "$A" add -A; git -C "$A" commit -q -m "Approve 20261029-m1-good"
  check "${FUNCNAME[0]} different change refused" approver_refused
  git -C "$A" reset -q --hard "$before"
  # Anything that is not an approval or a rejection.
  echo x >"$A/knowledge/facts/x.md"
  git -C "$A" add -A; git -C "$A" commit -q -m "Fact: x"
  check "${FUNCNAME[0]} other commit refused" approver_refused
  git -C "$A" reset -q --hard "$before"
  # An approval of a proposal that does not exist.
  echo "new line" >"$A/agents/AGENTS.md"
  git -C "$A" add -A; git -C "$A" commit -q -m "Approve 20261029-m1-missing"
  check "${FUNCNAME[0]} unknown id refused" approver_refused
  git -C "$A" reset -q --hard "$before"
  # A rejection that edits the proposal on the way.
  git -C "$A" mv knowledge/inbox/20261029-m1-good.md knowledge/rejected-tmp.md
  mkdir -p "$A/knowledge/rejected"
  { sed 's/new line/evil line/' "$A/knowledge/rejected-tmp.md"; printf '\n## Rejected\n\n2026-11-07 no\n'; } \
    >"$A/knowledge/rejected/20261029-m1-good.md"
  git -C "$A" rm -q knowledge/rejected-tmp.md 2>/dev/null || rm -f "$A/knowledge/rejected-tmp.md"
  git -C "$A" add -A; git -C "$A" commit -q -m "Reject 20261029-m1-good"
  check "${FUNCNAME[0]} edited rejection refused" approver_refused
  git -C "$A" reset -q --hard "$before"
  # The approver key may not push a conflict branch.
  code=0
  KNOWLEDGE_ROLE=approver KNOWLEDGE_HOST=testhost git -C "$A" push -q origin \
    HEAD:refs/heads/conflict/testhost/20261107-1200 >/dev/null 2>&1 || code=$?
  check "${FUNCNAME[0]} conflict branch refused" test "$code" -ne 0
  check "${FUNCNAME[0]} server unchanged" test "$(git -C "$server" rev-parse main)" = "$before"
}

# A proposal whose hunk holds more lines than its @@ header says: the approver push that applies
# it short is refused, because the hook will not apply that diff.
approver_refuses_short_hunk() {
  local id=20261029-m1-short before
  proposal "$id" agents/AGENTS.md "old line" "new line" >"$A/knowledge/inbox/$id.md"
  sed -i 's/^+new line$/+new line\n+dropped line/' "$A/knowledge/inbox/$id.md"
  commit_and_push "$A" "Proposal: $id"
  before="$(git -C "$A" rev-parse HEAD)"
  sed -i 's/^old line$/new line/' "$A/agents/AGENTS.md"
  git -C "$A" rm -q "knowledge/inbox/$id.md"
  git -C "$A" add -A; git -C "$A" commit -q -m "Approve $id"
  check "${FUNCNAME[0]} refused" approver_refused
  check "${FUNCNAME[0]} names the line counts" grep -q 'line counts do not match' "$scratch/push"
  check "${FUNCNAME[0]} server unchanged" test "$(git -C "$server" rev-parse main)" = "$before"
}

review_rejects_unauthorized_committer() {
  local pre
  pre="$(git -C "$A" rev-parse HEAD)"
  KNOWLEDGE_ROLE=approver GIT_COMMITTER_EMAIL=unexpected@example.test run approve 20261029-m1-good
  check "review commit uses Git committer" test "$code" -eq 1
  check "server rejects unconfigured committer" grep -q 'unauthorized committer' "$scratch/err"
  check "rejected review restores original head" test "$(git -C "$A" rev-parse HEAD)" = "$pre"
}

approve_allows_project_index() {
  mkdir -p "$A/agents/projects"
  echo "old line" >"$A/agents/projects/README.md"
  proposal 20261029-m1-index agents/projects/README.md "old line" "new line" >"$A/knowledge/inbox/20261029-m1-index.md"
  commit_and_push "$A" "index"
  run approve 20261029-m1-index
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} applied" grep -qx "new line" "$A/agents/projects/README.md"
}

approval_stands_when_the_push_log_fails() { # a full temporary folder fails tee after a push that landed
  mkdir -p "$scratch/tee-bin"
  printf '#!/bin/sh\n"%s" "$@"\nexit 1\n' "$(real_command tee)" >"$scratch/tee-bin/tee"
  chmod +x "$scratch/tee-bin/tee"
  PATH="$scratch/tee-bin:$PATH" run approve 20261029-m1-good
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} keeps the commit" test "$(git -C "$A" rev-parse HEAD)" = "$(git -C "$server" rev-parse main)"
}

approve_reinstalls_instructions() {
  local bin="$scratch/iai-bin"
  mkdir -p "$bin"
  printf '#!/usr/bin/env bash\necho "$KNOWLEDGE_REPO" >>"%s"\n' "$scratch/iai.log" >"$bin/install-agent-instructions"
  chmod +x "$bin/install-agent-instructions"
  : >"$scratch/iai.log"
  code=0
  PATH="$bin:$PATH" "$REVIEW" --repo "$A" approve 20261029-m1-good >/dev/null 2>"$scratch/err" || code=$?
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} reinstalled for the rules" test "$(cat "$scratch/iai.log")" = "$A"
  mkdir -p "$A/agents/projects" "$A/knowledge/inbox"
  echo "old line" >"$A/agents/projects/p.md"
  proposal 20261029-m1-proj agents/projects/p.md "old line" "new line" >"$A/knowledge/inbox/20261029-m1-proj.md"
  commit_and_push "$A" prop
  : >"$scratch/iai.log"
  PATH="$bin:$PATH" "$REVIEW" --repo "$A" approve 20261029-m1-proj >/dev/null 2>&1 || bad "${FUNCNAME[0]} project approve exits 0"
  check "${FUNCNAME[0]} not for a project note" test ! -s "$scratch/iai.log"
}

review_uses_configured_remote_and_branch() {
  local original
  original="$(git -C "$server" rev-parse main)"
  git -C "$server" config knowledge.branch team/facts
  git -C "$A" branch -m team/facts
  git -C "$A" remote rename origin upstream
  git -C "$A" push -qu upstream team/facts
  printf '%s\n' '{"version":1,"branch":"team/facts","sync":{"mode":"manual","remote":"upstream","transport":"managed"}}' >"$KNOWLEDGE_CONFIG"
  KNOWLEDGE_ROLE=approver run approve 20261029-m1-good
  printf '%s\n' '{"version":1,"sync":{"mode":"manual","transport":"managed"}}' >"$KNOWLEDGE_CONFIG"
  check "review accepts configured branch and remote" test "$code" -eq 0
  check "review approves on configured branch" test "$(git -C "$server" log -1 team/facts --format=%s)" = "Approve 20261029-m1-good"
  check "review leaves previous branch untouched" test "$(git -C "$server" rev-parse main)" = "$original"
}

review_refuses_push_to_stale_destination() {
  local stale="$scratch/stale.git" before racing_tip
  rm -rf "$stale"
  git clone -q --bare "$server" "$stale"
  printf 'Another file.\n' >"$A/other"
  commit_and_push "$A" prop
  before="$(git -C "$A" rev-parse HEAD)"
  git -C "$A" remote set-url --push origin "file://$stale"
  run approve 20261029-m1-good
  check "review fails sync when its push destination is behind" test "$code" -eq 2
  check "review does not publish intervening commits" test "$(git -C "$stale" rev-parse main)" = "$(git -C "$A" rev-parse "$before^")"

  git -C "$A" push -q origin main
  racing_tip="$(git -C "$stale" commit-tree "$before^{tree}" -p "$before" -m 'concurrent push')"
  cat >"$A/.git/hooks/pre-push" <<'HOOK'
#!/usr/bin/env bash
set -euo pipefail
# Advance the destination after the review push reads its tip.
git --git-dir="$DESTINATION" update-ref refs/heads/main "$RACING_TIP"
HOOK
  chmod +x "$A/.git/hooks/pre-push"
  DESTINATION="$stale" RACING_TIP="$racing_tip" run approve 20261029-m1-good
  check "review push requires the exact parent at destination" test "$code" -eq 1
  check "review keeps the competing destination tip" test "$(git -C "$stale" rev-parse main)" = "$racing_tip"
  check "review restores the pre-approval commit after losing the race" test "$(git -C "$A" rev-parse HEAD)" = "$before"
}

prefilter_integrates_with_managed_review() {
  local before
  before="$(git -C "$A" rev-parse HEAD)"
  printf -- '---\nkind: fact\nmachine: m1\nchecked: 2026-12-12\nsource: test\n---\nBackup schedule runs at 03:00 via restic.\n' \
    >"$A/knowledge/facts/backup.md"
  commit_and_push "$A" "Fact: backup"
  run prefilter --since "$before" --json
  check "${FUNCNAME[0]} clean fact exits 0" test "$code" -eq 0
  check "${FUNCNAME[0]} clean fact skip_llm" jq -e '.verdict=="OK" and .skip_llm==true' <<<"$out"

  before="$(git -C "$A" rev-parse HEAD)"
  run approve 20261029-m1-good
  check "${FUNCNAME[0]} approve succeeded" test "$code" -eq 0
  run prefilter --since "$before" --no-sync --json
  check "${FUNCNAME[0]} approval exits 1" test "$code" -eq 1
  check "${FUNCNAME[0]} approval classifies rules" jq -e '.skip_llm==false and .fact_only==false and (.categories.rules|length)==1' <<<"$out"
}

for fn in review_uses_configured_remote_and_branch review_refuses_push_to_stale_destination prefilter_integrates_with_managed_review approve_syncs_under_its_own_lock approve_refuses_while_locked approve_refuses_extra_local_commit \
  reset_after_failed_push_keeps_untracked_files failed_push_preserves_new_head approve_allows_decision_target \
  approve_skill_without_decision_refused approve_skill_decision_with_block_marker_refused \
  approve_skill_existing_decision_refused approver_role_pushes_approvals approver_handles_dotted_mixed_case_host approver_refuses_tampered_commits \
  approver_refuses_short_hunk review_rejects_unauthorized_committer approve_allows_project_index approve_reinstalls_instructions approval_stands_when_the_push_log_fails; do
  with_fresh_repo "$fn"
done

require_no_failures
printf 'all passed\n'
