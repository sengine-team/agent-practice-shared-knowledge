#!/usr/bin/env bash
# Raise an alert for the owner. Sourced by knowledge-sync.

# knowledge_alert ID TITLE BODY
# Uses the rollout alert store when ROLLOUT_DIR is set and exists, else notify-send,
# else stderr. Never fails the caller.
knowledge_alert() {
  local id="${1-}" title="${2-}" body="${3-}"
  if [ -n "${ROLLOUT_DIR:-}" ] && [ -d "$ROLLOUT_DIR" ] && command -v uv >/dev/null 2>&1; then
    if uv run --project "$ROLLOUT_DIR" python -c '
import sys
from rollout.cli import _open_store
_open_store().raise_alert(sys.argv[1], "conflict", sys.argv[2], sys.argv[3])
' "$id" "$title" "$body" >/dev/null 2>&1; then
      return 0
    fi
  fi
  if command -v notify-send >/dev/null 2>&1 &&
    notify-send -a knowledge-sync "$title" "$body" >/dev/null 2>&1; then
    return 0
  fi
  printf 'knowledge-sync: %s: %s\n' "$title" "$body" >&2
  return 0
}
