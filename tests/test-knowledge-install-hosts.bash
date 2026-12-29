#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export HOME="$work/home" XDG_CONFIG_HOME="$work/config" XDG_DATA_HOME="$work/data" XDG_STATE_HOME="$work/state"
export PATH="$work/bin:$PATH" STATE="$work/stubs"
mkdir -p "$work/bin" "$STATE" "$HOME"
markets="$work/stable path"
receipt="$work/receipts"
name=agent-knowledge
for h in codex claude agy; do mkdir -p "$markets/$h/plugins/$name/hooks"; done
touch "$markets/codex/plugins/$name/hooks/hooks.json"
mkdir "$markets/agy/plugins/$name/.antigravity-plugin"
printf '{"name":"agent-knowledge","version":"1"}\n' >"$markets/agy/plugins/$name/.antigravity-plugin/plugin.json"
cat >"$work/bin/host" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
h=${0##*/}
name=agent-knowledge
market="$name-local"
id="$name@$market"
m="$STATE/$h-market"
p="$STATE/$h-plugin"
s="$STATE/$h-server"
last=${*: -1}
printf '%s %s\n' "$h" "$*" >>"$STATE/log"
case "$h:$*" in
  agent-ops:'trust-codex-hooks --help') echo --plugin ;;
  agent-ops:"trust-codex-hooks --plugin $id") [[ ! -f $STATE/fail-trust ]] ;;
  claude:'plugin marketplace list --json'|codex:'plugin marketplace list --json')
    items='[]'
    if [[ -f $m ]]; then items=$(jq -n --arg m "$market" --arg r "$(<"$m")" '[{name:$m,root:$r,path:$r}]'); fi
    if [[ $h == codex ]]; then jq '{marketplaces:.}' <<<"$items"; else echo "$items"; fi ;;
  claude:'plugin marketplace add --scope user '*|codex:'plugin marketplace add '*)
    [[ ! -f $m && -d $last ]] && echo "$last" >"$m" ;;
  claude:"plugin marketplace remove --scope user $market"|codex:"plugin marketplace remove $market")
    rm "$m"; rm -f "$p" ;;
  claude:"plugin marketplace update $market") [[ -f $m ]] ;;
  claude:'plugin list --json'|codex:"plugin list --json --marketplace $market")
    items='[]'
    if [[ -f $p ]]; then items=$(jq -n --arg id "$id" '[{id:$id,scope:"user",pluginId:$id}]'); fi
    if [[ $h == codex ]]; then jq '{installed:.}' <<<"$items"; else echo "$items"; fi ;;
  claude:"plugin install --scope user $id"|codex:"plugin add $id") [[ -f $m ]]; touch "$p" ;;
  claude:"plugin update --scope user $id") [[ -f $p ]] ;;
  claude:"plugin uninstall --scope user --keep-data $id"|codex:"plugin remove $id") rm "$p" ;;
  grok:'plugin list --json'|agy:'plugin list --json') if [[ -f $p ]]; then cat "$p"; else echo '[]'; fi ;;
  grok:'plugin uninstall '*)
    key=$(jq -er --arg n "$last" 'first(.[]|select(.name==$n)).repo_key' "$p")
    jq --arg k "$key" 'map(select(.repo_key!=$k))' "$p" >"$p.new"; mv "$p.new" "$p" ;;
  grok:'plugin install '*)
    [[ -d $3 && $4 == --trust ]]
    jq -e --arg n "$name" 'all(.[];.name!=$n)' "$p" >/dev/null
    jq --arg n "$name" --arg s "$3" '.+[{name:$n,source:$s,repo_key:"new"}]' "$p" >"$p.new"
    mv "$p.new" "$p" ;;
  agy:'plugin validate '*) [[ -d $3 && $4 == --strict ]] ;;
  agy:'plugin install '*) jq -n --arg n "$name" --arg p "$3" '[{name:$n,path:$p}]' >"$p" ;;
  agy:"plugin uninstall $name") rm "$p" ;;
  codex:'mcp list --json'|grok:'mcp list --json')
    if [[ ! -f $s ]]; then echo '[]'; else
      jq -n --arg h "$h" --arg cmd "$(<"$s")" '[{name:"knowledge"}+(if $h=="codex" then {transport:{command:$cmd}} else {scope:"user",command:$cmd} end)]'
    fi ;;
  codex:'mcp add knowledge -- '*|grok:'mcp add --scope user knowledge -- '*) echo "$last" >"$s" ;;
  codex:'mcp remove knowledge'|grok:'mcp remove --scope user knowledge') rm "$s" ;;
  *) echo "unexpected $h $*" >&2; exit 2 ;;
