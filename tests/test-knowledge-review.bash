#!/usr/bin/env bash
# shellcheck disable=SC2016
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REVIEW="$ROOT/knowledge-sync/bin/knowledge-review"
HOOK_SRC="$ROOT/knowledge-server/hooks/pre-receive"
LIB_SRC="$ROOT/knowledge-server/lib"

failures=0
ok() { printf 'ok   - %s\n' "$1"; }
bad() { printf 'FAIL - %s\n' "$1"; failures=$((failures + 1)); }
check() {
  local description="$1"
  shift
  if "$@"; then ok "$description"; else bad "$description"; fi
}

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

export HOME="$scratch/home"
mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_TERMINAL_PROMPT=0
# No background gc or maintenance: a detached gc or maintenance run in a scratch repo races the
# rm -rf that resets the next test ("Directory not empty"). This covers client repos; git drops
# these variables for the server side of a local push, so server repos set receive.autogc=false.
export GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=gc.auto GIT_CONFIG_VALUE_0=0 \
  GIT_CONFIG_KEY_1=maintenance.auto GIT_CONFIG_VALUE_1=false
OWNER_EMAIL='7564298+ntwest@users.noreply.github.com'
export GIT_AUTHOR_NAME=ntwest GIT_AUTHOR_EMAIL="$OWNER_EMAIL"
export GIT_COMMITTER_NAME=ntwest GIT_COMMITTER_EMAIL="$OWNER_EMAIL"
export KNOWLEDGE_ROLE=owner KNOWLEDGE_HOST=testhost KNOWLEDGE_HOSTNAME=testhost
unset ROLLOUT_DIR KNOWLEDGE_REPO

server="$scratch/server.git"
A="$scratch/A"
code=0
out=""

proposal() { # proposal ID TARGET [DIFF_OLD DIFF_NEW]
  local id="$1" target="$2"
  printf -- '---\nkind: proposal\nid: %s\ntarget: %s\nmachine: m1\ndate: 2026-10-29\nsession: s\nonboarding: true\ncases: []\n---\n' "$id" "$target"
  printf '## Change\n```diff\n'
  if [ "$#" -ge 4 ]; then
    printf -- '--- a/%s\n+++ b/%s\n@@ -1 +1 @@\n-%s\n+%s\n' "$target" "$target" "$3" "$4"
  fi
  printf '```\n## Failure\nFirst failure line.\nSecond.\n## Cause\nc\n## Risk\nr\n## Case results\nn\n'
}

