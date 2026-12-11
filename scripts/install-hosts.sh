#!/usr/bin/env bash
# Manage one selected host. The installer serializes access to the receipt.
set -euo pipefail

action=${1:?expected install or uninstall}
host=${2:?expected a host}
markets=${3:?expected the staged marketplaces}
receipt=${4:?expected the receipt directory}
name=agent-knowledge
market=agent-knowledge-local
id="$name@$market"
marker="$receipt/host-$host"
bundle="$markets/$host/plugins/$name"
if [[ $host == grok ]]; then bundle="$markets/claude/plugins/$name"; fi
launcher="$bundle/mcp/knowledge-mcp"

fail() {
  printf 'install: %s: %s\n' "$host" "$*" >&2
  exit 1
}

# Mark an attempted install too, so an interrupted registration can be removed.
# Record both the stable path and the physical path hosts may store.
case $action in
  install)
    [[ -d $bundle ]] || fail "missing staged plugin $bundle"
    mkdir -p -- "$receipt"
    ;;
  uninstall)
    [[ -f $marker ]] || exit 0
    [[ $(head -n1 "$marker") == "$markets" ]] || fail "unexpected registration receipt $marker"
    ;;
  *) exit 2 ;;
esac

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

manage_market() {
  local current registered
  local -a scope=()
  if [[ $host == claude ]]; then scope=(--scope user); fi
  current=$(market_root)
  if [[ $action == uninstall ]]; then
    [[ -n $current ]] && owned_path "$current" "$host" || return 0
    registered=$(plugin_registered)
    if [[ $registered == true ]]; then
      if [[ $host == claude ]]; then
        claude plugin uninstall --scope user --keep-data "$id"
      else
        codex plugin remove "$id"
      fi
    fi
    "$host" plugin marketplace remove "${scope[@]}" "$market"
    return
  fi

  if [[ $current != "$markets/$host" && $current != "$(realpath -- "$markets/$host")" ]]; then
    if [[ -n $current ]]; then "$host" plugin marketplace remove "${scope[@]}" "$market"; fi
    "$host" plugin marketplace add "${scope[@]}" "$markets/$host"
  elif [[ $host == claude ]]; then
    claude plugin marketplace update "$market"
  fi
  if [[ $host == claude ]]; then
    registered=$(plugin_registered)
    if [[ $registered == true ]]; then
      claude plugin update --scope user "$id"
    else
      claude plugin install --scope user "$id"
    fi
  else
    codex plugin add "$id"
  fi
  registered=$(plugin_registered)
  [[ $registered == true ]] || fail "$id is missing after install"
}

# The generic MCP name can belong to another server. Migrate the old release
# launcher, and preserve a user's replacement on uninstall.
legacy_mcp() {
  local command=$1 suffix=$2 previous
  [[ $command == "${XDG_DATA_HOME:-$HOME/.local/share}/agent-knowledge/"*/dist/*/"$suffix" ]] && return 0
  if [[ $host == codex ]]; then
    previous=$(market_root) || fail 'could not read the previous marketplace'
    [[ $previous == /* && $command == "$previous/plugins/$name/mcp/knowledge-mcp" ]]
  else
    grok plugin list --json | jq -e --arg n "$name" --arg cmd "$command" \
      'any(.[]; .name == $n and (.source | type == "string") and (.source + "/mcp/knowledge-mcp" == $cmd))' >/dev/null
  fi
}

check_mcp() {
  local list
  list=$("$host" mcp list --json)
  mcp_command=$(jq -r --arg host "$host" '
    .[] | select(.name == "knowledge" and ($host == "codex" or .scope == "user"))
    | ((if $host == "codex" then .transport.command else .command end) // "non-stdio")' <<<"$list")
  mcp_owned=false
  local suffix="${launcher#"$markets/"}"
  if [[ -n $mcp_command ]]; then
    if owned_path "$mcp_command" "$suffix"; then
      mcp_owned=true
    elif [[ $action == install ]] && ! legacy_mcp "$mcp_command" "$suffix"; then
      fail "MCP server knowledge already uses $mcp_command"
    fi
  fi
}

manage_mcp() {
  if [[ $action == uninstall ]]; then
    if [[ $mcp_owned == true ]]; then
      if [[ $host == grok ]]; then grok mcp remove --scope user knowledge; else codex mcp remove knowledge; fi
    fi
  elif [[ $mcp_command != "$launcher" ]]; then
    if [[ $host == grok ]]; then
      grok mcp add --scope user knowledge -- "$launcher"
    else
      codex mcp add knowledge -- "$launcher"
    fi
  fi
}

manage_grok() {
  local entries key source
  local -a keys=()
  local foreign=false
  entries=$(grok plugin list --json | jq -r --arg name "$name" '.[] | select(.name == $name) | [(.repo_key // .name), (.source // "")] | @tsv')
  while IFS=$'\t' read -r key source; do
    [[ -n $key ]] || continue
    if [[ $action == install ]] || owned_path "$source" "claude/plugins/$name"; then
      keys+=("$key")
    else
      foreign=true
    fi
  done <<<"$entries"
  # Grok removes one entry per name. A repo key is needed only if a separate
  # registration with the same name must survive on uninstall.
  for key in "${keys[@]}"; do
    if [[ $foreign == true ]]; then grok plugin uninstall "$key"; else grok plugin uninstall "$name"; fi
  done
  if [[ $action == install ]]; then grok plugin install "$bundle" --trust; fi
}

manage_agy() {
  local installed
  if [[ $action == install ]]; then
    agy plugin validate "$bundle" --strict
    agy plugin install "$bundle"
    cp -- "$bundle/.antigravity-plugin/plugin.json" "$receipt/host-agy-manifest"
  else
    installed=$(agy plugin list --json | jq -r --arg n "$name" '.[] | select(.name == $n) | .path')
    if [[ -n $installed && -f $installed/.antigravity-plugin/plugin.json ]] &&
      cmp -s -- "$receipt/host-agy-manifest" "$installed/.antigravity-plugin/plugin.json"; then
      agy plugin uninstall "$name"
    fi
    rm -f -- "$receipt/host-agy-manifest"
  fi
}

if [[ $host == codex || $host == grok ]]; then check_mcp; fi
if [[ $action == install ]]; then
  remember
fi
case $host in
  claude) manage_market ;;
  codex)
    manage_market
    if [[ $action == install && -f $bundle/hooks/hooks.json ]]; then
      if command -v agent-ops >/dev/null && help=$(agent-ops trust-codex-hooks --help 2>/dev/null) && [[ $help == *--plugin* ]]; then
        agent-ops trust-codex-hooks --plugin "$id"
      else
        printf 'install: review the %s hooks with /hooks in Codex. agent-ops trust-codex-hooks --plugin is unavailable.\n' "$id" >&2
      fi
    fi
    manage_mcp
    ;;
  grok)
    manage_grok
    manage_mcp
    ;;
  agy) manage_agy ;;
  *) exit 2 ;;
esac
if [[ $action == uninstall ]]; then rm -- "$marker"; fi