esac
STUB
chmod +x "$work/bin/host"
for h in claude codex agy grok agent-ops; do ln -s host "$work/bin/$h"; done
run() { "$root/scripts/install-hosts.sh" "$1" "$2" "$markets" "$receipt"; }

# Seed the old marketplace and duplicates from two different release checkouts.
for h in codex claude; do echo /old/release >"$STATE/$h-market"; done
echo '[{"name":"other","repo_key":"other"},{"name":"agent-knowledge","repo_key":"one","source":"/old/Grok bundle"},{"name":"agent-knowledge","repo_key":"two"}]' >"$STATE/grok-plugin"
echo "/old/release/plugins/$name/mcp/knowledge-mcp" >"$STATE/codex-server"
echo '/old/Grok bundle/mcp/knowledge-mcp' >"$STATE/grok-server"
for _ in first second; do
  for h in claude codex grok agy; do run install "$h"; done
done
for h in claude codex; do [[ $(<"$STATE/$h-market") == "$markets/$h" && -f $STATE/$h-plugin ]]; done
jq -e 'map(.repo_key)|sort==["new","other"]' "$STATE/grok-plugin" >/dev/null
[[ $(<"$STATE/codex-server") == "$markets/codex/plugins/$name/mcp/knowledge-mcp" ]]
[[ $(<"$STATE/grok-server") == "$markets/claude/plugins/$name/mcp/knowledge-mcp" ]]
jq -e --arg p "$markets/agy/plugins/$name" 'any(.[]; .path == $p)' "$STATE/agy-plugin" >/dev/null
[[ $(grep -c 'mcp add' "$STATE/log") == 2 ]]

# 0.1.x registered MCP through ~/.local/bin/knowledge-mcp, a link into its release folder.
old_mcp="$XDG_DATA_HOME/agent-knowledge/0.1.5/knowledge-mcp/bin/knowledge-mcp"
mkdir -p "${old_mcp%/*}" "$HOME/.local/bin"
touch "$old_mcp"
ln -s "$old_mcp" "$HOME/.local/bin/knowledge-mcp"
for h in codex grok; do
  echo "$HOME/.local/bin/knowledge-mcp" >"$STATE/$h-server"
  : >"$STATE/log"
  run check "$h"
  if grep -qvE 'list' "$STATE/log"; then
    echo "check changed $h" >&2
    exit 1
  fi
  run install "$h"
  [[ $(<"$STATE/$h-server") == "$markets/"*"/mcp/knowledge-mcp" ]]
done
rm "$HOME/.local/bin/knowledge-mcp"
touch "$HOME/.local/bin/knowledge-mcp" # someone's own server at the same path
echo "$HOME/.local/bin/knowledge-mcp" >"$STATE/codex-server"
if run check codex; then
  echo "accepted an MCP server that is not ours" >&2
  exit 1
fi
echo "$markets/codex/plugins/$name/mcp/knowledge-mcp" >"$STATE/codex-server"

touch "$STATE/fail-trust"
if run install codex; then
  echo "accepted failed hook trust" >&2
  exit 1
fi
rm "$STATE/fail-trust"
echo /my/server >"$STATE/codex-server"
if run install codex; then
  echo "replaced external MCP server" >&2
  exit 1
fi
for h in claude codex grok agy; do
  run uninstall "$h"
  run uninstall "$h"
done
[[ ! -e $STATE/claude-market && ! -e $STATE/codex-market && ! -e $STATE/grok-server && ! -e $STATE/agy-plugin ]]
[[ $(<"$STATE/codex-server") == /my/server ]]
jq -e 'map(.repo_key)==["other"]' "$STATE/grok-plugin" >/dev/null
