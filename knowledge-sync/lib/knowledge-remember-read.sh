# shellcheck shell=bash
# Fact lookup, local search indexing, and fusion with semantic search results.

list_facts() { # list_facts FILE... -> "SLUG: first body line" per file
  local f
  for f in "$@"; do
    printf '%s: %s\n' "$(basename "$f" .md)" "$(first_body_line "$f")"
  done
}

sql_quote() { # sql_quote TEXT -> TEXT as an SQL string literal
  local s="${1//\'/\'\'}"
  printf "'%s'" "$s"
}

fact_body() { # fact_body -> read stdin and print the lines after the frontmatter
  awk '{ sub(/\r$/, "") } NR == 1 && $0 == "---" { fm = 1; next }
       fm && $0 == "---" { fm = 0; next }
       !fm'
}

search_index_current() {
  local db="$1" head="$2" built
  [ -s "$db" ] || return 1
  # Older indexes used 'commit' even when they contained uncommitted text.
  built="$(sqlite3 -readonly -list "$db" "select value from meta where key = 'commit-v2'" 2>/dev/null)" || return 1
  [ "${built%$'\r'}" = "$head" ]
}

fact_insert_sql() { # FILENAME CONTENTS
  local slug="${1%.md}" body first
  body="$(fact_body <<<"$2")" || return 1
  first="$(awk 'NF {print; exit}' <<<"$body")" || return 1
  printf 'insert into facts values (%s, %s, %s);\n' \
    "$(sql_quote "${slug//-/ }")" "$(sql_quote "$body")" "$(sql_quote "$slug: $first")"
}

write_search_index_facts() { # COMMIT (empty for the current working files)
  local head="$1" f contents
  if [[ -n $head ]]; then
    # Read immutable blobs so working files can never leak into a commit's cache.
    local mode object file
    git ls-tree -rz --format='%(objectmode) %(objectname) %(path)' "$head" -- knowledge/facts/ |
      while IFS=' ' read -r -d '' mode object f; do
        file="${f#knowledge/facts/}"
        [[ $mode == 100* && $file == *.md && $file != .* && $file != */* ]] || continue
        contents="$(git cat-file blob "$object")" || return 1
        fact_insert_sql "$file" "$contents" || return 1
      done
  else
    shopt -s nullglob
    for f in knowledge/facts/*.md; do
      [[ -f $f ]] || continue
      contents="$(<"$f")" || return 1
      fact_insert_sql "${f##*/}" "$contents" || return 1
    done
  fi
}

emit_search_index_sql() {
  local head="$1"
  printf 'begin;\n'
  printf "create virtual table facts using fts5(slug, body, first unindexed, tokenize='porter unicode61');\n"
  printf 'create table meta (key text primary key, value text);\n'
  printf "insert into meta values ('commit-v2', %s);\n" "$(sql_quote "$head")"
  write_search_index_facts "$head" || return 1
  printf 'commit;\n'
}

build_search_index() {
  local db="$1" head="$2"
  emit_search_index_sql "$head" | sqlite3 -bail "$db" >/dev/null 2>&1
}

query_search_index() ( # Query in memory for edits and untracked drafts; cache clean commits.
  command -v sqlite3 >/dev/null 2>&1 || return 1
  local query="$1" db head changes tmpdb select_sql
  select_sql="select first from facts where facts match $(sql_quote "$query") order by bm25(facts, 3.0, 1.0) limit 40;"
  db="$(git rev-parse --git-path knowledge-search.sqlite)" || return 1
  head="$(git rev-parse HEAD 2>/dev/null)" || return 1
  changes="$(git status --porcelain --untracked-files=all --ignored -- knowledge/facts)" || return 1
  if [[ -n $changes ]]; then
    {
      emit_search_index_sql "" && printf '%s\n' "$select_sql"
    } | sqlite3 -bail -list :memory: 2>/dev/null
  else
    if ! search_index_current "$db" "$head"; then
      tmpdb="$(mktemp "$db.XXXXXX")" || return 1
      trap 'rm -f -- "$tmpdb"' EXIT
      build_search_index "$tmpdb" "$head" && mv -fT -- "$tmpdb" "$db" || return 1
    fi
    printf '%s\n' "$select_sql" | sqlite3 -bail -readonly -list "$db" 2>/dev/null
  fi
)

grep_search() { # grep_search TERM... -> facts containing every term, in name order
  local files=() f term keep
  shopt -s nullglob
  for f in knowledge/facts/*.md; do
    keep=1
    for term in "$@"; do
      grep -qiF -- "$term" "$f" || {
        keep=0
        break
      }
    done
    [ "$keep" -eq 0 ] || files+=("$f")
  done
  [ "${#files[@]}" -gt 0 ] || return 0
  list_facts "${files[@]}"
}

keyword_search() { # keyword_search TERM... -> "slug: first" lines, best first
  local query="" term out
  # Each term is a quoted FTS5 phrase; OR ranks facts with more of the terms higher.
  for term in "$@"; do
    term="${term//\"/\"\"}"
    query="${query:+$query OR }\"$term\""
  done
  if out="$(query_search_index "$query")"; then
    out="${out//$'\r'/}"
    [ -z "$out" ] || printf '%s\n' "$out"
  else
    local found=()
    mapfile -t found < <(grep_search "$@")
    [ "${#found[@]}" -eq 0 ] || printf '%s\n' "${found[@]:0:40}"
  fi
}

# semantic_search TERM... -> "slug: first" lines from the semantic service.
# Never sends scope= or project=: the service's boosted list is longer and reordered, and fusing it
# would push untagged facts out of the top 20. cmd_search boosts after fusion instead.
semantic_search() {
  local url min="${KNOWLEDGE_SEMANTIC_MIN:-0.45}"
  url="$(jq -r '.semantic.url' <<<"$settings")" || return 1
  command -v curl >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 && command -v timeout >/dev/null 2>&1 || return 1
  local limit="${KNOWLEDGE_SEMANTIC_TIMEOUT:-3}" outer
  # A positive number, whole or fractional; anything else (or 0) means the default.
  [[ "$limit" =~ ^[0-9]+(\.[0-9]+)?$ ]] && [[ "$limit" =~ [1-9] ]] || limit=3
  outer="$(awk -v l="$limit" 'BEGIN { printf "%.3f", l + 1 }')"
  # curl -m bounds the transfer; timeout also bounds a curl that hangs elsewhere.
  timeout -k 1 "$outer" curl -fsS -m "$limit" --get --data-urlencode "q=$*" --data k=10 \
    "$url/search" 2>/dev/null |
    jq -r --argjson min "$min" '
      .results[] | select(.score >= $min and (.slug | test("^[a-z0-9][a-z0-9-]{0,79}$")))
      | "\(.slug): \(.first)"
    ' 2>/dev/null
}

# fuse LIST_A LIST_B -> the two ranked "slug: first" lists merged by reciprocal rank (k = 60):
# a fact near the top of either list, or in both, comes first. At most 40 lines.
fuse() {
  awk -F': ' '
    FNR == 1 { list++ }
    NF { slug = $1; rank[list, slug] = FNR; score[slug] += 1 / (60 + FNR); if (!(slug in line)) line[slug] = $0 }
    END { for (s in score) printf "%.8f\t%s\n", score[s], line[s] }
  ' "$1" "$2" | sort -t "$(printf '\t')" -k1,1gr -k2,2 | sed -n '1,40p' | cut -f2-
}

print_tagged() { # print_tagged "slug: first" -> the line, with its scope after the slug when tagged
  local slug="${1%%: *}" tag
  # Slugs can come from the remote semantic service: never build a path from a bad one.
  valid_slug "$slug" || return 0
  tag="$(fact_scope "knowledge/facts/$slug.md" 2>/dev/null)" || tag=""
  if valid_scope "$tag"; then
    printf '%s [%s]: %s\n' "$slug" "${tag#project:}" "${1#*: }"
  else
    printf '%s\n' "$1"
  fi
}

cmd_search() {
  local keyword_only=0 scope="" selector="" project
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --keyword)
        keyword_only=1
        shift
        ;;
      --all | --scope | --project)
        [[ -z $selector ]] || die 2 "use only one scope selector: $selector and $1"
        selector="$1"
        shift
        if [[ $selector != --all ]]; then
          [[ $# -ge 1 ]] || die 2 "$selector needs a value"
          scope="$(selected_scope "$selector" "$1")"
          shift
        fi
        ;;
      *) break ;;
    esac
  done
  if [[ -z $selector ]]; then
    project="$(project_of "$caller_dir")"
    if valid_project "$project"; then scope="project:$project"; fi
  fi
  [ "$#" -ge 1 ] || die 2 "usage: knowledge-remember search [--keyword] [--scope KIND:NAME | --project NAME | --all] TERM..."
  local kw sem out slug line
  local lines=() shown=()
  kw="$(mktemp)"
  sem="$(mktemp)"
  trap 'rm -f "$kw" "$sem"' EXIT
  keyword_search "$@" >"$kw"
  if [ "$keyword_only" -eq 0 ] && jq -e '.semantic.enabled' <<<"$settings" >/dev/null; then
    if ! semantic_search "$@" >"$sem"; then
      printf 'knowledge-remember: semantic search unavailable; using keyword results\n' >&2
      : >"$sem"
    fi
  fi
  if [ -s "$sem" ]; then
    out="$(fuse "$kw" "$sem")"
  else
    out="$(cat "$kw")"
  fi
  rm -f "$kw" "$sem"
  trap - EXIT
  [ -n "$out" ] || {
    printf 'knowledge-remember: no fact matches\n' >&2
    return 0
  }
  mapfile -t lines <<<"$out"
  if [ -z "$scope" ]; then
    shown=("${lines[@]:0:20}")
  else
    for line in "${lines[@]}"; do
      slug="${line%%: *}"
      [ "$(fact_scope "knowledge/facts/$slug.md" 2>/dev/null)" = "$scope" ] && shown+=("$line")
    done
    for line in "${lines[@]:0:20}"; do
      slug="${line%%: *}"
      [ "$(fact_scope "knowledge/facts/$slug.md" 2>/dev/null)" = "$scope" ] || shown+=("$line")
    done
  fi
  for line in "${shown[@]}"; do
    print_tagged "$line"
  done
}

cmd_index() {
  local scope="" f line
  if [[ ${1-} == --scope || ${1-} == --project ]]; then
    [ "$#" -ge 2 ] || die 2 "$1 needs a value"
    scope="$(selected_scope "$1" "$2")"
    shift 2
  fi
  [ "$#" -eq 0 ] || die 2 "usage: knowledge-remember index [--scope KIND:NAME | --project NAME]"
  shopt -s nullglob
  local files=()
  for f in knowledge/facts/*.md; do
    [ -z "$scope" ] || [ "$(fact_scope "$f")" = "$scope" ] || continue
    files+=("$f")
  done
  [ "${#files[@]}" -eq 0 ] || list_facts "${files[@]}" | while IFS= read -r line; do print_tagged "$line"; done
}

cmd_show() {
  [ "$#" -eq 1 ] || die 2 "usage: knowledge-remember show SLUG"
  valid_slug "$1" || die 2 "slug must be lowercase letters, digits and dashes: $1"
  [ -f "knowledge/facts/$1.md" ] || die 1 "no fact named $1"
  cat "knowledge/facts/$1.md"
}
