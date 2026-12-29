#!/usr/bin/env bash
require_root_settings() {
  local path="$1" metadata uid mode
  local parent="${path%/*}"
  # Check parents first so an unprivileged account cannot replace the next component.
  if [[ "$path" != / ]]; then require_root_settings "${parent:-/}"; fi
  if [[ -L "$path" ]] || ! metadata="$(stat -c '%u %a' -- "$path")" ||
    ! read -r uid mode <<<"$metadata" || [[ "$uid" != 0 || ! "$mode" =~ ^[0-7]{3,4}$ ]] ||
    (((8#$mode & 8#022) != 0)); then
    fail "--config and its parent directories must be root-owned and writable only by root: $path"
  fi
}

# Read operator settings as data and validate them before any installation writes.
# Populates the named installer settings, including defaults for omitted keys.
read_server_settings() {
  local file="$1" line name value fingerprint='SHA256:[A-Za-z0-9+/]{43}'
  local -A seen_settings=()
  user=knowledge-git
  home=/var/lib/knowledge-git
  repo_name=knowledge.git
  branch=main
  owner_email=""
  agent_email=""
  approver_email=""
  owner_requires_pin=false
  owner_fingerprints=""
  allowed_from=""
  approver_from=""
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in '' | '#'*) continue ;; esac
    [[ "$line" == *=* ]] || fail "expected a name=value setting in $file"
    name="${line%%=*}"
    value="${line#*=}"
    case "$name" in
      repo) repo_name="$value" ;;
      user | home | branch | owner_email | agent_email | approver_email | owner_requires_pin | owner_fingerprints | allowed_from | approver_from)
        printf -v "$name" '%s' "$value"
        ;;
      *) fail "unknown setting in $file: $name" ;;
    esac
    [ -z "${seen_settings[$name]-}" ] || fail "$name is set more than once in $file"
    seen_settings[$name]=1
  done <"$file"

  [[ -z "$owner_fingerprints" || "$owner_fingerprints" =~ ^$fingerprint(,$fingerprint)*$ ]] ||
    fail "owner_fingerprints needs comma-separated OpenSSH SHA256 fingerprints"
  validate_server_settings
}

# Give the agent and approver the owner's email when they have none, and check all three. Its fail
# must end the run, so call it as a plain statement.
complete_email_settings() {
  local email_pattern='^[^[:space:]@<>]+@[^[:space:]@<>]+$'
  [[ "$owner_email" =~ $email_pattern ]] || fail "owner_email must be a Git commit email"
  agent_email="${agent_email:-$owner_email}"
  approver_email="${approver_email:-$owner_email}"
  [[ "$agent_email" =~ $email_pattern ]] || fail "invalid agent_email"
  [[ "$approver_email" =~ $email_pattern ]] || fail "invalid approver_email"
}

validate_server_settings() {
  local addresses
  [[ "$user" =~ ^[a-z_][a-z0-9_-]*$ && "$user" != root ]] || fail "invalid service account name"
  [[ "$home" =~ ^(/[A-Za-z0-9._-]+)+$ ]] || fail "home must be an absolute path"
  case "$home/" in */./* | */../*) fail "home cannot contain . or .. components" ;; esac
  [[ "$repo_name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*[.]git$ ]] || fail "repo must be a basename ending in .git"
  case "$branch" in -* | HEAD | @ | conflict/*) fail "invalid managed branch" ;; esac
  git check-ref-format "refs/heads/$branch" || fail "invalid managed branch"
  complete_email_settings
  case "$owner_requires_pin" in true | false) ;; *) fail "owner_requires_pin must be true or false" ;; esac
  addresses='^[0-9a-fA-F.:/]+(,[0-9a-fA-F.:/]+)*$'
  [[ -z "$allowed_from" || "$allowed_from" =~ $addresses ]] || fail "allowed_from needs IP addresses or CIDRs"
  [[ -z "$approver_from" || "$approver_from" =~ $addresses ]] || fail "approver_from needs IP addresses or CIDRs"
}
