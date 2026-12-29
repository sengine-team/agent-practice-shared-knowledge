# shellcheck shell=bash
# Fact lookup, local search indexing, and fusion with semantic search results.

list_facts() { # list_facts FILE... -> "SLUG: first body line" per file
  local f
  for f in "$@"; do printf '%s: %s\n' "$(basename "$f" .md)" "$(first_body_line "$f")"; done
}

sql_quote() { printf "'%s'" "${1//\'/\'\'}"; }

fact_body() { # fact_body -> read stdin and print the lines after the frontmatter
  awk '{ sub(/\r$/, "") } NR == 1 && $0 == "---" { fm = 1; next }
       fm && $0 == "---" { fm = 0; next }
       !fm'
}

sqlite_db_path() { # Convert MSYS/Cygwin paths to mixed C:/... paths for sqlite3.
  if [[ ${OSTYPE-} == msys* || ${OSTYPE-} == cygwin* ]] && command -v cygpath >/dev/null 2>&1; then cygpath -am -- "$1"; else printf '%s\n' "$1"; fi
}

search_index_current() {
  local db="$1" head="$2" sql_db built
  [ -s "$db" ] || return 1
  sql_db="$(sqlite_db_path "$db")" || return 1
  # Older indexes used 'commit' even when they contained uncommitted text.
  built="$(printf "select value from meta where key = 'commit-v2';\n" | sqlite3 -bail -readonly -list "$sql_db" 2>/dev/null)" || return 1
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
  local head="$1" f contents mode object file
  if [[ -n $head ]]; then
    # Read immutable blobs so working files can never leak into a commit's cache.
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
  printf "begin;\ncreate virtual table facts using fts5(slug, body, first unindexed, tokenize='porter unicode61');\ncreate table meta (key text primary key, value text);\ninsert into meta values ('commit-v2', %s);\n" "$(sql_quote "$1")"
  write_search_index_facts "$1" || return 1
  printf 'commit;\n'
}

build_search_index() {
  local sql_db && sql_db="$(sqlite_db_path "$1")" || return 1
  { printf 'pragma journal_mode = memory;\npragma temp_store = memory;\n' && emit_search_index_sql "$2"; } | sqlite3 -bail "$sql_db" >/dev/null 2>&1
}

query_search_index() ( # Query in memory for edits and untracked drafts; cache clean commits.
  local query="$1" db sql_db head changes tmpdb select_sql
  select_sql="select first from facts where facts match $(sql_quote "$query") order by bm25(facts, 3.0, 1.0) limit 40;"
  command -v sqlite3 >/dev/null 2>&1 && db="$(git rev-parse --git-path knowledge-search.sqlite)" && head="$(git rev-parse HEAD 2>/dev/null)" && changes="$(git status --porcelain --untracked-files=all --ignored -- knowledge/facts)" || return 1
  db="${db%$'\r'}" head="${head%$'\r'}"
  if [[ -n $changes ]]; then
    { emit_search_index_sql "" && printf '%s\n' "$select_sql"; } | sqlite3 -bail -list :memory: 2>/dev/null
  else
    if ! search_index_current "$db" "$head"; then
      tmpdb="$(mktemp "$db.XXXXXX")" || return 1
      trap 'rm -f -- "$tmpdb"' EXIT
      build_search_index "$tmpdb" "$head" && mv -fT -- "$tmpdb" "$db" || return 1
    fi
    sql_db="$(sqlite_db_path "$db")" || return 1
    printf '%s\n' "$select_sql" | sqlite3 -bail -readonly -list "$sql_db" 2>/dev/null
  fi
)

