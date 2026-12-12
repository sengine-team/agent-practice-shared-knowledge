# shellcheck shell=bash
# Deterministic prefilter run before knowledge-nightly-review LLM triage.
# Exit 0 when clean (fact-only with zero findings, safe to skip LLM); 1 when review is needed; 2 bad use.

prefilter_find_lib() { # NAME -> prints path to library in checkout or staged bundle
  local c
  for c in "$here/../../knowledge-server/lib/$1" "$here/../../knowledge-triage/lib/$1" "$here/../lib/$1" "$here/$1"; do
    if [ -f "$c" ]; then
      printf '%s\n' "$c"
      return 0
    fi
  done
  die 2 "cannot find $1"
}

# shellcheck source=knowledge-server/lib/fact-check.sh
. "$(prefilter_find_lib fact-check.sh)"
# shellcheck source=knowledge-server/lib/secret-scan.sh
. "$(prefilter_find_lib secret-scan.sh)"
# shellcheck source=knowledge-triage/lib/pii-scan.sh
. "$(prefilter_find_lib pii-scan.sh)"
# shellcheck source=knowledge-triage/lib/fact-similarity.sh
. "$(prefilter_find_lib fact-similarity.sh)"

prefilter_usage() {
  cat <<'EOF'
Usage: knowledge-review [--config FILE] [--repo DIR] prefilter [OPTIONS]
  --range A..B      Review commits in git range A..B.
  --since SPEC      Review last Nd (default 1d) or commits since git ref/SHA.
  --date YYYY-MM-DD Review commits made on one local calendar day.
  --top-k N         Related/conflict facts per changed fact (default 3; 0 disables).
  --keyword         Skip the semantic service during conflict lookup.
  --no-sync         Do not run knowledge-sync before inspecting commits.
  --json            Emit compact JSON triage report.
Exit 0: clean (skip LLM). Exit 1: findings or non-fact changes (run LLM). Exit 2: bad use.
EOF
}

