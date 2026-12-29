# shellcheck shell=bash
# Serialize review writes with sync and publish one verified child of the fetched tip.

review_sync() {
  if [[ $transport == managed && $mode != off ]]; then
    KNOWLEDGE_SYNC_LOCKED="${1:-0}" "$here/knowledge-sync" --config "$config" --repo "$repo" >&2 ||
      die 2 "knowledge-sync could not complete; retry after reviewing its output"
  fi
}

review_prepare() {
  [[ $transport == managed && $mode != off ]] ||
    die 2 "approval and rejection require managed sync (manual or on-write)"
  local git_dir wait="${KNOWLEDGE_LOCK_WAIT:-30}" head upstream
  [[ $wait =~ ^[0-9]+$ ]] || wait=30
  git_dir="$(git rev-parse --absolute-git-dir)" || die 2 "cannot identify the Git directory"
  ak_git_lock "$git_dir" "$wait" || {
    if [[ $? != 75 ]]; then die 2 "could not lock $repo"; fi
    die 2 "another knowledge-sync or knowledge-review is running in $repo; nothing changed, try again"
  }
  review_sync 1
  head="$(git rev-parse --verify HEAD)" || die 1 "cannot identify the current commit"
  upstream="$(git rev-parse --verify "$remote_ref")" || die 1 "sync must fetch $remote/$branch first"
  [[ $head == "$upstream" ]] || die 1 "local commits remain outside $remote/$branch; sync them first"
  ak_git_head_matches "$branch_ref" "$head" || die 1 "the checkout changed during sync"
  ak_git_tree_clean || die 1 "the working tree changed during sync"
  if ! git var GIT_AUTHOR_IDENT >/dev/null || ! git var GIT_COMMITTER_IDENT >/dev/null; then
    die 1 "configure the Git author and committer before reviewing"
  fi
}

review_restore_paths() {
  local before="$1"
  shift
  ak_git_head_matches "$branch_ref" "$before" ||
    die 1 "the checkout changed during review; review files were left in place"
  git restore --source="$before" --staged --worktree -- "$@" ||
    die 1 "could not restore the review files"
}

review_commit() {
  local message="$1" before="$2"
  shift 2
  if ! git commit -q --only -m "$message" -- "$@"; then
    review_restore_paths "$before" "$@"
    die 1 "could not commit the review"
  fi
}

review_push() {
  local -a push=(-c "remote.$remote.mirror=false" push --no-follow-tags
    "--force-with-lease=$branch_ref:$2" -- "$remote" "$1:$branch_ref")
  if [[ -n ${KNOWLEDGE_OWNER_SSH:-} ]]; then
    GIT_SSH_COMMAND="$KNOWLEDGE_OWNER_SSH" ak_git_net git "${push[@]}"
  else
    ak_git_net git "${push[@]}"
  fi
}

review_drop_commit() {
  local before="$1" review_head="$2"
  ak_git_head_matches "$branch_ref" "$review_head" ||
    die 1 "the checkout changed during review; the local commits were kept"
  git reset -q --keep "$before" ||
    die 1 "could not restore $before; the review commit is still local"
}

review_publish() {
  local before="$1" tree="$2" diff="${3-}" header="${4-}" head
  head="$(git rev-parse HEAD)"
  if ! ak_git_head_matches "$branch_ref" "$head" ||
    [[ "$(git rev-parse HEAD^)" != "$before" || "$(git rev-parse HEAD^{tree})" != "$tree" ]]; then
    die 1 "the checkout changed during review; the local commits were kept"
  fi
  if [[ "$(git rev-parse "$remote_ref")" != "$before" ]]; then
    review_drop_commit "$before" "$head"
    die 1 "the review is not based directly on $remote/$branch; sync and retry"
  fi
  if [[ -n $diff ]]; then
    printf '%s\n' "$header" >&2
    cat -- "$diff" >&2
  fi
  # Shown as it arrives, for a touch prompt, and kept to read the server's own lines from.
  local log rc=0 cause
  log="$(mktemp)" || log=/dev/null
  review_push "$head" "$before" 2>&1 | ak_git_report_remote_output 2>&1 | tee "$log" >&2 || rc=${PIPESTATUS[0]}
  cause="$(sed -n '/^remote: knowledge: server problem: /{s///;s/^your commit is fine, try again later: //;s/ *$//p;q}' "$log")"
  [ "$log" = /dev/null ] || rm -f "$log"
  [ "$rc" -ne 0 ] || return 0
  review_drop_commit "$before" "$head"
  [ -z "$cause" ] || die 1 "push failed because the server could not check it, local commit dropped: $cause"
  die 1 "push failed, local commit dropped; sync to confirm the remote state"
}
