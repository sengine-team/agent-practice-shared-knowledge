#!/usr/bin/env bash
# Raise an alert for the operator from managed sync, auto-approve and the nightly review.

# knowledge_alert ID TITLE BODY [URGENCY]
# The optional hook receives ID, TITLE and BODY as separate arguments. One that takes longer than
# KNOWLEDGE_ALERT_TIMEOUT (default 30s) counts as failed.
# Returns 1 when neither the hook nor notify-send took the alert; the caller decides what to retry.
# URGENCY (default normal) goes to notify-send; a critical notification stays until dismissed.
knowledge_alert() {
  local id="${1-}" title="${2-}" body="${3-}" hook="${KNOWLEDGE_ALERT_COMMAND:-}"
  if [ -z "$hook" ]; then
    hook="$(git config --local --type=path --get knowledge.alertCommand 2>/dev/null)" || hook=""
  fi
  if [ -n "$hook" ] && timeout -k 5 "${KNOWLEDGE_ALERT_TIMEOUT:-30}" "$hook" "$id" "$title" "$body" >/dev/null 2>&1; then
    return 0
  fi
  if command -v notify-send >/dev/null 2>&1 &&
    timeout -k 5 10 notify-send -a knowledge-sync -u "${4:-normal}" "$title" "$body" >/dev/null 2>&1; then
    return 0
  fi
  printf 'knowledge-sync: %s: %s\n' "$title" "$body" >&2
  return 1
}
