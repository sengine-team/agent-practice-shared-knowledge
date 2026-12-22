#!/usr/bin/env bash
# Unit and behavior tests for knowledge-review prefilter and pii-scan.sh.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REVIEW="$ROOT/knowledge-sync/bin/knowledge-review"

# shellcheck source=tests/test-lib.bash
source "$ROOT/tests/test-lib.bash"
failures=0
new_test_scratch

isolated_git_home
disable_git_maintenance
export GIT_AUTHOR_NAME='Prefilter Test' GIT_AUTHOR_EMAIL='test@example.invalid'
export GIT_COMMITTER_NAME='Prefilter Test' GIT_COMMITTER_EMAIL='test@example.invalid'
export KNOWLEDGE_HOSTNAME=testhost KNOWLEDGE_HOST=testhost KNOWLEDGE_SEMANTIC_URL=''
export KNOWLEDGE_CONFIG="$scratch/local.json"
printf '%s\n' '{"version":1,"sync":{"mode":"off"}}' >"$KNOWLEDGE_CONFIG"

repo="$scratch/repo"
code=0
out=""

seed_repo() {
  rm -rf "$repo"
  mkdir -p "$repo/knowledge/facts" "$repo/knowledge/inbox" "$repo/agents/cases" "$repo/agents/projects"
  git -C "$repo" init -q -b main
  printf -- '---\nkind: fact\nmachine: m1\nchecked: 2026-12-10\nsource: seed\n---\nSunshine listens on port 47989 on workstation.\n' \
    >"$repo/knowledge/facts/sunshine-port.md"
  printf 'case body\n' >"$repo/agents/cases/existing-case.md"
  printf 'rules\n' >"$repo/agents/AGENTS.md"
  commit_fixture "$repo" seed
}

run_pf() { capture_cli "$scratch/err" "$REVIEW" --repo "$repo" prefilter --no-sync "$@"; }

add_fact() { # SLUG SOURCE BODY
  {
    printf -- '---\nkind: fact\nmachine: m1\nchecked: 2026-12-12\nwriter: agent:claude\n'
    [ -z "$2" ] || printf 'source: %s\n' "$2"
    printf -- '---\n%s\n' "$3"
  } >"$repo/knowledge/facts/$1.md"
  commit_fixture "$repo" "Fact: $1"
}

seed_repo
base="$(git -C "$repo" rev-parse HEAD)"

# 1. Empty range skips LLM with exit 0.
run_pf --range "$base..$base" --json
check 'empty range exit 0' test "$code" -eq 0
check 'empty range json' jq -e '.verdict=="OK" and .skip_llm==true and .commits==0' <<<"$out"

# 2. Clean fact-only commit (with synthetic example.invalid email) skips LLM.
add_fact backup-schedule 'systemctl cat restic' 'Backups run daily via restic; contact owner@example.invalid.'
run_pf --range "$base..HEAD" --json
check 'clean fact-only exit 0' test "$code" -eq 0
check 'clean fact-only json' jq -e '.verdict=="OK" and .skip_llm==true and .fact_only==true and (.findings|length)==0 and (.categories.facts|length)==1' <<<"$out"
run_pf --range "$base..HEAD"
check 'clean fact-only text exit 0' test "$code" -eq 0
check 'clean fact-only text verdict' grep -q '^VERDICT: OK - clean fact-only' <<<"$out"

# 3. Missing source: flags REVIEW (exit 1).
base="$(git -C "$repo" rev-parse HEAD)"
add_fact unsourced-note '' 'Docker uses overlay2 storage driver on nvme.'
run_pf --range "$base..HEAD" --json
check 'missing source exit 1' test "$code" -eq 1
check 'missing source finding' jq -e '.verdict=="REVIEW" and .skip_llm==false and any(.findings[]; .kind=="missing-source")' <<<"$out"

# 4. Secret and PII scans flag FAIL without leaking matched values.
base="$(git -C "$repo" rev-parse HEAD)"
secret_val="ghp_$(printf 'A%.0s' {1..36})"
add_fact leaked-token 'test' "Token is $secret_val here."
run_pf --range "$base..HEAD" --json
check 'secret exit 1' test "$code" -eq 1
check 'secret verdict FAIL' jq -e '.verdict=="FAIL" and any(.findings[]; .kind=="secret")' <<<"$out"
check 'secret not leaked' not grep -qF "$secret_val" <<<"$out"

base="$(git -C "$repo" rev-parse HEAD)"
add_fact leaked-email 'test' 'Billing contact is alice.sample@contoso.com for renewal.'
run_pf --range "$base..HEAD" --json
check 'pii email exit 1' test "$code" -eq 1
check 'pii email finding' jq -e '.verdict=="FAIL" and any(.findings[]; .kind=="pii")' <<<"$out"
check 'pii email not leaked' not grep -qF 'alice.sample@contoso.com' <<<"$out"

