# shellcheck shell=bash
# Which agents the nightly review may use, and how each one is run read-only.
# knowledge-nightly-review sets work, the folder that holds what the agent reads.

# candidates: one line per agent to try, "<agent> <model or -> <effort or ->", best first.
candidates() {
  if [ -n "${KNOWLEDGE_REVIEW_AGENT:-}" ]; then
    printf 'custom - -\n'
    return
  fi
  local pick=""
  if command -v agent-quota >/dev/null 2>&1; then
    pick="$(agent-quota pick --task knowledge-review 2>/dev/null)" || pick=""
  fi
  {
    if jq -e '.agent' >/dev/null 2>&1 <<<"$pick"; then
      jq -r '"\(.agent) \(.model // "-") \(.effort // "-")"' <<<"$pick"
      jq -r '.scores[]? | select(.skipped == null) | "\(.agent) - -"' <<<"$pick"
    fi
    printf 'claude - -\n'
  } | awk '!seen[$1]++'
}

# run_agent AGENT MODEL EFFORT: the prompt on stdin, the report on stdout. Every agent gets only
# read access, runs in the work folder, and saves no session.
run_agent() {
  local name="$1" model="$2" effort="$3" last
  [ "$model" != - ] || model=""
  [ "$effort" != - ] || effort=""
  case "$name" in
    custom) bash -c "$KNOWLEDGE_REVIEW_AGENT" ;;
    claude)
      # Only the three read tools, no MCP servers, no hooks, no project settings.
      claude -p ${model:+--model "$model"} --tools "Read,Grep,Glob" --permission-mode dontAsk \
        --strict-mcp-config --mcp-config '{"mcpServers":{}}' --no-session-persistence \
        --setting-sources user --settings '{"disableAllHooks":true}'
      ;;
    codex)
      # The read-only sandbox lets commands read but not write, and blocks the network.
      last="$(mktemp)"
      codex exec -s read-only --ephemeral --skip-git-repo-check --ignore-user-config -C "$work" \
        ${model:+-m "$model"} ${effort:+-c "model_reasoning_effort=\"$effort\""} -o "$last" - >/dev/null &&
        cat "$last"
      local rc=$?
      rm -f -- "$last"
      return "$rc"
      ;;
    grok)
      # Plan mode reads and does not edit; no subagents and no web.
      grok --cwd "$work" --prompt-file /dev/stdin --permission-mode plan --no-subagents \
        --disable-web-search ${model:+-m "$model"} ${effort:+--reasoning-effort "$effort"}
      ;;
    *) return 127 ;;
  esac
}
