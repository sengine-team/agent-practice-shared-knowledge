# shellcheck shell=bash
# Synchronize a selected branch. Managed mode supplies recovery and completion hooks.

sync_push() {
  local head="$1"
  shift
  LC_ALL=C ak_git_net git -c "remote.$remote.mirror=false" push --porcelain --no-follow-tags \
    "$@" -- "$remote" "$head:$branch_ref"
}

sync_retryable_push() {
  grep -Eiq '^!.*(\[rejected\].*\((non-fast-forward|fetch first|stale info)\)|\[remote rejected\].*\((failed to update ref|incorrect old value provided)\))' <<<"$1"
}

# Read the destination through the configured push transport, without updating refs or running a hook.
sync_verify_push_tip() {
  local head="$1" output
  [[ $fetch_url != "$push_url" ]] || return 0
  if ! output="$(sync_push "$head" --dry-run --no-verify 2>&1)" ||
    ! grep -Fqx -- $'=\t'"$head:$branch_ref"$'\t[up to date]' <<<"$output"; then
    ak_git_report_remote_output <<<"$output"
    die "could not confirm $branch at the push destination for $remote matches the fetched tip"
  fi
  sync_require_unchanged "$head"
}

# A remote that has main where master is selected, or the reverse, renamed its default branch.
# Say how to follow it; the selected branch is a setting, so the sync does not switch on its own.
sync_require_branch_not_renamed() {
  local other
  case "$branch" in main) other=master ;; master) other=main ;; *) return 0 ;; esac
  grep -Fqx -- "refs/heads/$other" <<<"$(cut -f2 <<<"$1")" || return 0
  die "$remote has $other but no $branch, so its default branch was renamed. In $repo run git branch -m $branch $other, then agent-knowledge setup --branch $other"
}

# A failed fetch can mean an empty hosted remote. Check both URLs before attempting to seed it.
sync_require_empty_remote() {
  local fetch_output="$1" refs
  if ! refs="$(ak_git_net git ls-remote --refs -- "$remote" 2>&1)"; then
    ak_git_report_remote_output <<<"$refs"
    die "cannot reach $remote"
  fi
  if grep -Fqx -- "$branch_ref" <<<"$(cut -f2 <<<"$refs")"; then
    ak_git_report_remote_output <<<"$fetch_output"
    die "could not fetch $branch from $remote"
  fi
  sync_require_branch_not_renamed "$refs"
  [[ $transport != managed ]] || die "$remote has no $branch; the server operator must seed it"
  [[ -z $refs ]] || die "$remote has other refs but no $branch; select its branch or adopt its checkout"
  if [[ $fetch_url == "$push_url" ]]; then return 0; fi
  if ! refs="$(ak_git_net git ls-remote --refs -- "$push_url" 2>&1)"; then
    ak_git_report_remote_output <<<"$refs"
    die "could not confirm that the push destination is empty"
  fi
  [[ -z $refs ]] || die "the push destination has refs; select or adopt its checkout"
}

sync_merge_hosted() {
  local upstream="$1" output
  if output="$(GIT_MERGE_AUTOEDIT=no git -c merge.autostash=false merge -q --ff --no-edit --no-overwrite-ignore "$upstream" 2>&1)"; then
    return 0
  fi
  if [[ -e "$(git rev-parse --git-path MERGE_HEAD)" ]]; then
    git merge --abort || die "could not abort merge; the original commits are still in the checkout"
  fi
  ak_git_report_remote_output <<<"$output"
  die "could not merge $remote/$branch; local commits kept"
}

sync_finish() {
  if [[ $transport == managed ]]; then sync_managed_finish; fi
  return "$1"
}

sync_run() {
  local attempt start upstream head fetch_output push_output='' recovered=0
  for ((attempt = 1; attempt <= 3 + recovered; attempt++)); do
    start="$(git rev-parse HEAD)"
    if ! fetch_output="$(ak_git_net git fetch -q --no-tags --refmap= -- "$remote" "+$branch_ref:$remote_ref" 2>&1)"; then
      sync_require_empty_remote "$fetch_output"
      sync_require_unchanged "$start"
      if push_output="$(sync_push "$start" "--force-with-lease=$branch_ref:" 2>&1)"; then
        sync_finish "$recovered"
        return "$?"
      fi
      if sync_retryable_push "$push_output"; then continue; fi
      ak_git_report_remote_output <<<"$push_output"
      die "could not publish $branch to $remote"
    fi

    upstream="$(git rev-parse --verify "$remote_ref^{commit}")" || die "cannot identify $remote/$branch"
    sync_require_unchanged "$start"
    git merge-base "$start" "$upstream" >/dev/null ||
      die "$remote/$branch has unrelated history; adopt its checkout or select a different remote"
    if [[ $transport == hosted ]]; then
      sync_merge_hosted "$upstream"
    else
      sync_managed_rebase "$start" "$upstream" "$recovered"
    fi

    head="$(git rev-parse HEAD)"
    sync_require_unchanged "$head"
    if git merge-base --is-ancestor "$head" "$upstream"; then
      sync_verify_push_tip "$head"
    elif ! push_output="$(sync_push "$head" 2>&1)"; then
      if sync_retryable_push "$push_output"; then continue; fi
      ak_git_report_remote_output <<<"$push_output"
      # The server could not check the push. Recovery would set good commits aside, so stop; the
      # next run tries again. Only a line that starts this way counts: pushed text can quote it.
      if [[ $transport == managed ]] && grep -q '^remote: knowledge: server problem: ' <<<"$push_output"; then
        die "the server could not check the push to $remote/$branch; local commits kept"
      fi
      if [[ $transport == managed ]] && grep -q '^remote: knowledge: ' <<<"$push_output"; then
        sync_managed_recover hook "server rejected a push" "$head" "$upstream" "$recovered" "$push_output"
        recovered=1
        continue
      fi
      die "push failed for $remote/$branch"
    fi
    sync_finish "$recovered"
    return "$?"
  done
  ak_git_report_remote_output <<<"$push_output"
  die "$branch kept moving; retry knowledge-sync"
}
