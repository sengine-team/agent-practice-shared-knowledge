#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
export HOME="$scratch/home"
export XDG_DATA_HOME="$scratch/local data" XDG_CONFIG_HOME="$scratch/settings"
unset KNOWLEDGE_CONFIG KNOWLEDGE_REPO KNOWLEDGE_HOSTNAME KNOWLEDGE_SEMANTIC_URL
mkdir -p "$HOME" "$XDG_CONFIG_HOME/agent-knowledge"
# shellcheck source=../knowledge-sync/lib/config.sh
source "$root/knowledge-sync/lib/config.sh"

check() {
  local condition=$1
  shift
  ak_config_resolve "$@" | jq -e "$condition" >/dev/null
}

reject() {
  if ak_config_resolve "$@" >"$scratch/out" 2>"$scratch/err"; then
    echo 'unexpected config success' >&2
    exit 1
  fi
  test ! -s "$scratch/out" && test -s "$scratch/err"
}

check '.config_exists == false and .sync.mode == "off" and .sync.transport == "hosted" and .semantic.enabled == false and .facts_repo == (env.XDG_DATA_HOME + "/agent-knowledge/facts")'
chosen=$(ak_config_path)
printf '%s\n' '{"version":1,"host":"node-one","facts_repo":"my facts","branch":"trunk","sync":{"mode":"manual","remote":"store"},"semantic":{"enabled":true,"url":"http://localhost:9999"}}' >"$chosen"
check '.host == "node-one" and .facts_repo == (env.XDG_DATA_HOME + "/my facts") and .sources.facts_repo == "config" and .config_exists and .sync.remote == "store" and .semantic.enabled'
KNOWLEDGE_REPO=from-env check '.facts_repo == (env.PWD + "/from-cli") and .sources.facts_repo == "--repo"' --repo from-cli
KNOWLEDGE_SEMANTIC_URL='' check '.semantic.enabled == false and .semantic.url == ""'
KNOWLEDGE_CONFIG="$scratch/absent" reject
check '.config_exists == false' --allow-missing --config "$scratch/absent"
for invalid in '{"version":2}' '{"version":1,"facts_repo":null}' '{"version":1,"sync":{"mode":"sometimes"}}' '{"version":1,"semantic":{"enabled":true}}' '{"version":1,"sync":{"remtoe":"oops"}}' '{"version":1,"branch":"x..y"}' '{"version":1,"semantic":{"url":"https://user:private-value@host/"}}' 'null' '{} {}' '{'; do
  printf '%s\n' "$invalid" >"$chosen"
  reject --repo "$scratch/override"
  if grep -Fq private-value "$scratch/err"; then exit 1; fi
done
printf 'configuration checks passed\n'
