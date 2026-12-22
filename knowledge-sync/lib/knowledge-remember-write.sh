# shellcheck shell=bash
# Check write arguments, lock the checkout, and request sync after a commit.

find_lib() { # find_lib NAME -> prints path of the first existing candidate
  local c
  for c in "$here/../../knowledge-server/lib/$1" "$here/../../knowledge-triage/lib/$1" "$here/../lib/$1" "$here/$1"; do
    if [ -f "$c" ]; then
      printf '%s\n' "$c"
      return 0
    fi
  done
  die 1 "cannot find $1"
}

# shellcheck source=knowledge-server/lib/secret-scan.sh
. "$(find_lib secret-scan.sh)"
# shellcheck source=knowledge-sync/lib/git-checkout.sh
. "$here/../lib/git-checkout.sh"

host="$(jq -r '.host' <<<"$settings")"
branch="$(jq -r '.branch' <<<"$settings")"
sync_mode="$(jq -r '.sync.mode' <<<"$settings")"
today="$(date +%F)"

# The CLI dispatches one write command per process. Both commands use the same option parser.
declare -A write_options=()
declare -a write_cases=()

writer() { # writer [NAME] -> the writer name, or die
  local w="${1:-${KNOWLEDGE_WRITER:-${VAULT_WRITER:-}}}"
  [ -n "$w" ] || die 2 "use --writer or set KNOWLEDGE_WRITER (agent:claude, agent:codex or agent:grok)"
  [[ "$w" =~ ^[a-z]+:[a-z0-9-]+$ ]] || die 2 "writer must look like agent:claude, got: $w"
  printf '%s\n' "$w"
}

one_line() { # one_line TEXT -> TEXT with newlines and tabs flattened to spaces
  local s="${1//$'\n'/ }"
  printf '%s' "${s//$'\t'/ }"
}

read_body() { # read_body -> stdin with outer blank lines trimmed; dies on empty
  local body
  body="$(cat)"
  body="$(printf '%s\n' "$body" | sed -e '/[^[:space:]]/,$!d')"
  [ -n "$body" ] || die 2 "the body on stdin is empty"
  printf '%s\n' "$body"
}

write_lock_held=0
write_lock_dir=

release_write_lock() { # Drop the lock taken by begin_write. Safe to call twice.
  local rc=0
  [ "$write_lock_held" -eq 1 ] || return 0
  if [ -n "$write_lock_dir" ]; then
    rmdir -- "$write_lock_dir" || rc=$?
    write_lock_dir=
  fi
  exec 9>&-
  write_lock_held=0
  return "$rc"
}

begin_write() { # Hold the same lock as knowledge-sync until the commit is complete.
  local git_dir wait deadline
  git_dir="$(git rev-parse --git-dir)"
  wait="${KNOWLEDGE_LOCK_WAIT:-30}"
  write_lock_held=1
  if command -v flock >/dev/null 2>&1; then
    ak_git_lock "$git_dir" "$wait" || die 1 "the sync lock is busy; try again"
  else
    # Git Bash has no flock. A private directory is the exclusion until one is installed.
    # Record the directory only after this process creates it, so a timeout cannot
    # remove the directory another writer still holds.
    deadline=$((SECONDS + wait))
    while ! mkdir -- "$git_dir/knowledge.lock.d" 2>/dev/null; do
      [ "$SECONDS" -lt "$deadline" ] || die 1 "the sync lock is busy; try again"
      sleep 0.2
    done
    write_lock_dir="$git_dir/knowledge.lock.d"
  fi
  if ak_git_operation_active; then die 1 "a Git operation is already in progress in $repo"; fi
  [ "$(git symbolic-ref -q --short HEAD)" = "$branch" ] || die 1 "$repo is not on $branch"
  git rev-parse --verify -q HEAD >/dev/null || die 1 "$repo has no initial commit. Run agent-knowledge setup."
}

maybe_sync() { # maybe_sync NO_SYNC: release the write lock before the optional push
  local sync="$here/knowledge-sync" rc=0 commit config_file remote
  local args=(--repo "$repo" --branch "$branch")
  commit="$(git rev-parse HEAD)"
  release_write_lock || printf 'knowledge-remember: could not release the write lock\n' >&2
  [[ $1 == 0 && $sync_mode == on-write ]] || return 0
  remote="$(jq -r '.sync.remote' <<<"$settings")"
  args+=(--remote "$remote")
  if jq -e '.config_exists' <<<"$settings" >/dev/null; then
    config_file="$(jq -r '.config_path' <<<"$settings")"
    args+=(--config "$config_file")
  fi
  if [ ! -x "$sync" ]; then
    sync="$(command -v knowledge-sync)" || sync=""
  fi
  if [ -z "$sync" ]; then
    printf 'knowledge-remember: knowledge-sync was not found.\n' >&2
    rc=127
  else
    "$sync" "${args[@]}" >/dev/null 2>&1 || rc=$?
  fi
  if [ "$rc" -ne 0 ]; then
    {
      printf 'knowledge-remember: local commit %s saved. Sync exited %d. Retry with:' "$commit" "$rc"
      printf ' %q' knowledge-sync "${args[@]}"
      printf '\n'
    } >&2
  fi
}

check_value_option() {
  local kind="$1" option="$2" value_description
  case "$kind:$option" in
    *:--writer)
      [[ -n ${3-} ]] || die 2 "--writer needs a name"
      return 0
      ;;
    fact:--machine) value_description='a host' ;;
    fact:--source | propose:--session | propose:--failure | propose:--cause | propose:--risk | propose:--case-results) value_description='text' ;;
    fact:--scope) value_description='KIND:NAME' ;;
    fact:--project) value_description='a name' ;;
    propose:--target) value_description='a value' ;;
    propose:--case | propose:--from-file) value_description='a path' ;;
    *) die 2 "unknown option: $option" ;;
  esac
  [ "$#" -ge 3 ] || die 2 "$option needs $value_description"
}

parse_write_options() { # parse_write_options KIND [FLAG...]
  local kind="$1" option selector=""
  shift
  while [ "$#" -gt 0 ]; do
    option="$1"
    shift
    case "$option" in
      --scope | --project | --no-scope | --no-project)
        [[ -z $selector ]] || die 2 "use only one scope selector: $selector and $option"
        selector="$option"
        ;;
    esac
    case "$kind:$option" in
      *:--no-sync | fact:--update | fact:--no-project | fact:--no-scope | fact:--fail-on-dup | fact:--no-dedup | propose:--onboarding | propose:--scaffold)
        write_options[$option]=1
        ;;
      *)
        check_value_option "$kind" "$option" "$@"
        if [ "$option" = --case ]; then
          write_cases+=("$1")
        else
          write_options[$option]="$1"
        fi
        shift
        ;;
    esac
  done
}

check_write_slug() {
  valid_slug "$1" || die 2 "slug must be lowercase letters, digits and dashes: $1"
}

refuse_secrets() { # FILE DESTINATION
  local reason
  reason="$(secret_scan "$1" "$2")" || die 1 "refused: $reason"
}

publish_write_file() { # TEMPFILE DESTINATION
  chmod 0644 "$1" || return "$?"
  mv -T -- "$1" "$2"
}
