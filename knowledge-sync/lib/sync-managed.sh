# shellcheck shell=bash
# Managed-server recovery and the side effects that accompany it.

sync_managed_load_policy() {
  local name candidate found
  # shellcheck source=knowledge-sync/lib/alert.sh
  . "$here/../lib/alert.sh"
  for name in agent-paths.sh fact-check.sh secret-scan.sh; do
    found=false
    for candidate in "$here/../../knowledge-server/lib/$name" "$here/../lib/$name" "$here/$name"; do
      if [[ -f $candidate ]]; then
        # shellcheck source=/dev/null
        . "$candidate"
        found=true
        break
      fi
    done
    [[ $found == true ]] || die "cannot find $name"
  done
}

sync_managed_finish() {
  local enabled changed
  if ! printf '0\n' >"$fail_count_file" 2>/dev/null; then
    printf 'knowledge-sync: could not clear the managed failure count\n' >&2
  fi
  enabled="$(git config --local --type=bool --get knowledge.regenerateInstructions)" || return 0
  [[ $enabled == true ]] || return 0
  changed="$(git diff --name-only "$start_head" HEAD -- agents/AGENTS.md "agents/machines/$host.md" knowledge/decisions/)" ||
    return 0
  [[ -n $changed ]] || return 0
  if command -v install-agent-instructions >/dev/null 2>&1; then
    KNOWLEDGE_REPO="$repo" KNOWLEDGE_UNATTENDED=1 install-agent-instructions ||
      printf 'knowledge-sync: install-agent-instructions failed\n' >&2
  fi
}

