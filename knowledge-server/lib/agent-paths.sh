#!/usr/bin/env bash
# Which changes an agent may make on main. Sourced by the pre-receive hook and the sync client.

# agent_path_allowed STATUS PATH
# STATUS is a git diff-tree --name-status letter (A, M, D, R100, C75, ...).
# Returns 0 if an agent may make that change on main, else 1.
agent_path_allowed() {
  local status="${1-}" path="${2-}"
  [ -n "$status" ] && [ -n "$path" ] || return 1
  case "/$path/" in
    */../* | */./* | *//*) return 1 ;;
  esac
  case "${status:0:1}" in
    A)
      case "$path" in
        knowledge/facts/*.md | knowledge/inbox/* | agents/cases/*) return 0 ;;
      esac
      ;;
    M)
      case "$path" in
        knowledge/facts/*.md | knowledge/inbox/*) return 0 ;;
      esac
      ;;
  esac
  return 1
}

# agent_diff COMMIT: the commit's changes as the hook and the client both read them.
# Raw format, NUL separated, renames detected with -M only (no copy detection).
agent_diff() {
  git diff-tree --root -r -z --no-commit-id --raw -M "$1"
}

# agent_commit_violation COMMIT
# Prints why an agent may not push COMMIT to main and returns 1; returns 0 if it may.
# An agent may only add or modify regular files (mode 100644) at the paths agent_path_allowed
# accepts. Symlinks (120000), gitlinks (160000), executables (100755), renames, copies,
# deletions and merges are refused.
agent_commit_violation() {
  local c="$1" header status new_mode p1 parents
  parents="$(git rev-list --parents -n1 "$c")" || { printf 'cannot read commit %s\n' "${c:0:12}"; return 1; }
  # shellcheck disable=SC2086
  set -- $parents
  if [ "$#" -gt 2 ]; then
    printf 'commit %s is a merge; agents may not push merges to main\n' "${c:0:12}"
    return 1
  fi
  while IFS= read -r -d '' header; do
    # header: ":OLDMODE NEWMODE OLDSHA NEWSHA STATUS"
    read -r _ new_mode _ _ status <<<"${header#:}"
    case "${status:0:1}" in
      R | C)
        IFS= read -r -d '' p1
        printf 'agents may not rename or copy %s (commit %s)\n' "$p1" "${c:0:12}"
        return 1
        ;;
      *) IFS= read -r -d '' p1 ;;
    esac
    if ! agent_path_allowed "$status" "$p1"; then
      printf 'agents may not make change %s to %s (commit %s)\n' "$status" "$p1" "${c:0:12}"
      return 1
    fi
    if [ "$new_mode" != 100644 ]; then
      printf 'agents may only write regular files; %s has mode %s (commit %s)\n' "$p1" "$new_mode" "${c:0:12}"
      return 1
    fi
  done < <(agent_diff "$c")
  return 0
}
