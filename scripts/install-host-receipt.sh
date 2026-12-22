# shellcheck shell=bash
# Remember which marketplace paths this installer registered for one host.

remember() {
  local tmp
  tmp=$(mktemp "$receipt/.host-$host.XXXXXX")
  {
    printf '%s\n%s\n' "$markets" "$(realpath -- "$markets")"
    if [[ -f $marker ]]; then cat -- "$marker"; fi
  } | awk '!seen[$0]++' >"$tmp"
  mv -T -- "$tmp" "$marker"
}

owned_path() {
  local seen=$1 suffix=$2 root
  [[ $seen == "$markets/$suffix" || $seen == "$(realpath -m -- "$markets/$suffix")" ]] && return 0
  [[ -f $marker ]] || return 1
  while IFS= read -r root; do
    [[ $seen != "$root/$suffix" ]] || return 0
  done <"$marker"
  return 1
}

market_root() {
  if [[ $host == claude ]]; then
    claude plugin marketplace list --json | jq -r --arg m "$market" '.[] | select(.name == $m) | .path // .installLocation // "remote"'
  else
    codex plugin marketplace list --json | jq -r --arg m "$market" '.marketplaces[] | select(.name == $m) | .marketplaceSource.source // .root'
  fi
}

plugin_registered() {
  if [[ $host == claude ]]; then
    claude plugin list --json | jq -r --arg id "$id" 'any(.[]; .id == $id and .scope == "user")'
  else
    codex plugin list --json --marketplace "$market" | jq -r --arg id "$id" 'any(.installed[]; .pluginId == $id)'
  fi
}