base="$(git -C "$repo" rev-parse HEAD)"
add_fact leaked-ssn 'test' 'Tax ID 123-45-6789 stored here.'
run_pf --range "$base..HEAD" --json
check 'pii ssn finding' jq -e '.verdict=="FAIL" and any(.findings[]; .kind=="pii")' <<<"$out"
check 'pii ssn not leaked' not grep -qF '123-45-6789' <<<"$out"

# 5. Fact format violation flags FAIL.
base="$(git -C "$repo" rev-parse HEAD)"
printf -- '---\nkind: fact\nmachine: m1\nsource: test\n---\nMissing checked date.\n' >"$repo/knowledge/facts/bad-fmt.md"
commit_fixture "$repo" bad-fmt
run_pf --range "$base..HEAD" --json
check 'bad format exit 1' test "$code" -eq 1
check 'bad format finding' jq -e '.verdict=="FAIL" and any(.findings[]; .kind=="fact-format")' <<<"$out"

# 6. Top-K FTS conflict lookup flags high overlap with sunshine-port.
base="$(git -C "$repo" rev-parse HEAD)"
add_fact sunshine-streaming 'ss -tlnp' 'Sunshine listens on port 47989 on workstation for Moonlight.'
run_pf --range "$base..HEAD" --json
check 'fts conflict exit 1' test "$code" -eq 1
check 'fts conflict finding' jq -e '.verdict=="REVIEW" and any(.findings[]; .kind=="conflict") and any(.related[]; .candidate=="sunshine-port" and .source=="fts")' <<<"$out"
run_pf --range "$base..HEAD" --top-k 0 --json
check 'top-k 0 skips conflict lookup' test "$code" -eq 0

# 7. Semantic conflict lookup (fake curl) flags high similarity; --keyword skips it.
fake_bin="$scratch/fake-bin"
mkdir -p "$fake_bin"
cat >"$fake_bin/curl" <<'CURL'
#!/usr/bin/env bash
printf '{"results":[{"slug":"sunshine-port","score":0.88,"first":"Sunshine listens on port 47989 on workstation."}]}\n'
CURL
chmod +x "$fake_bin/curl"
sem_cfg="$scratch/sem.json"
printf '%s\n' '{"version":1,"sync":{"mode":"off"},"semantic":{"enabled":true,"url":"http://127.0.0.1:9999"}}' >"$sem_cfg"
base="$(git -C "$repo" rev-parse HEAD)"
add_fact moonlight-display 'checked' 'Game streaming display pipeline runs headless.'
capture_cli "$scratch/err" env -u KNOWLEDGE_SEMANTIC_URL PATH="$fake_bin:$PATH" "$REVIEW" --config "$sem_cfg" --repo "$repo" prefilter --no-sync --range "$base..HEAD" --json
check 'semantic conflict exit 1' test "$code" -eq 1
check 'semantic conflict finding' jq -e 'any(.findings[]; .kind=="conflict") and any(.related[]; .source=="semantic" and .candidate=="sunshine-port")' <<<"$out"
capture_cli "$scratch/err" env -u KNOWLEDGE_SEMANTIC_URL PATH="$fake_bin:$PATH" "$REVIEW" --config "$sem_cfg" --repo "$repo" prefilter --no-sync --keyword --range "$base..HEAD" --json
check 'keyword skips semantic' test "$code" -eq 0

# 8. Missing agents/cases/ check on inbox proposal and Approve commit, plus path classification.
base="$(git -C "$repo" rev-parse HEAD)"
printf -- '---\nkind: proposal\nid: 20261212-m1-p1\ntarget: agents/AGENTS.md\nmachine: m1\ndate: 2026-12-12\nonboarding: false\ncases: [agents/cases/missing-case.md]\n---\n## Failure\nf\n' \
  >"$repo/knowledge/inbox/20261212-m1-p1.md"
commit_fixture "$repo" "Proposal: 20261212-m1-p1"
run_pf --range "$base..HEAD" --json
check 'missing case inbox exit 1' test "$code" -eq 1
check 'missing case finding' jq -e '.verdict=="FAIL" and .fact_only==false and any(.findings[]; .kind=="missing-case") and (.categories.inbox|length)==1' <<<"$out"

base="$(git -C "$repo" rev-parse HEAD)"
git -C "$repo" rm -q knowledge/inbox/20261212-m1-p1.md
printf 'updated rules\n' >"$repo/agents/AGENTS.md"
commit_fixture "$repo" "Approve 20261212-m1-p1"
run_pf --range "$base..HEAD" --json
check 'approve missing case + rules' jq -e '.verdict=="FAIL" and (.categories.rules|length)==1 and any(.findings[]; .kind=="missing-case")' <<<"$out"

# 9. Date, since-SHA, and bad usage checks.
run_pf --since "$base" --json
check 'since SHA works' test "$code" -eq 1
run_pf --date "$(date +%F)" --json
check 'date works' test "$code" -eq 1
run_pf --range "$base..HEAD" --since 1d
check 'conflicting selectors exit 2' test "$code" -eq 2
run_pf --help
check 'help exits 0' test "$code" -eq 0

if [ "$failures" -gt 0 ]; then
  printf '%d check(s) failed\n' "$failures"
  exit 1
fi
printf 'all passed\n'
