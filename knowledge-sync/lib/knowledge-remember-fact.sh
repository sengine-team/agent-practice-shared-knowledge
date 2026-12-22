# shellcheck shell=bash
# Fact creation and update rules, including the project's optional tag.

# shellcheck source=knowledge-server/lib/agent-paths.sh
. "$(find_lib agent-paths.sh)"
# shellcheck source=knowledge-server/lib/fact-check.sh
. "$(find_lib fact-check.sh)"
# shellcheck source=knowledge-triage/lib/fact-dedup.sh
. "$(find_lib fact-dedup.sh)"

resolve_fact_project() {
  local project="$1"
  if [ "$project" = . ]; then
    project="$(project_of "$caller_dir")"
    [ -n "$project" ] || die 2 "--project . needs a git work tree; $caller_dir is not in one"
  fi
  selected_scope --project "$project"
}

check_fact_destination() {
  local path="$1" update="$2"
  [[ ! -L $path ]] || die 1 "$path must not be a symlink"
  if [ -e "$path" ]; then
    [ "$update" -eq 1 ] || die 1 "$path exists: $(first_body_line "$path"). Check it, then rerun with --update"
    [ -f "$path" ] || die 1 "$path must be a regular file"
    git cat-file -e "HEAD:$path" 2>/dev/null || die 1 "$path is not tracked in HEAD; cannot update it"
    # Git status can hide unstaged changes to paths marked assume-unchanged or skip-worktree.
    [[ "$(git ls-files -v -- "$path")" == "H $path" ]] || die 1 "$path needs a normal tracked entry in the index"
  else
    [ "$update" -eq 0 ] || die 1 "$path does not exist; drop --update"
  fi
}

rollback_fact() {
  local path="$1" status="$2"
  local restored=1
  git reset -q -- "$path" 2>/dev/null || restored=0
  if [ "$status" = A ]; then
    rm -f -- "$path" || restored=0
  else
    git checkout -q -- "$path" || restored=0
  fi
  [ "$restored" -eq 1 ] || die 1 "git commit failed for $path; could not restore it completely"
}

commit_fact() { # commit_fact PATH MESSAGE TMPFILE: move TMPFILE to PATH and commit only PATH
  local path="$1" msg="$2" tmp="$3" status=A
  [ -e "$path" ] && status=M
  agent_path_allowed "$status" "$path" || die 1 "agents may not write $path"
  local changes
  changes="$(git status --porcelain --untracked-files=all -- "$path")"
  if [ -n "$changes" ]; then
    die 1 "$path has uncommitted changes; commit or remove them first"
  fi
  publish_write_file "$tmp" "$path"
  if ! { git add -- "$path" && ak_git_configured commit -q -m "$msg" -- "$path"; }; then
    rollback_fact "$path" "$status"
    die 1 "git commit failed for $path; the checkout is as it was"
  fi
  printf '%s\n' "$path"
}

cmd_fact() {
  [ "$#" -ge 1 ] || die 2 "usage: knowledge-remember fact SLUG [--machine HOST] [--source TEXT] [--scope KIND:NAME | --project NAME | --no-scope | --no-project] [--update] <BODY>"
  local slug="$1" scope="" w body path tmp reason
  shift
  parse_write_options fact "$@"
  check_write_slug "$slug"

  local machine_option=--machine
  local fact_machine="${write_options[$machine_option]-$host}" source="${write_options["--source"]-}"
  local update="${write_options["--update"]-0}"
  if [[ -v 'write_options[--project]' ]]; then
    scope="$(resolve_fact_project "${write_options["--project"]}")"
  elif [[ -v 'write_options[--scope]' ]]; then
    scope="$(selected_scope --scope "${write_options["--scope"]}")"
  fi
  [[ "$fact_machine" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || die 2 "bad machine name: $fact_machine"
  w="$(writer "${write_options["--writer"]-}")"
  body="$(read_body)"
  path="knowledge/facts/$slug.md"

  begin_write
  check_fact_destination "$path" "$update"
  if [[ $update == 1 ]]; then
    local previous
    previous="$(fact_scope "$path")" || die 1 "$path has invalid scope metadata"
    if [[ -z $scope && ! -v 'write_options[--no-scope]' ]]; then scope="$previous"; fi
    [[ -z $scope ]] || valid_scope "$scope" || die 1 "$path has a bad scope: $scope"
    if [[ -v 'write_options[--no-project]' && $scope == project:* ]]; then scope=""; fi
  elif [[ ! -v 'write_options[--no-dedup]' ]]; then
    fact_dedup_guard "$slug" "$body" "${write_options["--fail-on-dup"]-0}"
  fi

  tmp="$(mktemp "knowledge/facts/.knowledge-remember.XXXXXX")"
  trap 'rm -f -- "$tmp"' EXIT
  {
    printf -- '---\nkind: fact\nmachine: %s\nchecked: %s\nwriter: %s\n' "$fact_machine" "$today" "$w"
    [ -z "$scope" ] || printf 'scope: %s\n' "$scope"
    [ -z "$source" ] || printf 'source: %s\n' "$(one_line "$source")"
    printf -- '---\n%s\n' "$body"
  } >"$tmp"
  reason="$(fact_check "$tmp")" || die 1 "invalid fact: $reason"
  refuse_secrets "$tmp" "$path"
  commit_fact "$path" "Fact: $(first_body_line "$tmp" | cut -c1-72)" "$tmp"
  trap - EXIT
  maybe_sync "${write_options["--no-sync"]-0}"
}
