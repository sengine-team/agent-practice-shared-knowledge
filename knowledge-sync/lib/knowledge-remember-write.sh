# shellcheck shell=bash
# Validate facts and proposals, commit their changes, and request a sync.

find_lib() { # find_lib NAME -> prints path of the first existing candidate
  local c
  for c in "$here/../../knowledge-server/lib/$1" "$here/../lib/$1" "$here/$1"; do
    if [ -f "$c" ]; then
      printf '%s\n' "$c"
      return 0
    fi
  done
  die 1 "cannot find $1"
}

# shellcheck source=/dev/null
. "$(find_lib agent-paths.sh)"
# shellcheck source=/dev/null
. "$(find_lib fact-check.sh)"
# shellcheck source=/dev/null
. "$(find_lib secret-scan.sh)"
# shellcheck source=/dev/null
. "$(find_lib proposal.sh)"

host="$(jq -r '.host' <<<"$settings")"
branch="$(jq -r '.branch' <<<"$settings")"
sync_mode="$(jq -r '.sync.mode' <<<"$settings")"
today="$(date +%F)"

writer() { # writer [NAME] -> the writer name, or die
  local w="${1:-${KNOWLEDGE_WRITER:-${VAULT_WRITER:-}}}"
  [ -n "$w" ] || die 2 "use --writer or set KNOWLEDGE_WRITER (agent:claude, agent:codex or agent:grok)"
  [[ "$w" =~ ^[a-z]+:[a-z0-9-]+$ ]] || die 2 "writer must look like agent:claude, got: $w"
  [ "$w" != me ] || die 2 "agents never write as me"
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

ready() { # ready: the checkout can take a commit
  [ "$(git symbolic-ref -q --short HEAD)" = "$branch" ] || die 1 "$repo is not on $branch"
  git rev-parse --verify -q HEAD >/dev/null || die 1 "$repo has no initial commit. Run agent-knowledge setup."
}

lock() { # lock: hold the sync lock on fd 9
  local git_dir
  git_dir="$(git rev-parse --git-dir)"
  exec 9>>"$git_dir/knowledge.lock"
  flock -w "${KNOWLEDGE_LOCK_WAIT:-30}" 9 || die 1 "the sync lock is busy; try again"
}

commit_one() { # commit_one PATH MESSAGE TMPFILE: move TMPFILE to PATH and commit only PATH
  local path="$1" msg="$2" tmp="$3" status=A
  [ -e "$path" ] && status=M
  agent_path_allowed "$status" "$path" || die 1 "agents may not write $path"
  if [ -n "$(git status --porcelain -- "$path")" ]; then
    die 1 "$path has uncommitted changes; commit or remove them first"
  fi
  mv "$tmp" "$path"
  chmod 0644 "$path"
  if ! { git add -- "$path" && git -c user.useConfigOnly=true commit -q -m "$msg" -- "$path"; }; then
    git reset -q -- "$path" 2>/dev/null || true
    if [ "$status" = A ]; then rm -f "$path"; else git checkout -q -- "$path" || true; fi
    die 1 "git commit failed for $path; the checkout is as it was"
  fi
  printf '%s\n' "$path"
}

maybe_sync() { # maybe_sync ENABLED: release the write lock before the optional push
  local sync="$here/knowledge-sync" rc=0 commit config_file remote
  local args=(--repo "$repo" --branch "$branch")
  commit="$(git rev-parse HEAD)"
  exec 9>&-
  [[ $1 == 1 && $sync_mode == on-write ]] || return 0
  remote="$(jq -r '.sync.remote' <<<"$settings")"
  args+=(--remote "$remote")
  if jq -e '.config_exists' <<<"$settings" >/dev/null; then
    config_file="$(jq -r '.config_path' <<<"$settings")"
    args+=(--config "$config_file")
  fi
  [ -x "$sync" ] || sync="$(command -v knowledge-sync || true)"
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

cmd_fact() {
  local slug="" machine="$host" source="" update=0 sync=1 writer_arg="" w body path tmp msg reason
  local project="" project_set=0 no_project=0
  [ "$#" -ge 1 ] || die 2 "usage: knowledge-remember fact SLUG [--machine HOST] [--source TEXT] [--project NAME | --no-project] [--update] <BODY"
  slug="$1"
  shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --machine)
        [ "$#" -ge 2 ] || die 2 "--machine needs a host"
        machine="$2"
        shift 2
        ;;
      --source)
        [ "$#" -ge 2 ] || die 2 "--source needs text"
        source="$2"
        shift 2
        ;;
      --project)
        [ "$#" -ge 2 ] || die 2 "--project needs a name"
        project="$2"
        project_set=1
        shift 2
        ;;
      --no-project)
        no_project=1
        shift
        ;;
      --update)
        update=1
        shift
        ;;
      --writer)
        [ -n "${2-}" ] || die 2 "--writer needs a name"
        writer_arg="$2"
        shift 2
        ;;
      --no-sync)
        sync=0
        shift
        ;;
      *) die 2 "unknown option: $1" ;;
    esac
  done
  valid_slug "$slug" || die 2 "slug must be lowercase letters, digits and dashes: $slug"
  if [ "$project_set" -eq 1 ] && [ "$no_project" -eq 1 ]; then
    die 2 "--project and --no-project cannot be used together"
  fi
  if [ "$project_set" -eq 1 ] && [ "$project" = . ]; then
    project="$(project_of "$caller_dir")"
    [ -n "$project" ] || die 2 "--project . needs a git work tree; $caller_dir is not in one"
  fi
  if [ "$project_set" -eq 1 ]; then
    valid_project "$project" || die 2 "bad project name: $project"
  fi
  [[ "$machine" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || die 2 "bad machine name: $machine"
  w="$(writer "$writer_arg")"
  body="$(read_body)"
  path="knowledge/facts/$slug.md"
  lock
  ready
  [[ ! -L $path ]] || die 1 "$path must not be a symlink"
  if [ -e "$path" ] && [ "$update" -eq 0 ]; then
    die 1 "$path exists: $(first_body_line "$path"). Check it, then rerun with --update"
  fi
  if [ ! -e "$path" ] && [ "$update" -eq 1 ]; then
    die 1 "$path does not exist; drop --update"
  fi
  if [ "$update" -eq 1 ] && [ "$project_set" -eq 0 ] && [ "$no_project" -eq 0 ]; then
    project="$(fact_project "$path")"
    project_set=1
    [ -z "$project" ] || valid_project "$project" || die 1 "$path has a bad project: $project"
  fi
  tmp="$(mktemp "knowledge/facts/.knowledge-remember.XXXXXX")"
  trap 'rm -f "$tmp"' EXIT
  {
    printf -- '---\nkind: fact\nmachine: %s\nchecked: %s\nwriter: %s\n' "$machine" "$today" "$w"
    [ "$no_project" -eq 1 ] || [ -z "$project" ] || printf 'project: %s\n' "$project"
    [ -z "$source" ] || printf 'source: %s\n' "$(one_line "$source")"
    printf -- '---\n%s\n' "$body"
  } >"$tmp"
  reason="$(fact_check "$tmp")" || die 1 "invalid fact: $reason"
  reason="$(secret_scan "$tmp" "$path")" || die 1 "refused: $reason"
  msg="Fact: $(first_body_line "$tmp" | cut -c1-72)"
  commit_one "$path" "$msg" "$tmp"
  trap - EXIT
  maybe_sync "$sync"
}

commit_proposal() { # commit_proposal PATH MESSAGE TMPFILE [CASE...]: preserve unrelated staging
  local path="$1" msg="$2" tmp="$3" index case_path
  shift 3
  [ -z "$(git status --porcelain -- "$path")" ] || die 1 "$path has uncommitted changes"
  index="$(mktemp "$(git rev-parse --git-dir)/knowledge-proposal-index.XXXXXX")"
  # An isolated index keeps both unrelated staging and caller-staged cases intact on failure.
  if ! GIT_INDEX_FILE="$index" git read-tree HEAD; then
    rm -f "$index"
    die 1 "cannot prepare the proposal commit"
  fi
  mv "$tmp" "$path"
  chmod 0644 "$path"
  if ! GIT_INDEX_FILE="$index" git add -- "$path" "$@"; then
    rm -f "$index" "$path"
    die 1 "git add failed for $path; cases and staging are unchanged"
  fi
  for case_path in "$@"; do
    if [[ "$(GIT_INDEX_FILE="$index" git ls-files --stage -- "$case_path")" != '100644 '* ]]; then
      rm -f "$index" "$path"
      die 2 "case $case_path must have Git mode 100644"
    fi
  done
  if ! GIT_INDEX_FILE="$index" git -c user.useConfigOnly=true commit -q -m "$msg"; then
    rm -f "$index" "$path"
    die 1 "git commit failed for $path; cases and staging are unchanged"
  fi
  rm -f "$index"
  git reset -q -- "$path" "$@"
  printf '%s\n' "$path"
}

cmd_propose() {
  local slug="" target="" onboarding=false session="unrecorded" sync=1 writer_arg="" id body path tmp h w reason
  local cases=()
  [ "$#" -ge 1 ] || die 2 "usage: knowledge-remember propose SLUG --target TARGET [--case PATH]... <SECTIONS"
  slug="$1"
  shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --target)
        [ "$#" -ge 2 ] || die 2 "--target needs a value"
        target="$2"
        shift 2
        ;;
      --case)
        [ "$#" -ge 2 ] || die 2 "--case needs a path"
        cases+=("$2")
        shift 2
        ;;
      --onboarding)
        onboarding=true
        shift
        ;;
      --session)
        [ "$#" -ge 2 ] || die 2 "--session needs text"
        session="$(one_line "$2")"
        shift 2
        ;;
      --writer)
        [ -n "${2-}" ] || die 2 "--writer needs a name"
        writer_arg="$2"
        shift 2
        ;;
      --no-sync)
        sync=0
        shift
        ;;
      *) die 2 "unknown option: $1" ;;
    esac
  done
  valid_slug "$slug" || die 2 "slug must be lowercase letters, digits and dashes: $slug"
  proposal_target_allowed "$target" || die 2 "target must be agents/AGENTS.md, agents/machines/<host>.md, agents/projects/<file>.md, knowledge/decisions/<slug>.md or skill:<repo-path>:<file>"
  if [ "${#cases[@]}" -eq 0 ] && [ "$onboarding" = false ]; then
    die 2 "name at least one --case agents/cases/<slug>.md, or pass --onboarding"
  fi
  w="$(writer "$writer_arg")"
  body="$(read_body)"
  for h in Change Failure Cause Risk 'Case results'; do
    grep -qx "## $h" <<<"$body" || die 1 "the proposal needs a ## $h section"
  done
  if [[ "$target" == skill:* ]] && ! grep -qx '## Decision' <<<"$body"; then
    die 1 "a skill: proposal needs a ## Decision section"
  fi
  id="$(date +%Y%m%d)-$host-$slug"
  path="knowledge/inbox/$id.md"
  lock
  ready
  for h in "${cases[@]}"; do
    [[ "$h" =~ ^agents/cases/[A-Za-z0-9][A-Za-z0-9._-]*\.md$ ]] || die 2 "case $h must be a file under agents/cases/"
    [ -f "$h" ] || die 1 "case $h does not exist; add it under agents/cases/ first"
    [ "$(readlink -f -- "$h")" = "$(pwd -P)/$h" ] || die 2 "case $h must not use symlinks"
    if git cat-file -e "HEAD:$h" 2>/dev/null; then
      git diff --quiet HEAD -- "$h" || die 2 "case $h has changes; agents may only add cases"
    fi
    reason="$(secret_scan "$h" "$h")" || die 1 "refused: $reason"
  done
  [[ ! -e $path && ! -L $path ]] || die 1 "$path already exists"
  [[ ! -L knowledge/inbox ]] || die 1 'knowledge/inbox must be a local directory'
  mkdir -p -- knowledge/inbox
  tmp="$(mktemp "knowledge/inbox/.knowledge-remember.XXXXXX")"
  trap 'rm -f "$tmp" "$tmp.diff" "$tmp.err"' EXIT
  {
    printf -- '---\nkind: proposal\nid: %s\ntarget: %s\nmachine: %s\ndate: %s\n' "$id" "$target" "$host" "$today"
    printf 'session: %s\nwriter: %s\nonboarding: %s\n' "$session" "$w" "$onboarding"
    if [ "${#cases[@]}" -eq 0 ]; then
      printf 'cases: []\n'
    else
      printf 'cases: [%s]\n' "$(
        IFS=,
        printf '%s' "${cases[*]}" | sed 's/,/, /g'
      )"
    fi
    printf -- '---\n%s\n' "$body"
  } >"$tmp"
  if [[ "$target" == skill:* ]]; then
    [ -n "$(proposal_section "$tmp" Decision)" ] || die 2 'a skill: proposal needs text under ## Decision'
  else
    # Require a closed fence; proposal_diff reads the same block during approval.
    proposal_section "$tmp" Change | awk '
      /^```diff$/ { opened = 1; next }
      opened && /^```$/ { closed = 1; exit }
      END { exit !closed }
    ' || die 2 '## Change needs a closed fenced diff block'
    proposal_diff "$tmp" >"$tmp.diff"
    reason="$(proposal_diff_problem "$tmp.diff" "$target")" || die 2 "$reason"
    if ! git apply --check -p1 "$tmp.diff" 2>"$tmp.err"; then
      die 2 "## Change diff does not apply to $target; refresh it against the current repo"
    fi
    if ! git diff --quiet HEAD -- "$target"; then
      die 2 "target $target has uncommitted changes; commit or remove them first"
    fi
  fi
  reason="$(secret_scan "$tmp" "$path")" || die 1 "refused: $reason"
  commit_proposal "$path" "Proposal: $id" "$tmp" "${cases[@]}"
  rm -f "$tmp.diff" "$tmp.err"
  trap - EXIT
  maybe_sync "$sync"
}
