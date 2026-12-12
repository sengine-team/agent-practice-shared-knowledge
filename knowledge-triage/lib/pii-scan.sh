# shellcheck shell=bash
# Refuse or flag personal identifiers (PII) that belong in the private vault, not shared facts.
# Never prints matched text so personal data does not leak into logs or triage reports.

PII_PATTERNS=(
  $'Social Security number\t(^|[^0-9-])[0-9]{3}-[0-9]{2}-[0-9]{4}([^0-9-]|$)'
  $'phone number\t(^|[^0-9+])(\\+1[-. ]?)?\\([0-9]{3}\\)[-. ]?[0-9]{3}[-. ]?[0-9]{4}([^0-9]|$)'
  $'phone number\t(^|[^0-9+])\\+1[-. ][0-9]{3}[-. ][0-9]{3}[-. ][0-9]{4}([^0-9]|$)'
  $'payment card number\t(^|[^0-9-])[0-9]{4}[- ][0-9]{4}[- ][0-9]{4}[- ][0-9]{4}([^0-9-]|$)'
  $'account or policy number\t(^|[^A-Za-z0-9_])([Aa][Cc][Cc][Oo][Uu][Nn][Tt]|[Pp][Oo][Ll][Ii][Cc][Yy]|[Rr][Oo][Uu][Tt][Ii][Nn][Gg]|[Pp][Aa][Ss][Ss][Pp][Oo][Rr][Tt])[[:space:]_-]*([Nn][Uu][Mm][Bb][Ee][Rr]|[Nn][Oo]\\.?|#|[Ii][Dd])[[:space:]]*[:=][[:space:]]*[A-Za-z0-9-]{4,}'
)

pii_scan_email_line() { # FILE -> first line number containing a non-example email, else empty
  LC_ALL=C awk '
    {
      s = $0
      sub(/\r$/, "", s)
      while (match(s, /[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/)) {
        addr = tolower(substr(s, RSTART, RLENGTH))
        dom = substr(addr, index(addr, "@") + 1)
        s = substr(s, RSTART + RLENGTH)
        if (dom == "example.com" || dom == "example.org" || dom == "example.net") continue
        if (dom ~ /\.(example|invalid|test|localhost)$/) continue
        if (dom == "users.noreply.github.com") continue
        print NR
        exit
      }
    }
  ' "$1" 2>/dev/null
}

# pii_scan FILE [LABEL]
# Prints "LABEL:LINE: looks like a NAME" for the first match and returns 1; returns 0 if clean.
pii_scan() {
  local file="${1:?file}" label="${2:-$1}" entry name ere line
  line="$(pii_scan_email_line "$file")"
  if [ -n "$line" ]; then
    printf '%s:%s: looks like an email address\n' "$label" "$line"
    return 1
  fi
  for entry in "${PII_PATTERNS[@]}"; do
    name="${entry%%$'\t'*}"
    ere="${entry#*$'\t'}"
    if line="$(grep -n -E -m1 -- "$ere" "$file" 2>/dev/null)"; then
      printf '%s:%s: looks like a %s\n' "$label" "${line%%:*}" "$name"
      return 1
    fi
  done
  return 0
}
