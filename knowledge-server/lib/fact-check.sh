#!/usr/bin/env bash
# Validate a knowledge fact file.

# shellcheck source=knowledge-server/lib/fact-imperative.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fact-imperative.sh"

# fact_check FILE
# Exit 0 when valid; otherwise exit 1 and print the reason on stdout.
# Fails closed: if awk itself fails (unreadable or missing file), the fact is invalid.
fact_check() {
  local file="${1:?file}" reason rc=0
  reason="$(LC_ALL=C awk '
    function trim(s) { sub(/^[ \t\r]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
    NR == 1 { if ($0 != "---") { print "fact has no frontmatter"; bad = 1; exit } ; state = 1; next }
    state == 1 {
      if ($0 == "---") { state = 2; next }
      if ($0 ~ /^kind:/)    { v = $0; sub(/^kind:/, "", v);    kind = trim(v) }
      if ($0 ~ /^machine:/) { v = $0; sub(/^machine:/, "", v); machine = trim(v) }
      if ($0 ~ /^checked:/) { v = $0; sub(/^checked:/, "", v); checked = trim(v) }
      if ($0 ~ /^project:/) { v = $0; sub(/^project:/, "", v); project = trim(v); has_project++ }
      if ($0 ~ /^scope:/)   { v = $0; sub(/^scope:/, "", v); scope = trim(v); has_scope++ }
      next
    }
    state == 2 { n++; if (trim($0) != "") last = n }
    END {
      if (bad) exit
      if (state != 2) { print "fact frontmatter is not closed"; exit }
      if (kind != "fact") { print "fact needs kind: fact"; exit }
      if (machine == "") { print "fact needs a non-empty machine"; exit }
      if (checked !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/) { print "fact needs checked: YYYY-MM-DD"; exit }
      if (has_project > 1) { print "fact has more than one project line"; exit }
      if (has_scope && has_project) { print "fact has both scope and project"; exit }
      if (has_scope > 1) { print "fact has more than one scope line"; exit }
      if (has_scope && scope !~ /^[a-z]+:[A-Za-z0-9_][A-Za-z0-9._-]{0,99}$/) { print "fact scope must be KIND:NAME"; exit }
      if (has_project && project !~ /^[A-Za-z0-9_][A-Za-z0-9._-]{0,99}$/) { print "fact project must look like a repo directory name: " project; exit }
      if (last > 20) { print "fact body has " last " lines, at most 20 allowed"; exit }
    }
  ' "$file" 2>/dev/null)" || rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'cannot check %s: awk failed with status %d\n' "$file" "$rc"
    return 1
  fi
  if [ -n "$reason" ]; then
    printf '%s\n' "$reason"
    return 1
  fi
  fact_imperative_check "$file"
}
