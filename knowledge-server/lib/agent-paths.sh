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
        knowledge/facts/* | knowledge/inbox/* | agents/cases/*) return 0 ;;
      esac
      ;;
    M)
      case "$path" in
        knowledge/facts/* | knowledge/inbox/*) return 0 ;;
      esac
      ;;
  esac
  return 1
}
