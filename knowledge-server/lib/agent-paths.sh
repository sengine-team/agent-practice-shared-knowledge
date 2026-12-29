#!/usr/bin/env bash
# Which changes an agent may make on main. Sourced by the pre-receive hook and the sync client.
# agents/ and knowledge/ follow agent_path_allowed; every other path is code, which agents may
# change freely by fast-forward.

# plain_path PATH: returns 0 if PATH is not empty and has no empty, "." or ".." part.
plain_path() {
  [[ -n $1 && /$1/ != *"/../"* && /$1/ != *"/./"* && /$1/ != *"//"* ]]
}

# agent_path_allowed STATUS PATH
# STATUS is a git diff-tree --name-status letter (A, M, D, R100, C75, ...).
# Returns 0 if an agent may make that change on main, else 1: add or change facts, proposals and
# files directly in knowledge/ (knowledge/README.md), or add cases. A knowledge/ file named like a
# folder there, in any case, is refused so it cannot shadow decisions/ or rejected/.
agent_path_allowed() {
  local status="${1-}" path="${2-}"
  [ -n "$status" ] && plain_path "$path" || return 1
  case "${status:0:1}" in
    A) [[ $path != agents/cases/* ]] || return 0 ;;
    M) ;;
    *) return 1 ;;
  esac
  case "$path" in
    knowledge/facts/*.md | knowledge/inbox/*) return 0 ;;
    knowledge/*/*) return 1 ;;
  esac
  case "${path,,}" in knowledge/decisions | knowledge/rejected | knowledge/facts | knowledge/inbox) return 1 ;; esac
  [[ $path == knowledge/?* ]]
}

# agent_code_path PATH
# Returns 0 if PATH is code: outside agents/ and knowledge/, which keep the rules above. The test
# ignores case, so Agents/ or KNOWLEDGE/ cannot stand in for the protected folders on a
# case-insensitive checkout. Code paths may be added, modified, deleted and renamed.
agent_code_path() {
  local path="${1-}" top
  plain_path "$path" || return 1
  top="${path%%/*}"
  case "${top,,}" in
    agents | knowledge) return 1 ;;
  esac
  return 0
}

# agent_diff COMMIT: the commit's changes as the hook and the client both read them.
# Raw format, NUL separated, renames detected with -M only (no copy detection).
agent_diff() {
  git diff-tree --root -r -z --no-commit-id --raw -M "$1"
}

# agent_commit_violation COMMIT
# Prints why an agent may not push COMMIT to main and returns 1, or 2 if it cannot tell; 0 if it may.
# Under agents/ and knowledge/ an agent may only add or modify regular files (mode 100644) at the
# paths agent_path_allowed accepts; renames, copies and deletions there are refused. Elsewhere,
# in code, an agent may add, modify, delete or rename regular and executable files (100644,
# 100755). Symlinks (120000), gitlinks (160000) and merges are refused everywhere.
agent_commit_violation() {
  local c="$1" header status new_mode p1 p2 parents list="${tmp:?}/agent-changes"
  parents="$(git rev-list --parents -n1 "$c")" || { printf 'cannot read commit %s\n' "${c:0:12}"; return 2; }
  # shellcheck disable=SC2086
  set -- $parents
  if [ "$#" -gt 2 ]; then
    printf 'commit %s is a merge; agents may not push merges to main\n' "${c:0:12}"
    return 1
  fi
  agent_diff "$c" >"$list" || { printf 'cannot read the changes of commit %s\n' "${c:0:12}"; return 2; }
  while IFS= read -r -d '' header; do
    # header: ":OLDMODE NEWMODE OLDSHA NEWSHA STATUS"
    read -r _ new_mode _ _ status <<<"${header#:}" || { printf 'cannot read a change of commit %s\n' "${c:0:12}"; return 2; }
    IFS= read -r -d '' p1
    case "${status:0:1}" in
      R | C)
        IFS= read -r -d '' p2
        if ! agent_code_path "$p1" || ! agent_code_path "$p2"; then
          printf 'agents may not rename or copy %s to %s (commit %s)\n' "$p1" "$p2" "${c:0:12}"
          return 1
        fi
        p1="$p2"
        ;;
      *)
        if ! agent_code_path "$p1" && ! agent_path_allowed "$status" "$p1"; then
          printf 'agents may not make change %s to %s (commit %s)\n' "$status" "$p1" "${c:0:12}"
          return 1
        fi
        ;;
    esac
    case "$new_mode" in
      100644) continue ;;
      100755 | 000000) ! agent_code_path "$p1" || continue ;;
    esac
    printf 'agents may only write regular files; %s has mode %s (commit %s)\n' "$p1" "$new_mode" "${c:0:12}"
    return 1
  done <"$list" || { printf 'cannot run the check of commit %s\n' "${c:0:12}"; return 2; }
  return 0
}