prefilter_classify_path() { # PATH -> facts|inbox|cases|rules|rejected|other
  case "$1" in
    knowledge/facts/*.md) printf 'facts\n' ;;
    knowledge/inbox/*) printf 'inbox\n' ;;
    agents/cases/*) printf 'cases\n' ;;
    agents/AGENTS.md | agents/machines/* | agents/projects/* | knowledge/decisions/*) printf 'rules\n' ;;
    knowledge/rejected/*) printf 'rejected\n' ;;
    *) printf 'other\n' ;;
  esac
}

prefilter_fact_source() { # FILE -> trimmed source: frontmatter value or empty
  LC_ALL=C awk '
    function trim(s) { sub(/^[ \t\r]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
    { sub(/\r$/, "") }
    NR == 1 && $0 != "---" { exit }
    NR == 1 { fm = 1; next }
    fm && $0 == "---" { exit }
    fm && /^source:/ { sub(/^source:/, ""); print trim($0); exit }
  ' "$1"
}

prefilter_extract_cases() { # FILE -> one listed case path per line from frontmatter cases: [...]
  LC_ALL=C awk '
    function trim(s) { sub(/^[ \t\r]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
    { sub(/\r$/, "") }
    NR == 1 && $0 != "---" { exit }
    NR == 1 { fm = 1; next }
    fm && $0 == "---" { exit }
    fm && /^cases:/ {
      sub(/^cases:/, "")
      v = trim($0)
      sub(/^\[/, "", v); sub(/\]$/, "", v)
      n = split(v, parts, ",")
      for (i = 1; i <= n; i++) {
        c = trim(parts[i])
        gsub(/^["\x27]|["\x27]$/, "", c)
        if (c != "") print c
      }
      exit
    }
  ' "$1"
}

prefilter_add_finding() { # SEVERITY KIND COMMIT PATH DETAIL
  local row
  row="$(jq -nc --arg severity "$1" --arg kind "$2" --arg commit "${3:0:12}" \
    --arg path "$4" --arg detail "$5" \
    '{severity: $severity, kind: $kind, commit: $commit, path: $path, detail: $detail}')"
  pf_findings+="$row"$'\n'
  if [ "$1" = fail ]; then pf_has_fail=1; fi
  pf_finding_count=$((pf_finding_count + 1))
}

prefilter_add_related() { # SLUG CANDIDATE SOURCE SCORE OVERLAP FIRST
  local row
  row="$(jq -nc --arg slug "$1" --arg candidate "$2" --arg source "$3" \
    --argjson score "$4" --argjson overlap_pct "$5" --arg first_line "$6" \
    '{slug: $slug, candidate: $candidate, source: $source, score: $score, overlap_pct: $overlap_pct, first_line: $first_line}')"
  pf_related+="$row"$'\n'
}

prefilter_semantic_lookup() { # EXCLUDE_SLUG QUERY TOP_K -> "SCORE<TAB>SLUG<TAB>FIRST"
  local exclude="$1" query="$2" top_k="$3" url min="${KNOWLEDGE_SEMANTIC_MIN:-0.45}"
  url="$(jq -r '.semantic.url' <<<"$settings")" || return 0
  [ -n "$url" ] && [ "$url" != null ] || return 0
  command -v curl >/dev/null 2>&1 && command -v timeout >/dev/null 2>&1 || return 0
  local limit="${KNOWLEDGE_SEMANTIC_TIMEOUT:-3}" outer k=$((top_k + 1))
  [[ "$limit" =~ ^[0-9]+(\.[0-9]+)?$ ]] && [[ "$limit" =~ [1-9] ]] || limit=3
  outer="$(awk -v l="$limit" 'BEGIN { printf "%.3f", l + 1 }')"
  local raw=""
  if raw="$(timeout -k 1 "$outer" curl -fsS -m "$limit" --get \
    --data-urlencode "q=$query" --data "k=$k" "$url/search" 2>/dev/null)"; then
    jq -r --argjson min "$min" --arg ex "$exclude" '
      .results[]?
      | select(.score >= $min and .slug != $ex and (.slug | test("^[a-z0-9][a-z0-9-]{0,79}$")))
      | "\(.score)\t\(.slug)\t\(.first)"
    ' <<<"$raw" 2>/dev/null | awk -v n="$top_k" 'NR <= n'
  fi
}

prefilter_check_conflicts() { # COMMIT PATH FILE
  local commit="$1" path="$2" file="$3" slug body first fts_out sem_out
  [ "$pf_top_k" -gt 0 ] || return 0
  slug="${path#knowledge/facts/}"
  slug="${slug%.md}"
  body="$(triage_fact_body <"$file")"
  first="$(awk 'NF { print; exit }' <<<"$body")"
  declare -A seen_cand=()
  fts_out="$(triage_rank_similar "$slug" "$body" "$pf_top_k" 1 1)"
  local pct shared cand cfirst
  while IFS=$'\t' read -r pct shared cand cfirst; do
    [ -n "$cand" ] || continue
    seen_cand["$cand"]=1
    prefilter_add_related "$slug" "$cand" "fts" "null" "$pct" "$cfirst"
    if [ "$shared" -ge 3 ] && [ "$pct" -ge 50 ]; then
      prefilter_add_finding check conflict "$commit" "$path" \
        "high overlap (${pct}%, ${shared} terms) with existing fact $cand: $cfirst"
    fi
  done <<<"$fts_out"
  if [ "$pf_keyword" -eq 0 ] && jq -e '.semantic.enabled' <<<"$settings" >/dev/null 2>&1; then
    sem_out="$(prefilter_semantic_lookup "$slug" "${slug//-/ } $first" "$pf_top_k")"
    local score
    while IFS=$'\t' read -r score cand cfirst; do
      [ -n "$cand" ] || continue
      if [ -z "${seen_cand[$cand]+x}" ]; then
        prefilter_add_related "$slug" "$cand" "semantic" "$score" "0" "$cfirst"
      fi
      if awk -v s="$score" 'BEGIN { exit !(s >= 0.75) }'; then
        prefilter_add_finding check conflict "$commit" "$path" \
          "high semantic similarity ($score) with existing fact $cand: $cfirst"
      fi
    done <<<"$sem_out"
  fi
}

prefilter_check_proposal() { # COMMIT PATH FILE END_REV
  local commit="$1" path="$2" file="$3" end_rev="$4" onboarding c count=0
  onboarding="$(proposal_fm "$file" onboarding)"
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    count=$((count + 1))
    if [[ ! "$c" =~ ^agents/cases/[A-Za-z0-9][A-Za-z0-9._-]*\.md$ ]]; then
      prefilter_add_finding fail missing-case "$commit" "$path" "invalid case path: $c"
    elif ! git cat-file -e "$end_rev:$c" 2>/dev/null; then
      prefilter_add_finding fail missing-case "$commit" "$path" "listed case missing: $c"
    fi
  done < <(prefilter_extract_cases "$file")
  if [ "$count" -eq 0 ] && [ "$onboarding" != true ]; then
    prefilter_add_finding check missing-cases "$commit" "$path" "non-onboarding proposal lists no cases"
  fi
}

prefilter_check_blob() { # COMMIT STATUS PATH END_REV TMPFILE
  local commit="$1" status="$2" path="$3" end_rev="$4" tmp="$5" cat_name reason src
  cat_name="$(prefilter_classify_path "$path")"
  if ! git show "$commit:$path" >"$tmp" 2>/dev/null; then
    prefilter_add_finding fail unreadable "$commit" "$path" "could not read blob at ${commit:0:12}"
    return 0
  fi
  if ! reason="$(secret_scan "$tmp" "$path")"; then
    prefilter_add_finding fail secret "$commit" "$path" "$reason"
  fi
  if ! reason="$(pii_scan "$tmp" "$path")"; then
    prefilter_add_finding fail pii "$commit" "$path" "$reason"
  fi
  if [ "$cat_name" = facts ]; then
    if ! reason="$(fact_check "$tmp")"; then
      prefilter_add_finding fail fact-format "$commit" "$path" "$reason"
    fi
    src="$(prefilter_fact_source "$tmp")"
    if [ -z "$src" ]; then
      prefilter_add_finding check missing-source "$commit" "$path" "fact has no source: frontmatter field"
    fi
    prefilter_check_conflicts "$commit" "$path" "$tmp"
  elif [ "$cat_name" = inbox ]; then
    prefilter_check_proposal "$commit" "$path" "$tmp" "$end_rev"
  fi
  : "$status"
}

prefilter_scan_commit() { # COMMIT END_REV TMPFILE
  local commit="$1" end_rev="$2" tmp="$3" header status new_mode p1 p2 cat_name subject
  subject="$(git show -s --format=%s "$commit")"
  while IFS= read -r -d '' header; do
    read -r _ new_mode _ _ status <<<"${header#:}"
    case "${status:0:1}" in
      R | C)
        IFS= read -r -d '' p1
        IFS= read -r -d '' p2
        ;;
      *)
        IFS= read -r -d '' p1
        p2="$p1"
        ;;
    esac
    cat_name="$(prefilter_classify_path "$p2")"
    pf_cat_paths["$cat_name:$p2"]=1
    case "${status:0:1}" in
      A | M)
        prefilter_check_blob "$commit" "$status" "$p2" "$end_rev" "$tmp"
        if [ "$cat_name" = facts ] && [ "$new_mode" != 100644 ]; then
          prefilter_add_finding fail fact-mode "$commit" "$p2" "fact has mode $new_mode, expected 100644"
        fi
        ;;
      D)
        if [ "$cat_name" = facts ]; then
          prefilter_add_finding check fact-deleted "$commit" "$p1" "fact was deleted"
        elif [ "$cat_name" = inbox ] && [[ "$subject" == "Approve "* ]]; then
          if git show "$commit^:$p1" >"$tmp" 2>/dev/null; then
            prefilter_check_proposal "$commit" "$p1" "$tmp" "$end_rev"
          fi
        fi
        ;;
      R | C)
        if [ "$cat_name" = facts ]; then
          prefilter_add_finding check fact-moved "$commit" "$p2" "fact was renamed/copied from $p1"
        fi
        prefilter_check_blob "$commit" "$status" "$p2" "$end_rev" "$tmp"
        ;;
    esac
  done < <(git diff-tree --root -r -z --no-commit-id --raw -M "$commit")
}

prefilter_collect_commits() { # RANGE SINCE DAY -> sets pf_commits, pf_scope, pf_end_rev
  local range="$1" since="$2" day="$3" list=""
  pf_commits=()
  pf_end_rev="HEAD"
  if [ -n "$range" ]; then
    [[ "$range" == *..* ]] || die 2 "--range expects A..B"
    pf_end_rev="${range#*..}"
    [ -n "$pf_end_rev" ] || pf_end_rev="HEAD"
    git rev-parse --verify "$pf_end_rev^{commit}" >/dev/null 2>&1 || die 2 "invalid range end: $pf_end_rev"
    list="$(git rev-list --reverse "$range" 2>/dev/null)" || die 2 "invalid range: $range"
    pf_scope="range $range"
  elif [ -n "$day" ]; then
    [[ "$day" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || die 2 "--date takes YYYY-MM-DD"
    local next start end
    next="$(date -d "$day + 1 day" +%F 2>/dev/null)" || die 2 "not a date: $day"
    start="$(date -d "$day 00:00" +%s)"
    end="$(date -d "$next 00:00" +%s)"
    list="$(git log --reverse --format='%H %ct' HEAD |
      awk -v s="$start" -v e="$end" '$2 >= s && $2 < e { print $1 }')"
    pf_scope="commits on $day"
  else
    [ -n "$since" ] || since="1d"
    if [[ "$since" =~ ^[0-9]+d$ ]]; then
      local days="${since%d}"
      list="$(git log --reverse --since="$days days ago" --format=%H HEAD)"
      pf_scope="commits in last $since"
    elif git rev-parse --verify "$since^{commit}" >/dev/null 2>&1; then
      list="$(git rev-list --reverse "$since..HEAD")"
      pf_scope="commits since ${since:0:12}"
    else
      die 2 "--since takes Nd (e.g. 1d) or a valid commit/ref: $since"
    fi
  fi
  if [ -n "$list" ]; then
    mapfile -t pf_commits <<<"$list"
  fi
}

prefilter_cat_json() { # CATEGORY -> JSON array of sorted paths
  local want="$1" k lines=""
  for k in "${!pf_cat_paths[@]}"; do
    if [[ "$k" == "$want:"* ]]; then
      lines+="${k#"$want:"}"$'\n'
    fi
  done
  if [ -z "$lines" ]; then
    printf '[]'
  else
    printf '%s' "$lines" | LC_ALL=C sort -u | jq -R . | jq -s '.'
  fi
}

prefilter_emit_report() { # JSON_MODE -> prints JSON or text and returns 0 (skip LLM) or 1 (review)
  local json="$1" n_commits="${#pf_commits[@]}"
  local facts_j inbox_j cases_j rules_j rejected_j other_j findings_j related_j
  facts_j="$(prefilter_cat_json facts)"
  inbox_j="$(prefilter_cat_json inbox)"
  cases_j="$(prefilter_cat_json cases)"
  rules_j="$(prefilter_cat_json rules)"
  rejected_j="$(prefilter_cat_json rejected)"
  other_j="$(prefilter_cat_json other)"
  findings_j="$(printf '%s' "$pf_findings" | jq -s '.')"
  related_j="$(printf '%s' "$pf_related" | jq -s '.')"

  local non_fact=0 fact_only=true skip_llm=false verdict="OK" summary=""
  local n_facts n_rules n_inbox n_cases n_rejected n_other
  n_facts="$(jq 'length' <<<"$facts_j")"
  n_rules="$(jq 'length' <<<"$rules_j")"
  n_inbox="$(jq 'length' <<<"$inbox_j")"
  n_cases="$(jq 'length' <<<"$cases_j")"
  n_rejected="$(jq 'length' <<<"$rejected_j")"
  n_other="$(jq 'length' <<<"$other_j")"
  non_fact=$((n_rules + n_inbox + n_cases + n_rejected + n_other))
  if [ "$non_fact" -gt 0 ]; then fact_only=false; fi

  if [ "$n_commits" -eq 0 ]; then
    skip_llm=true
    verdict="OK"
    summary="nothing to review ($pf_scope)"
  elif [ "$fact_only" = true ] && [ "$pf_finding_count" -eq 0 ]; then
    skip_llm=true
    verdict="OK"
    summary="clean fact-only changes ($n_commits commits, $n_facts facts, 0 findings)"
  else
    skip_llm=false
    if [ "$pf_has_fail" -eq 1 ]; then verdict="FAIL"; else verdict="REVIEW"; fi
    summary="$n_commits commits, $pf_finding_count findings, $non_fact non-fact paths ($pf_scope)"
  fi

  if [ "$json" -eq 1 ]; then
    jq -nc \
      --arg verdict "$verdict" \
      --argjson skip_llm "$skip_llm" \
      --argjson commits "$n_commits" \
      --arg scope "$pf_scope" \
      --argjson fact_only "$fact_only" \
      --arg summary "$summary" \
      --argjson facts "$facts_j" \
      --argjson inbox "$inbox_j" \
      --argjson cases "$cases_j" \
      --argjson rules "$rules_j" \
      --argjson rejected "$rejected_j" \
      --argjson other "$other_j" \
      --argjson findings "$findings_j" \
      --argjson related "$related_j" \
      '{verdict: $verdict, skip_llm: $skip_llm, commits: $commits, scope: $scope, fact_only: $fact_only, summary: $summary, categories: {facts: $facts, inbox: $inbox, cases: $cases, rules: $rules, rejected: $rejected, other: $other}, findings: $findings, related: $related}'
  else
    printf 'VERDICT: %s - %s\n' "$verdict" "$summary"
    printf 'skip_llm: %s | commits: %d | facts: %d | rules: %d | inbox: %d | cases: %d | other: %d\n' \
      "$skip_llm" "$n_commits" "$n_facts" "$n_rules" "$n_inbox" "$n_cases" "$((n_rejected + n_other))"
    if [ "$pf_finding_count" -gt 0 ]; then
      printf 'Findings:\n'
      jq -r '.[] | "- [\(.severity)/\(.kind)] \(.commit) \(.path): \(.detail)"' <<<"$findings_j"
    fi
    if [ "$(jq 'length' <<<"$related_j")" -gt 0 ]; then
      printf 'Related facts:\n'
      jq -r '.[] | "- \(.slug) ~ \(.candidate) (\(.source), overlap=\(.overlap_pct)%): \(.first_line)"' <<<"$related_j"
    fi
  fi
  [ "$skip_llm" = true ]
}

cmd_prefilter() {
  local range="" since="" day="" json=0 no_sync=0
  pf_top_k=3
  pf_keyword=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h | --help)
        prefilter_usage
        return 0
        ;;
      --range)
        range="${2-}"
        shift 2 || die 2 "--range needs A..B"
        ;;
      --since)
        since="${2-}"
        shift 2 || die 2 "--since needs a value"
        ;;
      --date)
        day="${2-}"
        shift 2 || die 2 "--date needs YYYY-MM-DD"
        ;;
      --top-k)
        [[ "${2-}" =~ ^[0-9]+$ ]] || die 2 "--top-k needs a non-negative integer"
        pf_top_k="$2"
        shift 2
        ;;
      --keyword)
        pf_keyword=1
        shift
        ;;
      --no-sync)
        no_sync=1
        shift
        ;;
      --json)
        json=1
        shift
        ;;
      *) die 2 "unknown argument: $1" ;;
    esac
  done
  local sel=0
  [ -z "$range" ] || sel=$((sel + 1))
  [ -z "$since" ] || sel=$((sel + 1))
  [ -z "$day" ] || sel=$((sel + 1))
  [ "$sel" -le 1 ] || die 2 "use at most one of --range, --since, or --date"
  [ "$no_sync" -eq 1 ] || review_sync

  prefilter_collect_commits "$range" "$since" "$day"
  declare -A pf_cat_paths=()
  pf_findings=""
  pf_related=""
  pf_finding_count=0
  pf_has_fail=0

  local tmp commit
  tmp="$(mktemp)"
  diff_file="$tmp"
  for commit in "${pf_commits[@]}"; do
    [ -n "$commit" ] || continue
    prefilter_scan_commit "$commit" "$pf_end_rev" "$tmp"
  done
  rm -f -- "$tmp"
  diff_file=""
  prefilter_emit_report "$json"
}
