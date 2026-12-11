#!/usr/bin/env bash
# Raise an alert for the operator after a managed sync failure.

# knowledge_alert ID TITLE BODY
# The optional hook receives ID, TITLE and BODY as separate arguments.
knowledge_alert() {
  local id="${1-}" title="${2-}" body="${3-}" hook="${KNOWLEDGE_ALERT_COMMAND:-}"
  if [ -z "$hook" ]; then
    hook="$(git config --local --get knowledge.alertCommand 2>/dev/null)" || hook=""
  fi
  if [ -n "$hook" ] && "$hook" "$id" "$title" "$body" >/dev/null 2>&1; then
    return 0
  fi
  if command -v notify-send >/dev/null 2>&1 &&
    notify-send -a knowledge-sync "$title" "$body" >/dev/null 2>&1; then
    return 0
  fi
  printf 'knowledge-sync: %s: %s\n' "$title" "$body" >&2
  return 0
}
