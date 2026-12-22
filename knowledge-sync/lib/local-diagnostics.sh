# shellcheck shell=bash
# Readiness and settings reports shared by doctor and legacy adoption.

local_report_settings() {
  jq -r --arg repo "$2" '
    "Config: \(.config_path)" + (if .config_exists then "" else " (missing)" end),
    "Checkout: \($repo) (\(.sources.facts_repo))",
    "Host: \(.host) (\(.sources.host))",
    "Branch: \(.branch) (\(.sources.branch))",
    "Sync: \(.sync.mode) (\(.sources["sync.mode"]))",
    "Remote name: \(.sync.remote) (\(.sources["sync.remote"]))",
    "Transport: \(.sync.transport) (\(.sources["sync.transport"]))",
    "Semantic search: \(if .semantic.enabled then "enabled" else "disabled" end) (\(.sources["semantic.enabled"]))",
    "Semantic endpoint: \(if .semantic.url == "" then "unset" else "configured" end) (\(.sources["semantic.url"]))"
  ' <<<"$1"
}

local_doctor() {
  local settings="$1" repo branch current role status=0
  repo="$(realpath -m -- "$(jq -r .facts_repo <<<"$settings")")"
  local_report_settings "$settings" "$repo"
  if ! ak_git_checkout_root "$repo" || ! local_store_has_facts "$repo"; then
    local_store_missing "$repo" "$settings"
  fi
  branch="$(jq -r .branch <<<"$settings")"
  current="$(git -C "$repo" symbolic-ref -q --short HEAD)" || current='detached HEAD'
  printf 'Git branch: %s\n' "$current"
  for role in AUTHOR COMMITTER; do
    if local_git_identity "$repo" "$role"; then
      printf 'Git %s: ready\n' "${role,,}"
    else
      printf 'Git %s: missing identity (configure user.name and user.email for this checkout)\n' "${role,,}"
      status=2
    fi
  done
  if [[ $current != "$branch" ]]; then
    printf 'Check out %s or correct the configured branch before writing.\n' "$branch" >&2
    status=2
  fi
  return "$status"
}
