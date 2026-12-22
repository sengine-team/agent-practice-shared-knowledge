# shellcheck shell=bash
# Near-duplicate FTS guard for knowledge-remember fact writes.

# shellcheck source=knowledge-triage/lib/fact-similarity.sh
. "$(find_lib fact-similarity.sh)"

# fact_dedup_guard SLUG BODY FAIL_ON_DUP
# Warns on stderr when existing facts have high token overlap with the new fact.
# When FAIL_ON_DUP is 1, refuses the write before commit with exit 1.
fact_dedup_guard() {
  local slug="$1" body="$2" fail_on_dup="${3:-0}" terms n_terms min_shared=3 min_pct=50 matches
  terms="$(triage_extract_terms "$slug" "$body")"
  [ -n "$terms" ] || return 0
  n_terms="$(awk 'NF { n++ } END { print n + 0 }' <<<"$terms")"
  if [ "$n_terms" -lt 2 ]; then
    return 0
  elif [ "$n_terms" -eq 2 ]; then
    min_shared=2
    min_pct=100
  fi
  matches="$(triage_rank_similar "$slug" "$body" 3 "$min_shared" "$min_pct")"
  [ -n "$matches" ] || return 0

  local pct shared cand first
  printf 'knowledge-remember: warning: possible near-duplicate fact(s) before writing:\n' >&2
  while IFS=$'\t' read -r pct shared cand first; do
    [ -n "$cand" ] || continue
    printf '  %s (%s%% overlap, %s terms): %s\n' "$cand" "$pct" "$shared" "$first" >&2
  done <<<"$matches"
  printf 'knowledge-remember: inspect with "knowledge-remember show <slug>" or update with --update\n' >&2
  if [ "$fail_on_dup" -eq 1 ]; then
    die 1 "refused: near-duplicate fact detected (pass --no-dedup to write anyway)"
  fi
}
