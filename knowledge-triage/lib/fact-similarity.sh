# shellcheck shell=bash
# Shared FTS5 candidate lookup and token-overlap scoring for near-duplicate and conflict checks.

triage_fact_body() { # read fact file on stdin -> body after frontmatter
  awk '{ sub(/\r$/, "") } NR == 1 && $0 == "---" { fm = 1; next }
       fm && $0 == "---" { fm = 0; next }
       !fm'
}

triage_first_line() { # FILE -> first non-empty body line
  triage_fact_body <"$1" | awk 'NF { print; exit }'
}

triage_extract_terms() { # SLUG BODY -> up to 16 deduplicated lowercase significant tokens
  LC_ALL=C awk -v slug="$1" '
    BEGIN {
      split("the and for with that this from are was were not has have had but can all one two use uses used via its into onto when where what which will each more only also than then them they their there here under over after before between about should would could must does done make set run runs file files fact facts", sw, " ")
      for (i in sw) stop[sw[i]] = 1
      text = slug
    }
    { text = text " " $0 }
    END {
      gsub(/[^A-Za-z0-9]+/, " ", text)
      n = split(tolower(text), w, /[[:space:]]+/)
      out = 0
      for (i = 1; i <= n && out < 16; i++) {
        if (length(w[i]) < 3 || (w[i] in stop) || (w[i] in seen)) continue
        seen[w[i]] = 1
        print w[i]
        out++
      }
    }
  ' <<<"$2"
}

triage_overlap_score() { # TERMS_A TERMS_B -> "PCT<TAB>SHARED"
  LC_ALL=C awk '
    BEGIN { na = 0; nb = 0; shared = 0 }
    $0 == "---SPLIT---" { phase = 1; next }
    !NF { next }
    !phase { if (!($0 in a)) { a[$0] = 1; na++ } next }
    { if (!($0 in b)) { b[$0] = 1; nb++; if ($0 in a) shared++ } }
    END {
      denom = (na < nb) ? na : nb
      pct = (denom > 0) ? int((shared * 100) / denom) : 0
      printf "%d\t%d\n", pct, shared
    }
  ' <<<"$1"$'\n---SPLIT---\n'"$2"
}

triage_sql_escape() { printf "'%s'" "${1//\'/\'\'}"; }

triage_fts_emit_rows() { # EXCLUDE_SLUG -> SQL insert statements for knowledge/facts/*.md
  local exclude="$1" f slug body first
  shopt -s nullglob
  for f in knowledge/facts/*.md; do
    [ -f "$f" ] || continue
    slug="${f#knowledge/facts/}"
    slug="${slug%.md}"
    [ "$slug" != "$exclude" ] || continue
    body="$(triage_fact_body <"$f")"
    first="$(awk 'NF { gsub(/\t/, " "); print; exit }' <<<"$body")"
    printf 'insert into facts values (%s, %s, %s, %s);\n' \
      "$(triage_sql_escape "$slug")" \
      "$(triage_sql_escape "${slug//-/ }")" \
      "$(triage_sql_escape "$body")" \
      "$(triage_sql_escape "$first")"
  done
}

triage_fts_query() { # EXCLUDE_SLUG LIMIT TERMS_NEWLINE -> "SLUG<TAB>FIRST" lines
  local exclude="$1" limit="$2" terms="$3" query="" t
  while IFS= read -r t; do
    [ -n "$t" ] || continue
    t="${t//\"/\"\"}"
    query="${query:+$query OR }\"$t\""
  done <<<"$terms"
  [ -n "$query" ] || return 0
  local rc=0 out=""
  if command -v sqlite3 >/dev/null 2>&1; then
    out="$({
      printf "create virtual table facts using fts5(id unindexed, slug, body, first unindexed, tokenize='porter unicode61');\n"
      triage_fts_emit_rows "$exclude"
      printf "select id || char(9) || first from facts where facts match %s order by bm25(facts, 0.0, 3.0, 1.0, 0.0) limit %d;\n" \
        "$(triage_sql_escape "$query")" "$limit"
    } | sqlite3 -bail -list :memory: 2>/dev/null)" || rc=$?
    if [ "$rc" -eq 0 ]; then
      out="${out//$'\r'/}"
      [ -z "$out" ] || printf '%s\n' "$out"
      return 0
    fi
  fi
  local f slug
  shopt -s nullglob
  for f in knowledge/facts/*.md; do
    [ -f "$f" ] || continue
    slug="${f#knowledge/facts/}"
    slug="${slug%.md}"
    [ "$slug" != "$exclude" ] || continue
    printf '%s\t%s\n' "$slug" "$(triage_first_line "$f")"
  done
}

# triage_rank_similar EXCLUDE_SLUG BODY TOP_K MIN_SHARED MIN_PCT
# Prints up to TOP_K lines of "PCT<TAB>SHARED<TAB>SLUG<TAB>FIRST" sorted best first.
triage_rank_similar() {
  local exclude="$1" body="$2" top_k="$3" min_shared="$4" min_pct="$5"
  local terms cand_limit candidates slug first cand_body cand_terms scored pct shared rows=""
  terms="$(triage_extract_terms "$exclude" "$body")"
  [ -n "$terms" ] || return 0
  cand_limit=$((top_k * 4))
  [ "$cand_limit" -ge 12 ] || cand_limit=12
  candidates="$(triage_fts_query "$exclude" "$cand_limit" "$terms")"
  [ -n "$candidates" ] || return 0
  while IFS=$'\t' read -r slug first; do
    [ -n "$slug" ] && [ -f "knowledge/facts/$slug.md" ] || continue
    cand_body="$(triage_fact_body <"knowledge/facts/$slug.md")"
    cand_terms="$(triage_extract_terms "$slug" "$cand_body")"
    scored="$(triage_overlap_score "$terms" "$cand_terms")"
    pct="${scored%%$'\t'*}"
    shared="${scored#*$'\t'}"
    if [ "$shared" -ge "$min_shared" ] && [ "$pct" -ge "$min_pct" ]; then
      rows+="$(printf '%s\t%s\t%s\t%s\n' "$pct" "$shared" "$slug" "$first")"$'\n'
    fi
  done <<<"$candidates"
  [ -n "$rows" ] || return 0
  printf '%s' "$rows" | sort -t $'\t' -k1,1nr -k2,2nr -k3,3 | awk -v n="$top_k" 'NR <= n'
}
