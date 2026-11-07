#!/usr/bin/env bash
# shellcheck disable=SC2016 # literal backticks and $1 in expected text
# Behaviour tests for knowledge-sync/bin/knowledge-remember. Each push goes through the real pre-receive hook
# as the agent role, so a file knowledge-remember writes is one the server accepts.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REMEMBER="$ROOT/knowledge-sync/bin/knowledge-remember"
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
export GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=gc.auto GIT_CONFIG_VALUE_0=0 \
  GIT_CONFIG_KEY_1=maintenance.auto GIT_CONFIG_VALUE_1=false
OWNER_EMAIL='7564298+ntwest@users.noreply.github.com'
export GIT_AUTHOR_NAME=ntwest GIT_AUTHOR_EMAIL="$OWNER_EMAIL"
export GIT_COMMITTER_NAME=ntwest GIT_COMMITTER_EMAIL="$OWNER_EMAIL"
export KNOWLEDGE_HOSTNAME=testhost KNOWLEDGE_HOST=testhost KNOWLEDGE_WRITER=agent:claude
unset KNOWLEDGE_REPO VAULT_WRITER
# No test reaches the real semantic service; semantic_merges_results uses a fake curl.
export KNOWLEDGE_SEMANTIC_URL=''

server="$scratch/server.git"
A="$scratch/A"
code=0
out=""
today="$(date +%F)"
stamp="$(date +%Y%m%d)"

