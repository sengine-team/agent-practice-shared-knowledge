# shellcheck shell=bash
# Bound remote Git calls and scrub URLs from their errors.

ak_git_net() {
  local limit="${KNOWLEDGE_NET_TIMEOUT:-120}"
  [[ $limit =~ ^[1-9][0-9]*$ ]] || limit=120
  timeout -k 5 "$limit" "$@"
}

ak_git_report_remote_output() {
  sed -uE 's|[[:alpha:]][[:alnum:]+.-]*://[^[:space:]]+|[remote URL]|g' >&2
}
