#!/usr/bin/env bash
# Refuse text that looks like a credential. Sourced by pre-receive and knowledge-remember.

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

SECRET_LOCALES=(C en_US.UTF-8) _SECRET_LOCALE_OK="" _SECRET_GREP_ARGS=()
_secret_init() { local e; for e in "${SECRET_PATTERNS[@]}"; do _SECRET_GREP_ARGS+=(-e "${e#*$'\t'}"); done; }; _secret_init

secret_check_locale() {
  [ "${_SECRET_LOCALE_OK:-}" = "${SECRET_LOCALES[1]}" ] || { [ "$(LC_ALL="${SECRET_LOCALES[1]}" locale charmap)" = UTF-8 ] && _SECRET_LOCALE_OK="${SECRET_LOCALES[1]}"; }
}

_secret_grep() {
  local file="$1" label="$2" rc; shift 2
  for _secret_loc in "${SECRET_LOCALES[@]}"; do
    rc=0; LC_ALL="$_secret_loc" grep -a -q -E "$@" -- "$file" || rc=$?
    [ "$rc" != 1 ] || continue
    [ "$rc" = 0 ] && return 0
    printf 'cannot scan %s: grep failed with status %d\n' "$label" "$rc"; return 2
  done; return 1
}

# secret_scan FILE [LABEL] -> 0 clean, 1 match (never prints secret), 2 unscannable.
secret_scan() {
  local file="${1:?file}" label="${2:-$1}" entry name ere line rc _secret_loc=""
  secret_check_locale || { printf 'cannot scan %s: the locale %s is not installed\n' "$label" "${SECRET_LOCALES[1]}"; return 2; }
  rc=0; _secret_grep "$file" "$label" "${_SECRET_GREP_ARGS[@]}" || rc=$?
  [ "$rc" = 0 ] || return "$((rc == 1 ? 0 : rc))"
  for entry in "${SECRET_PATTERNS[@]}"; do
    name="${entry%%$'\t'*}" ere="${entry#*$'\t'}" rc=0
    _secret_grep "$file" "$label" -e "$ere" || rc=$?
    [ "$rc" != 1 ] || continue
    [ "$rc" = 0 ] || return "$rc"
    line="$(LC_ALL="$_secret_loc" grep -a -n -o -E -m1 -e "$ere" -- "$file" | cut -d: -f1)"
    printf '%s:%s: looks like a %s\n' "$label" "${line%%$'\n'*}" "$name"; return 1
  done; return 0
}
