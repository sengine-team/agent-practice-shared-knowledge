# shellcheck shell=bash
# Identify the selected worktree and coordinate cooperating client writers.

ak_git_clear_checkout_env() {
  unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
}

ak_git_configured() (
  unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_AUTHOR_DATE GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL GIT_COMMITTER_DATE
  git -c user.useConfigOnly=true "$@"
)

ak_git_checkout_root() {
  local top checkout
  top="$(git -C "$1" rev-parse --show-toplevel 2>/dev/null)" || return 1
  checkout="$(cd -- "$1" && pwd -P)" || return 1
  [[ $top == "$checkout" ]]
}

ak_git_lock() {
  local lock="$1/knowledge.lock" wait="$2"
  if [[ ${3-} == inherit && /proc/self/fd/9 -ef "$lock" ]]; then
    flock -E 75 -n 9
  else
    exec 9>>"$lock" || return 1
    flock -E 75 -w "$wait" 9
  fi
}

ak_git_head_matches() {
  [[ "$(git symbolic-ref -q HEAD)" == "$1" && "$(git rev-parse HEAD)" == "$2" ]]
}

ak_git_tree_clean() {
  local changes
  changes="$(git status --porcelain --untracked-files=no)" && [[ -z $changes ]] &&
    changes="$(git status --porcelain --untracked-files=all -- knowledge agents)" && [[ -z $changes ]]
}

ak_git_operation_active() {
  local state path
  for state in rebase-merge rebase-apply sequencer MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD; do
    path="$(git rev-parse --git-path "$state")" || return 0
    [[ ! -e $path ]] || return 0
  done
  return 1
}

ak_git_net() {
  local limit="${KNOWLEDGE_NET_TIMEOUT:-120}"
  [[ $limit =~ ^[1-9][0-9]*$ ]] || limit=120
  timeout -k 5 "$limit" "$@"
}

ak_git_report_remote_output() {
  sed -uE 's|[[:alpha:]][[:alnum:]+.-]*://[^[:space:]]+|[remote URL]|g' >&2
}