fresh() {
  rm -rf "$server" "$A"
  git init -q --bare -b main "$server"
  git -C "$server" config receive.autogc false
  cp "$HOOK_SRC" "$server/hooks/pre-receive"
  cp "$LIB_SRC"/*.sh "$server/hooks/"
  chmod +x "$server/hooks/pre-receive"
  git init -q -b main "$A"
  git -C "$A" remote add origin "file://$server"
  mkdir -p "$A/knowledge/facts" "$A/knowledge/inbox" "$A/agents/cases"
  printf -- '---\nkind: fact\nmachine: m1\nchecked: 2026-01-01\n---\nOld fact text.\n' >"$A/knowledge/facts/old-fact.md"
  printf 'case\n' >"$A/agents/cases/a-case.md"
  echo rules >"$A/agents/AGENTS.md"
  git -C "$A" add -A
  git -C "$A" commit -q -m seed
  KNOWLEDGE_ROLE=owner git -C "$A" push -q -u origin main >/dev/null 2>&1
}

run() { # run ARGS... (stdin passes through) -> sets code, out
  code=0
  out="$("$REMEMBER" --repo "$A" "$@" 2>"$scratch/err")" || code=$?
}
agent_push() { KNOWLEDGE_ROLE=agent git -C "$A" push -q origin main >/dev/null 2>&1; }
clean() { [ -z "$(git -C "$A" status --porcelain)" ]; }
commits() { git -C "$A" rev-list --count HEAD; }
fm() { awk -v k="$2" 'NR>1 && $0=="---"{exit} index($0, k": ")==1{print substr($0, length(k)+3)}' "$1"; }
t() { fresh; "$1"; }

proposal_body() {
  printf '## Change\n```diff\n--- a/agents/AGENTS.md\n+++ b/agents/AGENTS.md\n@@ -1 +1 @@\n-rules\n+better rules\n```\n'
  printf '## Failure\nf\n## Cause\nc\n## Risk\nr\n## Case results\nn\n'
}

fact_new_is_written_committed_and_accepted() {
  run fact new-tool --source 'pacman -Q tool' --no-sync <<<"Tool 1.2 is installed."
  local f="$A/knowledge/facts/new-tool.md"
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} prints path" test "$out" = knowledge/facts/new-tool.md
  check "${FUNCNAME[0]} machine" test "$(fm "$f" machine)" = testhost
  check "${FUNCNAME[0]} checked today" test "$(fm "$f" checked)" = "$today"
  check "${FUNCNAME[0]} writer" test "$(fm "$f" writer)" = agent:claude
  check "${FUNCNAME[0]} source" test "$(fm "$f" source)" = 'pacman -Q tool'
  check "${FUNCNAME[0]} body" grep -qx 'Tool 1.2 is installed.' "$f"
  check "${FUNCNAME[0]} mode 0644" test "$(stat -c %a "$f")" = 644
  check "${FUNCNAME[0]} committed" clean
  check "${FUNCNAME[0]} message" test "$(git -C "$A" log -1 --format=%s)" = 'Fact: Tool 1.2 is installed.'
  check "${FUNCNAME[0]} server accepts" agent_push
}

fact_existing_needs_update() {
  run fact old-fact --no-sync <<<"New text."
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} says exists" grep -q 'Old fact text' "$scratch/err"
  check "${FUNCNAME[0]} unchanged" grep -qx 'Old fact text.' "$A/knowledge/facts/old-fact.md"
  check "${FUNCNAME[0]} no commit" test "$(commits)" -eq 1
}

fact_update_replaces_and_redates() {
  run fact old-fact --update --machine m2 --no-sync <<<"New text."
  local f="$A/knowledge/facts/old-fact.md"
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} body" grep -qx 'New text.' "$f"
  check "${FUNCNAME[0]} old body gone" bash -c '! grep -q "Old fact" "$1"' _ "$f"
  check "${FUNCNAME[0]} redated" test "$(fm "$f" checked)" = "$today"
  check "${FUNCNAME[0]} machine" test "$(fm "$f" machine)" = m2
  check "${FUNCNAME[0]} server accepts" agent_push
}

fact_update_of_missing_refused() {
  run fact nope --update --no-sync <<<"x"
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} no file" test ! -e "$A/knowledge/facts/nope.md"
}

fact_too_long_leaves_checkout_clean() {
  run fact long --no-sync < <(seq 1 21)
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} names the limit" grep -q 'at most 20' "$scratch/err"
  check "${FUNCNAME[0]} clean, no temp file" clean
  check "${FUNCNAME[0]} no commit" test "$(commits)" -eq 1
}

fact_leading_blank_lines_trimmed() {
  run fact trimmed --no-sync < <(printf '\n\n  \nBody line.\n\n\n')
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} body follows frontmatter" \
    test "$(sed -n '7p' "$A/knowledge/facts/trimmed.md")" = 'Body line.'
  check "${FUNCNAME[0]} no trailing blank" test "$(tail -n1 "$A/knowledge/facts/trimmed.md")" = 'Body line.'
}

fact_empty_body_refused() {
  run fact empty --no-sync </dev/null
  check "${FUNCNAME[0]} exit 2" test "$code" -eq 2
}

fact_needs_writer() {
  code=0
  KNOWLEDGE_WRITER='' "$REMEMBER" --repo "$A" fact w1 --no-sync <<<"x" 2>"$scratch/err" || code=$?
  check "${FUNCNAME[0]} exit 2" test "$code" -eq 2
  code=0
  KNOWLEDGE_WRITER='' VAULT_WRITER=agent:codex "$REMEMBER" --repo "$A" fact w2 --no-sync <<<"x" >/dev/null 2>&1 || code=$?
  check "${FUNCNAME[0]} VAULT_WRITER fallback" test "$(fm "$A/knowledge/facts/w2.md" writer)" = agent:codex
  code=0
  KNOWLEDGE_WRITER=me "$REMEMBER" --repo "$A" fact w3 --no-sync <<<"x" 2>/dev/null || code=$?
  check "${FUNCNAME[0]} me refused" test "$code" -eq 2
}

fact_bad_slug_refused() {
  run fact '../agents/AGENTS' --no-sync <<<"x"
  check "${FUNCNAME[0]} exit 2" test "$code" -eq 2
  check "${FUNCNAME[0]} rules untouched" test "$(cat "$A/agents/AGENTS.md")" = rules
}

fact_commits_only_its_file() {
  echo "draft" >"$A/agents/AGENTS.md"
  echo "loose" >"$A/notes.txt"
  run fact only-mine --no-sync <<<"Mine."
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} commit has one file" \
    test "$(git -C "$A" show --name-only --format= HEAD)" = knowledge/facts/only-mine.md
  check "${FUNCNAME[0]} other edits left" test "$(cat "$A/agents/AGENTS.md")" = draft
}

fact_off_main_refused() {
  git -C "$A" checkout -q -b side
  run fact side-fact --no-sync <<<"x"
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} no file" test ! -e "$A/knowledge/facts/side-fact.md"
}

propose_writes_inbox_and_is_accepted() {
  run propose better-rules --target agents/AGENTS.md --case agents/cases/a-case.md \
    --session 'claude s1' --no-sync < <(proposal_body)
  local f="$A/knowledge/inbox/$stamp-testhost-better-rules.md"
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} file" test -f "$f"
  check "${FUNCNAME[0]} id" test "$(fm "$f" id)" = "$stamp-testhost-better-rules"
  check "${FUNCNAME[0]} target" test "$(fm "$f" target)" = agents/AGENTS.md
  check "${FUNCNAME[0]} cases" test "$(fm "$f" cases)" = '[agents/cases/a-case.md]'
  check "${FUNCNAME[0]} session" test "$(fm "$f" session)" = 'claude s1'
  check "${FUNCNAME[0]} onboarding" test "$(fm "$f" onboarding)" = false
  check "${FUNCNAME[0]} diff kept" grep -qx '+better rules' "$f"
  check "${FUNCNAME[0]} server accepts" agent_push
}

propose_needs_sections_and_cases() {
  run propose p1 --target agents/AGENTS.md --onboarding --no-sync <<<"## Change"
  check "${FUNCNAME[0]} missing sections exit 1" test "$code" -eq 1
  run propose p2 --target agents/AGENTS.md --no-sync < <(proposal_body)
  check "${FUNCNAME[0]} no case exit 2" test "$code" -eq 2
  run propose p3 --target agents/AGENTS.md --case agents/cases/missing.md --no-sync < <(proposal_body)
  check "${FUNCNAME[0]} missing case exit 1" test "$code" -eq 1
  run propose p4 --target README.md --onboarding --no-sync < <(proposal_body)
  check "${FUNCNAME[0]} bad target exit 2" test "$code" -eq 2
  run propose p5 --target skill:repo:SKILL.md --onboarding --no-sync < <(proposal_body)
  check "${FUNCNAME[0]} skill needs Decision" test "$code" -eq 1
  check "${FUNCNAME[0]} nothing written" clean
}

search_and_index() {
  "$REMEMBER" --repo "$A" fact gpu-card --no-sync <<<"The GPU is an RTX 5070 Ti." >/dev/null 2>&1
  "$REMEMBER" --repo "$A" fact gpu-driver --no-sync <<<"The GPU driver is nvidia-open." >/dev/null 2>&1
  run search gpu rtx
  check "${FUNCNAME[0]} best match first" test "$(head -n1 <<<"$out")" = 'gpu-card: The GPU is an RTX 5070 Ti.'
  check "${FUNCNAME[0]} partial match listed" grep -qx 'gpu-driver: The GPU driver is nvidia-open.' <<<"$out"
  run search drivers
  check "${FUNCNAME[0]} stemming" test "$out" = 'gpu-driver: The GPU driver is nvidia-open.'
  run search 'say "hi"' "it's"
  check "${FUNCNAME[0]} quotes in terms are safe" test "$code" -eq 0
  run search nothing-like-this
  check "${FUNCNAME[0]} no match exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} index kept out of git" clean
  check "${FUNCNAME[0]} index in git dir" test -s "$A/.git/knowledge-search.sqlite"
  "$REMEMBER" --repo "$A" fact zebra-tool --no-sync <<<"Zebra 2 is installed." >/dev/null 2>&1
  run search zebra
  check "${FUNCNAME[0]} index rebuilt after a new fact" test "$out" = 'zebra-tool: Zebra 2 is installed.'
  run index
  check "${FUNCNAME[0]} index lists all" test "$(wc -l <<<"$out")" -eq 4
  mkdir -p "$scratch/nosql"
  printf '#!/bin/sh\nexit 1\n' >"$scratch/nosql/sqlite3"
  chmod +x "$scratch/nosql/sqlite3"
  code=0
  out="$(PATH="$scratch/nosql:$PATH" "$REMEMBER" --repo "$A" search gpu rtx 2>/dev/null)" || code=$?
  check "${FUNCNAME[0]} grep fallback needs every term" test "$out" = 'gpu-card: The GPU is an RTX 5070 Ti.'
}

semantic_merges_results() {
  "$REMEMBER" --repo "$A" fact gpu-card --no-sync <<<"The GPU is an RTX 5070 Ti with 16 GB." >/dev/null 2>&1
  "$REMEMBER" --repo "$A" fact zebra-tool --no-sync <<<"Zebra 2 is installed." >/dev/null 2>&1
  local bin="$scratch/fakecurl"
  mkdir -p "$bin"
  # The fake service finds gpu-card for a query no keyword matches, plus a weak hit below the minimum.
  cat >"$bin/curl" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_CURL_LOG"
printf '{"commit":"x","model":"m","results":[{"slug":"gpu-card","first":"The GPU is an RTX 5070 Ti with 16 GB.","score":0.71},{"slug":"zebra-tool","first":"Zebra 2 is installed.","score":0.31}]}\n'
FAKE
  chmod +x "$bin/curl"
  export FAKE_CURL_LOG="$scratch/curl.log"
  : >"$FAKE_CURL_LOG"
  code=0
  out="$(PATH="$bin:$PATH" KNOWLEDGE_SEMANTIC_URL=http://fake:1 "$REMEMBER" --repo "$A" search graphics card memory 2>/dev/null)" || code=$?
  check "${FUNCNAME[0]} exit 0" test "$code" -eq 0
  check "${FUNCNAME[0]} semantic hit listed" test "$(head -n1 <<<"$out")" = 'gpu-card: The GPU is an RTX 5070 Ti with 16 GB.'
  # shellcheck disable=SC2016 # $1 expands in the child shell
  check "${FUNCNAME[0]} weak hit dropped" bash -c '! grep -q zebra <<<"$1"' _ "$out"
  check "${FUNCNAME[0]} query sent url-encoded" grep -q -- '--data-urlencode q=graphics card memory' "$FAKE_CURL_LOG"
  # A fact found by both searches is listed once.
  out="$(PATH="$bin:$PATH" KNOWLEDGE_SEMANTIC_URL=http://fake:1 "$REMEMBER" --repo "$A" search gpu 2>/dev/null)"
  check "${FUNCNAME[0]} no duplicates" test "$(grep -c '^gpu-card:' <<<"$out")" -eq 1
  : >"$FAKE_CURL_LOG"
  out="$(PATH="$bin:$PATH" KNOWLEDGE_SEMANTIC_URL=http://fake:1 "$REMEMBER" --repo "$A" search --keyword graphics 2>/dev/null)"
  check "${FUNCNAME[0]} --keyword skips the service" test ! -s "$FAKE_CURL_LOG"
  # An unreachable service falls back to keyword results.
  printf '#!/usr/bin/env bash\nexit 7\n' >"$bin/curl"
  out="$(PATH="$bin:$PATH" KNOWLEDGE_SEMANTIC_URL=http://fake:1 "$REMEMBER" --repo "$A" search zebra 2>/dev/null)"
  check "${FUNCNAME[0]} falls back to keywords" test "$out" = 'zebra-tool: Zebra 2 is installed.'
}

help_prints_whole_header() {
  run --help
  check "${FUNCNAME[0]} usage" grep -q '^Usage: knowledge-remember' <<<"$out"
  check "${FUNCNAME[0]} environment" grep -q '^Environment:' <<<"$out"
  check "${FUNCNAME[0]} no code" bash -c '! grep -q "set -euo" <<<"$1"' _ "$out"
}

fake_xai="xa""i-$(printf 'b%.0s' {1..44})"
fact_with_secret_refused() {
  run fact leaky --no-sync <<<"The key is $fake_xai."
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} names the kind" grep -q 'looks like a xAI key' "$scratch/err"
  # shellcheck disable=SC2016 # $1 and $2 expand in the child shell
  check "${FUNCNAME[0]} does not echo it" bash -c '! grep -qF -- "$1" "$2"' _ "$fake_xai" "$scratch/err"
  check "${FUNCNAME[0]} clean" clean
}

propose_with_secret_refused() {
  run propose leaky --target agents/AGENTS.md --onboarding --no-sync < <(proposal_body; echo "api_key=$fake_xai")
  check "${FUNCNAME[0]} exit 1" test "$code" -eq 1
  check "${FUNCNAME[0]} clean" clean
}

for test_fn in \
  fact_new_is_written_committed_and_accepted fact_existing_needs_update \
  fact_update_replaces_and_redates fact_update_of_missing_refused \
  fact_too_long_leaves_checkout_clean fact_leading_blank_lines_trimmed fact_empty_body_refused \
  fact_needs_writer fact_bad_slug_refused fact_commits_only_its_file fact_off_main_refused \
  propose_writes_inbox_and_is_accepted propose_needs_sections_and_cases search_and_index \
  fact_with_secret_refused propose_with_secret_refused help_prints_whole_header semantic_merges_results; do
  t "$test_fn"
done

if [ "$failures" -gt 0 ]; then
  printf '%d failure(s)\n' "$failures"
  exit 1
fi
printf 'all passed\n'
