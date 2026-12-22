# shellcheck shell=bash
# Identify the selected worktree and coordinate cooperating client writers.

# shellcheck source=knowledge-sync/lib/git-net.sh
. "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/git-net.sh"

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

ak_git_lock_matches() {
  local identity
  [[ /dev/fd/9 -ef "$1" ]] && return 0
  # Darwin's /dev/fd entries describe devices. BSD stat without a path uses fstat on stdin.
  [[ $OSTYPE == darwin* ]] && identity="$(/usr/bin/stat -f '%d:%i' 2>/dev/null <&9)" &&
    [[ $identity == "$(/usr/bin/stat -Lf '%d:%i' "$1")" ]]
}

ak_git_lock() {
  # Homebrew flock rejects -w 0. Both implementations support -n.
  local lock="$1/knowledge.lock" options=(-n)
  if [[ ${3-} != inherit ]] || ! ak_git_lock_matches "$lock"; then
    exec 9>>"$lock" || return 1
    [[ $2 == 0 ]] || options=(-w "$2")
  fi
  flock -E 75 "${options[@]}" 9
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
