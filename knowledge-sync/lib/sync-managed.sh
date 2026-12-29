# shellcheck shell=bash
# Managed-server recovery and the side effects that accompany it.

# shellcheck source=knowledge-sync/lib/sync-managed-gate.sh
. "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/sync-managed-gate.sh"

sync_managed_load_policy() {
  local dir name
  # shellcheck source=knowledge-sync/lib/alert.sh
  . "$here/../lib/alert.sh"
  for dir in "$here/../../knowledge-server/lib" "$here/../lib" "$here"; do
    [[ ! -f $dir/agent-paths.sh ]] || break
  done
  for name in agent-paths.sh fact-imperative.sh fact-check.sh secret-scan.sh; do
    [[ -f $dir/$name ]] || die "cannot find $name"
  done
  # shellcheck source=knowledge-server/lib/agent-paths.sh
  . "$dir/agent-paths.sh"
  # shellcheck source=knowledge-server/lib/fact-check.sh
  . "$dir/fact-check.sh"
  # shellcheck source=knowledge-server/lib/secret-scan.sh
  . "$dir/secret-scan.sh"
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

# Quote NUL-separated names for a shell, without the first $1 characters of each.
sync_managed_quote() { while IFS= read -r -d ''; do printf '%q ' "${REPLY:$1}"; done; }

# A review that was killed midway leaves files that stop every later sync. Name them, once until
# the checkout is clean again. They may hold someone's edit, so only the operator clears them.
sync_managed_alert_unclean() {
  local tracked untracked fix root marker="$git_dir/knowledge-sync.unclean-alerted"
  printf -v root '%q' "$repo"
  [[ ! -e $marker ]] || return 0
  tracked="$(git status --porcelain -z --no-renames --untracked-files=no | sync_managed_quote 3)"
  untracked="$(git ls-files -z --others --exclude-standard -- knowledge agents | sync_managed_quote 0)"
  fix="To drop the changes: git -C $root restore --source=HEAD --staged --worktree -- $tracked"
  if [[ -z $tracked ]]; then fix="Commit, move or delete these files."; fi
  if [[ -n $untracked && -n $tracked ]]; then fix+=" Then move or delete the untracked files: $untracked"; fi
  knowledge_alert knowledge:sync-unclean "Knowledge sync on $host is stopped by uncommitted files" \
    "Files: $tracked$untracked. A review that was stopped midway, or an edit by hand, left them. Nothing was discarded, and nothing syncs until they are cleared. Look first: git -C $root diff HEAD. $fix" || return 0
  : >"$marker"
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
  if [[ -n ${unclean-} ]]; then
    if ((n >= 3)); then sync_managed_alert_unclean; fi
  elif ((n % 3 == 0)); then
    knowledge_alert knowledge:sync-stuck "Knowledge sync stuck on $host" "$1" || printf 'knowledge-sync: the alert is tried again after 3 more failed runs\n' >&2
  fi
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
  sync_conflict_queue "$original" "$reason" "$saved" # Before the reset, so a later failure cannot lose it.
  sync_require_unchanged "$original"
  sync_managed_require_safe_target "$upstream"
  git reset -q --keep "$upstream" ||
    die "local commits saved to $saved, but resetting to $remote/$branch failed; local commits kept"
  if [[ $mode == hook && $recovered == 0 ]]; then
    stats="$(sync_managed_replay "$commits" "$saved" "${author%%>*}" "${committer%%>*}")" || exit 2
  fi
  read -r picked skipped <<<"$stats"
  sync_conflict_queue "$original" "$reason" "$saved" " Kept $picked, set aside $skipped."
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
