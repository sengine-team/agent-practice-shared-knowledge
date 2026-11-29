#!/usr/bin/env bash
# Raise an alert for the operator after a managed sync failure.

# knowledge_alert ID TITLE BODY
# Uses the update-rollout alert store when a rollout checkout is known, else notify-send, else
# stderr. Never fails the caller. The checkout is ROLLOUT_DIR, else the repo's git config
# knowledge.rolloutDir, which the install records: the timer and the SessionStart hook pass no
# environment. The store keeps one alert per ID and the rollout notifier shows it once, with a
# click that starts an agent; notify-send shows a new notification on every call.
# Rollout runs as plain python3 -I, like its own bin/rollout, so neither uv nor a venv is needed.
knowledge_alert() {
  local id="${1-}" title="${2-}" body="${3-}" dir="${ROLLOUT_DIR:-}"
  [ -n "$dir" ] || dir="$(git config --local --get knowledge.rolloutDir 2>/dev/null || true)"
  if [ -n "$dir" ] && [ -f "$dir/rollout/cli.py" ] && command -v python3 >/dev/null 2>&1; then
    if python3 -I -c '
import sys
sys.path.insert(0, sys.argv[1])
from rollout.cli import _open_store
_open_store().raise_alert(sys.argv[2], "conflict", sys.argv[3], sys.argv[4])
' "$dir" "$id" "$title" "$body" >/dev/null 2>&1; then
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
