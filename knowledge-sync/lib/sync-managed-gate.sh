# shellcheck shell=bash
# Decide which local commits managed recovery may replay.

sync_managed_blob_allowed() {
  local commit="$1" path="$2" fact_dir='knowledge/facts/'
  git cat-file blob "$commit:$path" >"$tmp/blob" || return 1
  if grep -Iq . "$tmp/blob"; then
    secret_scan "$tmp/blob" "$path" >/dev/null || return 1
  fi
  if [[ $path == "$fact_dir"* && $path == *.md ]]; then
    fact_check "$tmp/blob" >/dev/null || return 1
  fi
}

sync_managed_commit_allowed() {
  local commit="$1" author="$2" committer="$3" header status path any=false
  [[ "$(git log -1 --format='%ae%n%ce' "$commit")" == "$author"$'\n'"$committer" ]] || return 1
  agent_commit_violation "$commit" >/dev/null && agent_diff "$commit" >"$tmp/diff" || return 1
  while IFS= read -r -d '' header; do
    any=true
    status="${header##* }"
    IFS= read -r -d '' path || return 1
    # A rename or copy lists its source and then its destination; check the destination.
    if [[ $status == [RC]* ]]; then IFS= read -r -d '' path || return 1; fi
    [[ $status == D* ]] && continue
    sync_managed_blob_allowed "$commit" "$path" || return 1
  done <"$tmp/diff"
  [[ $any == true ]]
}

# Rebase and reset can overwrite ignored files. Check every untracked path against the target.
sync_managed_untracked_blocker() {
  local path parent slash='/'
  git ls-files -z --others >"$tmp/untracked" || return 1
  while IFS= read -r -d '' path; do
    if git cat-file -e "$1:$path" 2>/dev/null; then
      printf '%s\n' "$path"
      return 0
    fi
    parent="$path"
    while [[ $parent == *"$slash"* ]]; do
      parent="${parent%"$slash"*}"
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
