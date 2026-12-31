# shellcheck shell=bash
# Fact lookup, local search indexing, and fusion with semantic search results.

_AWK_FACT_HELPERS='
function trim(s) { sub(/^[ \t\r]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
function valid_scope(s, i, k, n) { i = index(s, ":"); if (i < 2) return 0; k = substr(s, 1, i - 1); n = substr(s, i + 1); return length(n) >= 1 && length(n) <= 100 && k !~ /[^abcdefghijklmnopqrstuvwxyz]/ && substr(n, 1, 1) !~ /[^ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_]/ && n !~ /[^ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-]/ }
function fmt_tag(slug, sc, first, tag, out) { if (valid_scope(sc)) { tag = sc; sub(/^project:/, "", tag); out = slug " [" tag "]: " first } else out = slug ": " first; return length(out) > 200 ? substr(out, 1, 197) "..." : out }
function read_meta(f, want_first, line, ln, fm, closed, sc, sc_n, tmp, _a) {
  ln = 0; fm = 0; closed = 0; sc = ""; sc_n = 0; meta_first = ""
  while ((getline line < f) > 0) {
    ln++; sub(/\r$/, "", line)
    if (ln == 1 && line == "---") { fm = 1; continue }
    if (fm) { if (line == "---") { fm = 0; closed = 1; if (!want_first) break; continue }; if (line ~ /^project:/) { tmp = line; sub(/^project:/, "", tmp); sc = "project:" trim(tmp); sc_n++ } else if (line ~ /^scope:/) { tmp = line; sub(/^scope:/, "", tmp); sc = trim(tmp); sc_n++ }; continue }
    if (!want_first) break; if (split(line, _a) > 0) { meta_first = line; break }
  }
  close(f); meta_scope = (sc_n > 1 || (sc_n && (!closed || sc == ""))) ? "" : sc
}'

list_facts() { # list_facts FILE... -> "SLUG: first body line" per file
  [ "$#" -gt 0 ] || return 0
  awk "$_AWK_FACT_HELPERS"' BEGIN { for (i = 1; i < ARGC; i++) { f = ARGV[i]; s = f; sub(/^.*\//, "", s); sub(/\.md$/, "", s); read_meta(f, 1); printf "%s: %s\n", s, meta_first }; exit }' "$@"
}

sql_quote() { printf "'%s'" "${1//\'/\'\'}"; }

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

_awk_fts_sql() {
  LC_ALL=C awk -v sq="'" '
    function q(s) { gsub(sq, sq sq, s); return sq s sq }
    function reset() { ln = 0; fm = 0; body = ""; hb = 0; first = ""; hf = 0 }
    function feed(line, _a) { ln++; sub(/\r$/, "", line); if (ln == 1 && line == "---") { fm = 1; return }; if (fm) { if (line == "---") fm = 0; return }; body = hb ? body "\n" line : line; hb = 1; if (!hf && split(line, _a) > 0) { first = line; hf = 1 } }
    function emit(file, slug, spaced) { sub(/\n+$/, "", body); slug = file; sub(/\.md$/, "", slug); spaced = slug; gsub(/-/, " ", spaced); printf "insert into facts values (%s, %s, %s);\n", q(spaced), q(body), q(slug ": " first) }
    BEGIN {
      if (ARGC > 1) { for (i = 1; i < ARGC; i++) { f = ARGV[i]; file = f; sub(/^.*\//, "", file); reset(); while ((getline line < f) > 0) feed(line); close(f); emit(file) }; exit }
      while ((getline hdr) > 0) {
        sp1 = index(hdr, " "); type = substr(hdr, 1, sp1 - 1); rest = substr(hdr, sp1 + 1); sp2 = index(rest, " "); size = substr(rest, 1, sp2 - 1) + 0; file = substr(rest, sp2 + 1)
        if (type != "blob" || !sp1 || !sp2) exit 1; reset(); rem = size; need_lf = (size == 0)
        while (rem > 0) { if ((getline line) <= 0) exit 1; len = length(line); if (rem > len) { rem -= len + 1; if (rem == 0) need_lf = 1 } else rem = 0; feed(line) }
        if (need_lf && (getline _lf) <= 0) exit 1; emit(file)
      }
    }' "$@"
}

write_search_index_facts() { # COMMIT (empty for the current working files)
  local head="$1" f mode object file files=()
  if [[ -n $head ]]; then
    # Read immutable blobs so working files can never leak into a commit's cache.
    git ls-tree -rz --format='%(objectmode) %(objectname) %(path)' "$head" -- knowledge/facts/ |
      while IFS=' ' read -r -d '' mode object f; do
        file="${f#knowledge/facts/}"
        [[ $mode == 100* && $file == *.md && $file != .* && $file != */* ]] || continue
        [[ $file != *$'\n'* && $file != *$'\r'* ]] || return 1
        printf '%s %s\n' "$object" "$file"
      done | git cat-file --batch='%(objecttype) %(objectsize) %(rest)' | _awk_fts_sql
  else
    shopt -s nullglob
    for f in knowledge/facts/*.md; do [[ -f $f ]] && files+=("$f"); done
    [ "${#files[@]}" -eq 0 ] || _awk_fts_sql "${files[@]}"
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
  [ "${#files[@]}" -eq 0 ] || list_facts "${files[@]}"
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

print_matches() { # print_matches RANKED -> the current scope's facts first, up to --limit
  if [ -z "$1" ]; then
    printf 'knowledge-remember: no fact matches\n' >&2
    return 0
  fi
  awk -v scope="$scope" -v limit="$limit" -v limit_set="$limit_set" "$_AWK_FACT_HELPERS"'
    function valid_slug(s) { return length(s) >= 1 && length(s) <= 80 && substr(s, 1, 1) !~ /[^abcdefghijklmnopqrstuvwxyz0123456789]/ && s !~ /[^abcdefghijklmnopqrstuvwxyz0123456789-]/ }
    { sep = index($0, ": "); slug = sep > 0 ? substr($0, 1, sep - 1) : $0; rests[NR] = sep > 0 ? substr($0, sep + 2) : $0; slugs[NR] = slug; ok = valid_slug(slug); valid[NR] = ok; if (ok) { read_meta("knowledge/facts/" slug ".md", 0); tags[NR] = meta_scope } else tags[NR] = "" }
    END {
      n = 0
      if (scope != "") { for (i = 1; i <= NR; i++) if (valid[i] && tags[i] == scope) shown[++n] = i; for (i = 1; i <= NR; i++) if (!(valid[i] && tags[i] == scope) && (limit_set == 1 || i <= 20)) shown[++n] = i } else for (i = 1; i <= NR; i++) shown[++n] = i
      if ((scope == "" || limit_set == 1) && limit > 0 && n > limit) n = limit
      for (k = 1; k <= n; k++) { i = shown[k]; if (valid[i]) print fmt_tag(slugs[i], tags[i], rests[i]) }
    }' <<<"$1"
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

collect_index_files() { # appends valid fact files in C order to caller's files
  local LC_ALL=C f slug
  shopt -s nullglob
  for f in knowledge/facts/*.md; do
    slug="${f#knowledge/facts/}"
    if [ -f "$f" ] && valid_slug "${slug%.md}"; then files+=("$f"); fi
  done
}

cmd_index() {
  local scope="" selector="" limit=25 limit_set=0 files=()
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
  collect_index_files
  [ "${#files[@]}" -gt 0 ] || return 0
  awk -v filter="$scope" -v limit="$limit" "$_AWK_FACT_HELPERS"'
    BEGIN {
      total = 0
      for (i = 1; i < ARGC; i++) {
        if (filter == "" && limit > 0 && total >= limit) { total += ARGC - i; break }
        f = ARGV[i]; want = (limit == 0 || total < limit); read_meta(f, want); if (filter != "" && meta_scope != filter) continue
        total++; if (want) { slug = f; sub(/^.*\//, "", slug); sub(/\.md$/, "", slug); print fmt_tag(slug, meta_scope, meta_first) }
      }
      if (limit > 0 && total > limit) printf "... showing %d of %d facts%s (filter with --project NAME or --scope KIND:NAME, or pass --all / --limit 0)\n", limit, total, (filter != "" ? " in " filter : "")
      exit
    }' "${files[@]}"
}

cmd_show() {
  [ "$#" -eq 1 ] || die 2 "usage: knowledge-remember show SLUG"
  require_slug "$1"
  [ -f "knowledge/facts/$1.md" ] || die 1 "no fact named $1"
  cat "knowledge/facts/$1.md"
}