fresh() {
  rm -rf "$server" "$A"
  git init -q --bare -b main "$server"
  git -C "$server" config receive.autogc false
  mkdir -p "$server/hooks"
  cp "$HOOK_SRC" "$server/hooks/pre-receive"
  cp "$LIB_SRC"/*.sh "$server/hooks/"
  chmod +x "$server/hooks/pre-receive"
  git init -q -b main "$A"
  git -C "$A" remote add origin "file://$server"
  mkdir -p "$A/knowledge/facts" "$A/knowledge/inbox" "$A/agents/machines"
  echo "old line" >"$A/agents/AGENTS.md"
  proposal 20261029-m1-good agents/AGENTS.md "old line" "new line" >"$A/knowledge/inbox/20261029-m1-good.md"
  git -C "$A" add -A
  git -C "$A" commit -q -m seed
  KNOWLEDGE_ROLE=owner git -C "$A" push -q -u origin main >/dev/null 2>&1
}

run() { # run ARGS... -> sets code, out
  code=0
  out="$("$REVIEW" --repo "$A" "$@" 2>"$scratch/err")" || code=$?
}
server_msgs() { git -C "$server" log main --format=%s; }
t() { fresh; "$1"; }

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
  git -C "$A" add -A
  git -C "$A" commit -q -m new
  git -C "$A" push -q origin main >/dev/null 2>&1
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
  check "${FUNCNAME[0]} yubikey prompt" grep -q 'Touch your YubiKey to approve 20261029-m1-good' "$scratch/err"
}

approve_skill_target_records_decision_only() {
  proposal 20261029-m1-skill "skill:some/repo:SKILL.md" >"$A/knowledge/inbox/20261029-m1-skill.md"
  git -C "$A" add -A; git -C "$A" commit -q -m skillprop
  git -C "$A" push -q origin main >/dev/null 2>&1
  run approve 20261029-m1-skill
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} decision written" test -f "$A/knowledge/decisions/20261029-m1-skill.md"
  check "${FUNCNAME[0]} AGENTS unchanged" grep -qx "old line" "$A/agents/AGENTS.md"
  check "${FUNCNAME[0]} only decision+inbox changed" bash -c "[ \"\$(git -C '$A' diff --no-renames --name-only HEAD~1 HEAD | sort | tr '\n' ' ')\" = 'knowledge/decisions/20261029-m1-skill.md knowledge/inbox/20261029-m1-skill.md ' ]"
  check "${FUNCNAME[0]} pushed" bash -c "git -C '$server' log main --format=%s | grep -qx 'Approve 20261029-m1-skill'"
}

approve_stale_diff_fails_clean() {
  echo "changed upstream" >"$A/agents/AGENTS.md"
  git -C "$A" add -A; git -C "$A" commit -q -m drift
  git -C "$A" push -q origin main >/dev/null 2>&1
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

commit_identity_is_ntwest() {
  git -C "$A" config user.name Other
  git -C "$A" config user.email other@example.com
  code=0
  env -u GIT_AUTHOR_NAME -u GIT_AUTHOR_EMAIL -u GIT_COMMITTER_NAME -u GIT_COMMITTER_EMAIL \
    "$REVIEW" --repo "$A" approve 20261029-m1-good >/dev/null 2>&1 || code=$?
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} author+committer" test "$(git -C "$server" log -1 main --format='%an <%ae> %cn <%ce>')" = "ntwest <$OWNER_EMAIL> ntwest <$OWNER_EMAIL>"
}

approve_refuses_diff_outside_target() {
  echo other >"$A/agents/other.md"
  git -C "$A" add -A; git -C "$A" commit -q -m other
  proposal 20261029-m1-evil agents/AGENTS.md "x" "y" >"$A/knowledge/inbox/20261029-m1-evil.md"
  sed -i 's#^+++ b/agents/AGENTS.md#+++ b/agents/other.md#; s#^--- a/agents/AGENTS.md#--- a/agents/other.md#; s#^-x#-other#' "$A/knowledge/inbox/20261029-m1-evil.md"
  git -C "$A" add -A; git -C "$A" commit -q -m evil
  git -C "$A" push -q origin main >/dev/null 2>&1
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
  git -C "$A" add -A; git -C "$A" commit -q -m "bypass $name"
  git -C "$A" push -q origin main >/dev/null 2>&1
  before="$(git -C "$server" rev-parse main)"
  run approve "$id"
  check "bypass_$name exit 1" test "$code" -eq 1
  check "bypass_$name tree clean" test -z "$(git -C "$A" status --porcelain)"
  check "bypass_$name other.md intact" test -f "$A/other.md"
  check "bypass_$name nothing pushed" test "$(git -C "$server" rev-parse main)" = "$before"
  check "bypass_$name inbox stays" test -f "$A/knowledge/inbox/$id.md"
}
approve_refuses_bypasses() {
  fresh
  bypass_case rename $'diff --git a/other.md b/moved.md\nsimilarity index 100%\nrename from other.md\nrename to moved.md'
  fresh
  bypass_case mode $'diff --git a/other.md b/other.md\nold mode 100644\nnew mode 100755'
  fresh
  bypass_case unprefixed $'--- agents/AGENTS.md\n+++ agents/AGENTS.md\n@@ -1 +1 @@\n-old line\n+x'
  fresh
  bypass_case copy $'diff --git a/other.md b/copied.md\nsimilarity index 100%\ncopy from other.md\ncopy to copied.md'
  fresh
  bypass_case binary $'diff --git a/blob.bin b/blob.bin\nindex 1111111..2222222 100644\nGIT binary patch\nliteral 0\nHcmV?d00001\n'
}

diff_shown_before_touch_prompt() {
  run approve 20261029-m1-good
  check "${FUNCNAME[0]} diff then prompt" bash -c '
    d=$(grep -n "^+new line" "$1" | head -1 | cut -d: -f1); t=$(grep -n "Touch your YubiKey" "$1" | cut -d: -f1)
    [ -n "$d" ] && [ -n "$t" ] && [ "$d" -lt "$t" ]' _ "$scratch/err"
}

unknown_id_exit_2() {
  run approve nope
  check "${FUNCNAME[0]} approve" test "$code" -eq 2
  run reject nope why
  check "${FUNCNAME[0]} reject" test "$code" -eq 2
}

for fn in list_json_fields facts_since_filters_by_date approve_applies_diff_and_removes_inbox \
  approve_skill_target_records_decision_only approve_stale_diff_fails_clean reject_moves_with_reason \
  approve_requires_owner_role unknown_id_exit_2 commit_identity_is_ntwest approve_refuses_diff_outside_target diff_shown_before_touch_prompt; do
  t "$fn"
done
approve_refuses_bypasses

if [ "$failures" -ne 0 ]; then
  printf '%d failure(s)\n' "$failures"
  exit 1
fi
printf 'all passed\n'