sync_managed_failure() {
  [[ -n $fail_count_file ]] || return 0
  local n=0
  if [[ -r $fail_count_file ]]; then
    read -r n <"$fail_count_file" || n=0
  fi
  [[ $n =~ ^[0-9]{1,9}$ ]] || n=0
  n=$((10#$n + 1))
  if ! printf '%s\n' "$n" >"$fail_count_file" 2>/dev/null; then
    printf 'knowledge-sync: could not record the managed failure count\n' >&2
  fi
  if ((n % 3 == 0)); then
    knowledge_alert knowledge:sync-stuck "Knowledge sync stuck on $host" "$1"
  fi
}

sync_managed_commit_allowed() {
  local commit="$1" author="$2" committer="$3" path any=false
  [[ "$(git log -1 --format='%ae%n%ce' "$commit")" == "$author"$'\n'"$committer" ]] || return 1
  agent_commit_violation "$commit" >/dev/null && agent_diff "$commit" >"$tmp/diff" || return 1
  while IFS= read -r -d '' _; do
    any=true
    IFS= read -r -d '' path || return 1
    git cat-file blob "$commit:$path" >"$tmp/blob" || return 1
    if grep -Iq . "$tmp/blob"; then secret_scan "$tmp/blob" "$path" >/dev/null || return 1; fi
    if [[ $path == knowledge/facts/*.md ]]; then fact_check "$tmp/blob" >/dev/null || return 1; fi
  done <"$tmp/diff"
  [[ $any == true ]]
}

# Rebase and reset can overwrite ignored files. Check every untracked path against the target.
sync_managed_untracked_blocker() {
  local path parent
  git ls-files -z --others >"$tmp/untracked" || return 1
  while IFS= read -r -d '' path; do
    if git cat-file -e "$1:$path" 2>/dev/null; then
      printf '%s\n' "$path"
      return 0
    fi
    parent="$path"
    while [[ $parent == */* ]]; do
      parent="${parent%/*}"
      if [[ "$(git cat-file -t "$1:$parent" 2>/dev/null)" == blob ]]; then
        printf '%s\n' "$path"
        return 0
      fi
    done
  done <"$tmp/untracked"
}

sync_managed_require_safe_target() {
  local blocker
  blocker="$(sync_managed_untracked_blocker "$1")" || die "could not inspect the untracked files"
  [[ -z $blocker ]] || die "untracked file $blocker would be overwritten by $remote/$branch"
}

sync_managed_replay() {
  local commits="$1" saved="$2" author="$3" committer="$4" commit picked=0 skipped=0
  while IFS= read -r commit; do
    [[ -n $commit ]] || continue
    if ! sync_managed_commit_allowed "$commit" "$author" "$committer"; then
      skipped=$((skipped + 1))
    elif ak_git_configured cherry-pick --allow-empty "$commit" >/dev/null 2>&1; then
      picked=$((picked + 1))
    else
      if ak_git_operation_active; then
        git cherry-pick --abort >/dev/null 2>&1 || die "could not abort cherry-pick; local commits are saved in $saved"
      fi
      skipped=$((skipped + 1))
    fi
  done <<<"$commits"
  printf '%d %d\n' "$picked" "$skipped"
}

sync_managed_local_only_rejection() {
  grep -Eq \
    -e '^remote: knowledge: commit [[:xdigit:]]{12} has (an unauthorized (author|committer) email for |(author|committer) .*, expected .+)' \
    -e '^remote: knowledge: commit [[:xdigit:]]{12}: .*\. (Remove|The repo mirrors to GitHub; remove) it and push again' <<<"$1"
}

sync_managed_recover() {
  local mode="$1" reason="$2" original="$3" upstream="$4" recovered="$5" rejection="${6-}"
  local saved ref commits output author committer stats="0 0" picked skipped
  sync_require_unchanged "$original"
  sync_managed_require_safe_target "$upstream"
  if [[ $mode == hook && $recovered == 0 ]]; then
    if ! author="$(ak_git_configured var GIT_AUTHOR_IDENT)" || ! committer="$(ak_git_configured var GIT_COMMITTER_IDENT)"; then
      die "configure the Git author and committer before replaying local commits"
    fi
    author="${author#*<}" committer="${committer#*<}"
  fi
  commits="$(git rev-list --reverse --no-merges "$upstream..$original")"
  saved="conflict/$host/$(date +%Y%m%d-%H%M%S)"
  if ((recovered)); then saved="$saved-2"; fi
  ref="refs/heads/$saved"
  if ! sync_managed_local_only_rejection "$rejection" &&
    ! output="$(LC_ALL=C ak_git_net git -c "remote.$remote.mirror=false" push -q --no-follow-tags \
      "--force-with-lease=$ref:" -- "$remote" "$original:$ref" 2>&1)"; then
    ak_git_report_remote_output <<<"$output"
    sync_managed_local_only_rejection "$output" || die "could not push a conflict branch; local commits kept"
    rejection="$output"
  fi
  if sync_managed_local_only_rejection "$rejection"; then
    ref="refs/knowledge-sync/conflict/$original"
    git update-ref "$ref" "$original" || die "could not save local commits in $ref; local commits kept"
    saved="$ref locally"
    printf 'knowledge-sync: saved the original commits locally in %s\n' "$ref" >&2
  else
    saved="$saved on the server"
  fi
  sync_require_unchanged "$original"
  sync_managed_require_safe_target "$upstream"
  git reset -q --keep "$upstream" ||
    die "local commits saved to $saved, but resetting to $remote/$branch failed; local commits kept"
  if [[ $mode == hook && $recovered == 0 ]]; then
    stats="$(sync_managed_replay "$commits" "$saved" "${author%%>*}" "${committer%%>*}")" || exit 2
  fi
  read -r picked skipped <<<"$stats"
  knowledge_alert "knowledge-sync-conflict-$host" "Knowledge sync on $host: $reason" \
    "Local commits were saved to $saved. Kept $picked, set aside $skipped. Review the saved commits by hand."
}

sync_managed_rebase() {
  local start="$1" upstream="$2" recovered="$3" output unmerged
  sync_managed_require_safe_target "$upstream"
  if output="$(ak_git_configured rebase -q --no-autostash "$upstream" 2>&1)"; then return 0; fi
  unmerged="$(git diff --name-only --diff-filter=U)" || die "could not inspect the failed rebase"
  if [[ -d $git_dir/rebase-merge || -d $git_dir/rebase-apply ]]; then
    git rebase --abort >/dev/null 2>&1 || die "could not abort rebase"
  fi
  # Only a rebase conflict in the unchanged checkout is eligible for automatic recovery.
  if [[ -n $unmerged ]]; then
    sync_managed_recover rebase "rebase conflict" "$start" "$upstream" "$recovered"
    sync_managed_finish
    exit 1
  fi
  ak_git_report_remote_output <<<"$output"
  die "could not rebase onto $remote/$branch; local commits kept"
}
