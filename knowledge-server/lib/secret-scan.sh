#!/usr/bin/env bash
# Refuse text that looks like a credential. Sourced by the pre-receive hook and knowledge-remember.
# Keep recognized credentials out of managed repositories and their optional mirrors.

# Each entry is NAME<TAB>ERE. Matching is case-sensitive except where the ERE says otherwise.
# Keep the patterns specific: a false positive blocks a push.
SECRET_PATTERNS=(
  $'private key\t-----BEGIN ([A-Z]+ )*PRIVATE KEY-----'
  $'GitHub token\t(^|[^A-Za-z0-9_])gh[pousr]_[A-Za-z0-9]{36,}'
  $'GitHub token\t(^|[^A-Za-z0-9_])github_pat_[A-Za-z0-9_]{22,}'
  $'Anthropic key\t(^|[^A-Za-z0-9_])sk-ant-[A-Za-z0-9_-]{20,}'
  $'OpenAI key\t(^|[^A-Za-z0-9_])sk-(proj-)?[A-Za-z0-9_-]{32,}'
  $'xAI key\t(^|[^A-Za-z0-9_])xai-[A-Za-z0-9]{40,}'
  $'AWS access key\t(^|[^A-Za-z0-9])(AKIA|ASIA)[0-9A-Z]{16}([^A-Za-z0-9]|$)'
  $'Google API key\t(^|[^A-Za-z0-9_])AIza[0-9A-Za-z_-]{35}'
  $'Slack token\t(^|[^A-Za-z0-9_])xox[abprs]-[A-Za-z0-9-]{10,}'
  $'GitLab token\t(^|[^A-Za-z0-9_])glpat-[A-Za-z0-9_-]{20,}'
  $'Tailscale key\t(^|[^A-Za-z0-9_])tskey-[a-z]+-[A-Za-z0-9]{10,}'
  $'password or token assignment\t(^|[^A-Za-z0-9_])([Pp][Aa][Ss][Ss][Ww][Oo][Rr][Dd]|[Pp][Aa][Ss][Ss][Ww][Dd]|[Ss][Ee][Cc][Rr][Ee][Tt]|[Tt][Oo][Kk][Ee][Nn]|[Aa][Pp][Ii]_?[Kk][Ee][Yy])["\x27]?[[:space:]]*[:=][[:space:]]*["\x27]?[A-Za-z0-9/+_.-]{16,}'
)

# Each file is read twice. The C locale reads every byte, so a NUL or a broken encoding hides nothing.
# The UTF-8 locale also counts wide spaces as [[:space:]] and accented letters in A-Z ranges.
SECRET_LOCALES=(C en_US.UTF-8)

# secret_scan FILE [LABEL]
# Prints "LABEL:LINE: looks like a NAME" and returns 1 on a match, 0 if clean, 2 and why if unscannable.
# Binary files too (grep -a). Never prints the match, so a secret reaches no log or terminal.
secret_scan() {
  local file="${1:?file}" label="${2:-$1}" entry name ere line rc locale
  # A missing locale would silently read as C and let through what the second pass catches.
  [ "$(LC_ALL="${SECRET_LOCALES[1]}" locale charmap)" = UTF-8 ] ||
    { printf 'cannot scan %s: the locale %s is not installed\n' "$label" "${SECRET_LOCALES[1]}"; return 2; }
  for entry in "${SECRET_PATTERNS[@]}"; do
    name="${entry%%$'\t'*}"
    ere="${entry#*$'\t'}"
    for locale in "${SECRET_LOCALES[@]}"; do
      rc=0
      LC_ALL="$locale" grep -a -q -E -e "$ere" -- "$file" || rc=$?
      [ "$rc" != 1 ] || continue
      [ "$rc" = 0 ] || { printf 'cannot scan %s: grep failed with status %d\n' "$label" "$rc"; return 2; }
      line="$(LC_ALL="$locale" grep -a -n -o -E -m1 -e "$ere" -- "$file" | cut -d: -f1)"
      printf '%s:%s: looks like a %s\n' "$label" "${line%%$'\n'*}" "$name"
      return 1
    done
  done
  return 0
}