grep_search() { # grep_search TERM... -> facts containing every term, in name order
  local files=() f term keep
  shopt -s nullglob
  for f in knowledge/facts/*.md; do
    keep=1
    for term in "$@"; do
      if ! grep -qiF -- "$term" "$f"; then
        keep=0
        break
      fi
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

parse_limit() {
  local LC_ALL=C raw="$1"
  [[ $raw =~ ^[0-9]+$ ]] || die 2 "bad limit: $1"
  raw="${raw#"${raw%%[!0]*}"}"
  [ "${#raw}" -le 9 ] || die 2 "bad limit: $1"
  printf '%s' "${raw:-0}"
}

print_tagged() { # print_tagged "slug: first" -> tagged line, capped at 200 chars
  local slug="${1%%: *}" tag out="$1"
  # Slugs can come from the remote semantic service: never build a path from a bad one.
  valid_slug "$slug" || return 0
  tag="$(fact_scope "knowledge/facts/$slug.md" 2>/dev/null)" || tag=""
  if valid_scope "$tag"; then out="$slug [${tag#project:}]: ${1#*: }"; fi
  if [ "${#out}" -gt 200 ]; then out="${out:0:197}..."; fi
  printf '%s\n' "$out"
}

print_matches() { # print_matches RANKED -> the current scope's facts first, up to --limit
  local i slug line lines=() shown=() rest=()
  if [ -z "$1" ]; then
    printf 'knowledge-remember: no fact matches\n' >&2
    return 0
  fi
  mapfile -t lines <<<"$1"
  if [ -n "$scope" ]; then
    for i in "${!lines[@]}"; do
      slug="${lines[i]%%: *}"
      if [ "$(fact_scope "knowledge/facts/$slug.md" 2>/dev/null)" = "$scope" ]; then
        shown+=("${lines[i]}")
      elif [ "$limit_set" -eq 1 ] || [ "$i" -lt 20 ]; then
        rest+=("${lines[i]}")
      fi
    done
    shown+=("${rest[@]}")
  else
    shown=("${lines[@]}")
  fi
  if { [ -z "$scope" ] || [ "$limit_set" -eq 1 ]; } && [ "$limit" -gt 0 ]; then shown=("${shown[@]:0:limit}"); fi
  for line in "${shown[@]}"; do print_tagged "$line"; done
}

cmd_search() {
  local keyword_only=0 scope="" selector="" project limit=20 limit_set=0 kw sem out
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
      --limit)
        [ "$limit_set" -eq 0 ] || die 2 "use --limit only once"
        [ "$#" -ge 2 ] || die 2 "$1 needs a value"
        limit="$(parse_limit "$2")"
        limit_set=1
        shift 2
        ;;
      *) break ;;
    esac
  done
  if [[ -z $selector ]]; then
    project="$(project_of "$caller_dir")"
    if valid_project "$project"; then scope="project:$project"; fi
  fi
  [ "$#" -ge 1 ] || die 2 "usage: knowledge-remember search [--keyword] [--scope KIND:NAME | --project NAME | --all] [--limit N] TERM..."
  kw="$(mktemp)"
  sem="$(mktemp)"
  trap 'rm -f "$kw" "$sem"' EXIT
  keyword_search "$@" >"$kw"
  if [ "$keyword_only" -eq 0 ] && jq -e '.semantic.enabled' <<<"$settings" >/dev/null && ! semantic_search "$@" >"$sem"; then
    printf 'knowledge-remember: semantic search unavailable; using keyword results\n' >&2
    : >"$sem"
  fi
  if [ -s "$sem" ]; then out="$(fuse "$kw" "$sem")"; else out="$(<"$kw")"; fi
  rm -f "$kw" "$sem"
  trap - EXIT
  print_matches "$out"
}

collect_index_files() { # SCOPE -> appends valid fact files in C order to caller's files
  local LC_ALL=C f slug
  shopt -s nullglob
  for f in knowledge/facts/*.md; do
    slug="${f#knowledge/facts/}"
    if ! [ -f "$f" ] || ! valid_slug "${slug%.md}"; then continue; fi
    [ -z "$1" ] || [ "$(fact_scope "$f" 2>/dev/null)" = "$1" ] || continue
    files+=("$f")
  done
}

cmd_index() {
  local scope="" selector="" limit=25 limit_set=0 line files=() total
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --scope | --project)
        [[ -z $selector ]] || die 2 "use only one scope selector: $selector and $1"
        [ "$#" -ge 2 ] || die 2 "$1 needs a value"
        selector="$1"
        scope="$(selected_scope "$1" "$2")"
        shift 2
        ;;
      --all)
        [ "$limit_set" -eq 0 ] || die 2 "use only one of --all or --limit"
        limit_set=1
        limit=0
        shift
        ;;
      --limit)
        [ "$limit_set" -eq 0 ] || die 2 "use only one of --all or --limit"
        [ "$#" -ge 2 ] || die 2 "$1 needs a value"
        limit="$(parse_limit "$2")"
        limit_set=1
        shift 2
        ;;
      *) die 2 "usage: knowledge-remember index [--scope KIND:NAME | --project NAME] [--limit N | --all]" ;;
    esac
  done
  collect_index_files "$scope"
  total="${#files[@]}"
  [ "$total" -gt 0 ] || return 0
  if [ "$limit" -gt 0 ] && [ "$total" -gt "$limit" ]; then files=("${files[@]:0:limit}"); fi
  list_facts "${files[@]}" | while IFS= read -r line; do print_tagged "$line"; done
  if [ "$limit" -gt 0 ] && [ "$total" -gt "$limit" ]; then
    printf '... showing %d of %d facts%s (filter with --project NAME or --scope KIND:NAME, or pass --all / --limit 0)\n' \
      "$limit" "$total" "${scope:+ in $scope}"
  fi
}

cmd_show() {
  [ "$#" -eq 1 ] || die 2 "usage: knowledge-remember show SLUG"
  require_slug "$1"
  [ -f "knowledge/facts/$1.md" ] || die 1 "no fact named $1"
  cat "knowledge/facts/$1.md"
}
