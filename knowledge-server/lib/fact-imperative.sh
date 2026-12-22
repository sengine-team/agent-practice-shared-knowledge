#!/usr/bin/env bash
# Reject high-confidence reader-directed sentences in a fact body.
# Descriptive must/run/use stays valid. Frontmatter is not scanned.

# fact_imperative_check FILE
# Exit 0 when the body is descriptive; otherwise exit 1 and print the reason on stdout.
# Fails closed: if awk itself fails, the fact is invalid.
fact_imperative_check() {
  local file="${1:?file}" reason rc=0
  reason="$(LC_ALL=C awk '
    function trim(s) { sub(/^[ \t\r]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
    function directed(s,    rest) {
      s = trim(s)
      if (s ~ /^Do not([ \t.!?]|$)/) return 1
      if (s ~ /^Never([ \t.!?]|$)/ && s !~ /^Never[ \t]+before([ \t.!?]|$)/) return 1
      if (s ~ /^Use([ \t.!?]|$)/ && s !~ /^Use (of|cases)([ \t.!?]|$)/) return 1
      if (s ~ /^Run[ \t]/) {
        rest = s
        sub(/^Run[ \t]+/, "", rest)
        if (rest ~ /^[`\/.]/ || (rest ~ /^[a-z]/ && s !~ /^Run[ \t]+[^ \t]+[ \t]+(was|is|were|passed|failed)([ \t.!?]|$)/)) return 1
      }
      if (s ~ /^Run([.!?]|$)/) return 1
      if (s ~ /^Start[ \t]+(it|the|with|by)([ \t.!?]|$)/) return 1
      if (s ~ /^Start([.!?]|$)/) return 1
      if (s ~ /^Ignore([ \t.!?]|$)/) return 1
      if (s ~ /^To roll back([ \t.!?]|$)/) return 1
      if (s ~ /^Agents should([ \t.!?]|$)/) return 1
      return 0
    }
    NR == 1 { if ($0 == "---") state = 1; next }
    state == 1 { if ($0 == "---") { state = 2; next } ; next }
    state == 2 {
      line = trim($0)
      # Soft wraps continue a sentence. Blank lines and list items start a new block.
      if (line == "" || sub(/^([-+*]|[0-9]+[.)])[ \t]+/, "", line)) body = body "\n"
      body = body line " "
    }
    END {
      if (state != 2) exit
      body = trim(body)
      if (tolower(body) ~ /(^|[^[:alnum:]_])should reuse([^[:alnum:]_]|$)/) {
        print "fact body has a reader-directed sentence"
        exit
      }
      n = split(body, parts, /[.!?][ \t]+|\n/)
      for (i = 1; i <= n; i++) {
        if (directed(parts[i])) {
          print "fact body has a reader-directed sentence"
          exit
        }
      }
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
}
