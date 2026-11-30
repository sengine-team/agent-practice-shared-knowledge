#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
# Isolate Git, the CLI and XDG state from the invoking machine.
export HOME="$scratch/home" XDG_CONFIG_HOME="$scratch/config space" XDG_DATA_HOME="$scratch/data space"
export XDG_STATE_HOME="$scratch/state" GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0
export GIT_CONFIG_GLOBAL="$HOME/.gitconfig" GIT_ALLOW_PROTOCOL=
unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL EMAIL
unset KNOWLEDGE_CONFIG KNOWLEDGE_REPO KNOWLEDGE_HOSTNAME KNOWLEDGE_SEMANTIC_URL
mkdir -p "$HOME" "$scratch/guard"
export PATH="$scratch/guard:$PATH"
export NETWORK_LOG="$scratch/network.log"
for tool in curl ssh ssh-keygen systemctl; do
  cat >"$scratch/guard/$tool" <<'GUARD'
#!/bin/sh
printf 'unexpected: %s\n' "$0" >>"$NETWORK_LOG"
exit 88
GUARD
  chmod +x "$scratch/guard/$tool"
done

cli="$root/knowledge-sync/bin/agent-knowledge"
remember="$root/knowledge-sync/bin/knowledge-remember"
config="$XDG_CONFIG_HOME/agent-knowledge/config.json"
repo="$XDG_DATA_HOME/agent-knowledge/facts"
failures=0
check() {
  local label="$1"
  shift
  if "$@"; then
    printf 'ok   - %s\n' "$label"
  else
    printf 'FAIL - %s\n' "$label"
    failures=$((failures + 1))
  fi
}
run() {
  code=0
  "$@" >"$scratch/out" 2>"$scratch/err" || code=$?
}

run "$cli" setup </dev/null
check 'setup detects both missing Git identities' test "$code" -eq 2
check 'missing identity has a correction' grep -q 'user.name.*user.email' "$scratch/err"
check 'missing identity leaves no config' test ! -e "$config"
git config --global user.name 'Example Author'
git config --global user.email author@example.invalid
git config --global committer.name 'Example Committer'
git config --global committer.email committer@example.invalid
run "$cli" setup
check 'setup resumes after an identity failure' test "$code" -eq 0
check 'setup writes a private config' test "$(stat -c %a "$config")" = 600
check 'setup records sync and semantic off' jq -e '.sync.mode == "off" and .semantic.enabled == false' "$config"
check 'fresh store has one initial commit' test "$(git -C "$repo" rev-list --count HEAD)" -eq 1
before="$(stat -c '%i %Y' "$config")"
run "$cli" setup
check 'setup repeats successfully' test "$code" -eq 0
check 'repeat keeps the existing config file' test "$before" = "$(stat -c '%i %Y' "$config")"
check 'repeat keeps the initial commit' test "$(git -C "$repo" rev-list --count HEAD)" -eq 1

# Move the settings after the resolver reads them but before setup can publish.
cp -- "$config" "$scratch/config-before"
REAL_JQ="$(command -v jq)"
export REAL_JQ
export TEST_RACING_CONFIG="$config" TEST_RACING_MARKER="$scratch/raced"
cat >"$scratch/guard/jq" <<'JQ'
#!/usr/bin/env bash
set -euo pipefail
"$REAL_JQ" "$@"
if [[ $* == *'--slurpfile settings'* && ! -e $TEST_RACING_MARKER ]]; then
  touch -- "$TEST_RACING_MARKER"
  "$REAL_JQ" '.sync.mode = "on-write"' "$TEST_RACING_CONFIG" >"$TEST_RACING_CONFIG.next"
  mv -- "$TEST_RACING_CONFIG.next" "$TEST_RACING_CONFIG"
fi
JQ
chmod +x "$scratch/guard/jq"
run "$cli" setup --sync manual
rm -- "$scratch/guard/jq"
check 'setup detects settings changed after resolution' test "$code" -eq 2
check 'setup preserves the concurrent settings update' jq -e '.sync.mode == "on-write"' "$config"
mv -- "$scratch/config-before" "$config"

run env KNOWLEDGE_HOSTNAME=example-host KNOWLEDGE_WRITER=agent:env "$remember" fact guide-location \
  --writer agent:demo --machine explicit-host --project example <<<"The sample guide is in docs."
check 'fact commits offline' test "$code" -eq 0
check 'fact prints its path' grep -Fxq 'knowledge/facts/guide-location.md' "$scratch/out"
check 'first fact is the second commit' test "$(git -C "$repo" rev-list --count HEAD)" -eq 2
check 'author and committer are distinct from writer' test "$(git -C "$repo" log -1 --format='%an <%ae> %cn <%ce>')" = \
  'Example Author <author@example.invalid> Example Committer <committer@example.invalid>'
run "$remember" show guide-location
check 'explicit writer wins over environment' grep -Fxq 'writer: agent:demo' "$scratch/out"
check 'explicit machine wins over resolver host' grep -Fxq 'machine: explicit-host' "$scratch/out"
run "$remember" search --project example guide
check 'keyword search finds project fact' grep -Fxq 'guide-location [example]: The sample guide is in docs.' "$scratch/out"
no_sqlite="$scratch/no-sqlite"
mkdir "$no_sqlite"
for tool in bash dirname readlink git uname jq realpath mktemp grep basename awk cat rm; do
  ln -s "$(command -v "$tool")" "$no_sqlite/$tool"
done
run env PATH="$no_sqlite" "$remember" search --project example guide
check 'search without SQLite succeeds' test "$code" -eq 0
check 'search without SQLite finds the same fact' grep -Fxq 'guide-location [example]: The sample guide is in docs.' "$scratch/out"
if command -v sqlite3 >/dev/null && sqlite3 :memory: 'create virtual table probe using fts5(term)'; then
  check 'search built a local FTS5 index' test -s "$repo/.git/knowledge-search.sqlite"
  run "$remember" fact guide-location --update --writer agent:demo <<<"The revised guide is in docs."
  check 'fact update commits locally' test "$code" -eq 0
  run "$remember" search --project example revised
  check 'updated fact is indexed and keeps project' grep -Fxq 'guide-location [example]: The revised guide is in docs.' "$scratch/out"
fi

run "$cli" doctor
check 'doctor succeeds with a ready store' test "$code" -eq 0
check 'doctor reports checkout source' grep -Fq "$repo (config)" "$scratch/out"
check 'doctor shows identity readiness' grep -Fxq 'Git committer: ready' "$scratch/out"
run "$cli" doctor --repo "$scratch/not-a-store"
check 'doctor fails on a missing checkout' test "$code" -eq 2
check 'doctor names the selector' grep -Fq 'selected by --repo' "$scratch/err"
run "$remember" --repo "$scratch/not-a-store" index
check 'ordinary commands do not create a missing checkout' test ! -e "$scratch/not-a-store"
check 'missing ordinary checkout is a usage error' test "$code" -eq 2

printf '{"version":22}\n' >"$scratch/bad.json"
run "$cli" setup --config "$scratch/bad.json" --repo "$scratch/new"
check 'bad version fails before a write' test "$code" -eq 2
check 'bad version names the key' grep -Fq 'version must be 1' "$scratch/err"
check 'bad version leaves the checkout absent' test ! -e "$scratch/new"
run env KNOWLEDGE_REPO="$scratch/ignored" "$cli" setup --repo "$repo" --sync manual --remote upstream --branch main
check 'setup can update the selected valid checkout' test "$code" -eq 0
check 'CLI repo flag wins over the environment' test "$(jq -r .facts_repo "$config")" = "$repo"
check 'setup persists the CLI settings' jq -e \
  '.sync.mode == "manual" and .sync.remote == "upstream" and .branch == "main"' "$config"

bundle="$scratch/bundle"
mkdir -p "$bundle"/{bin,lib}
cp "$remember" "$bundle/bin/"
cp "$root/knowledge-sync/lib/"{config.sh,config.jq,git-checkout.sh} \
  "$root"/knowledge-sync/lib/knowledge-remember-*.sh "$bundle/lib/"
cp "$root/knowledge-server/lib/"{agent-paths.sh,fact-check.sh,secret-scan.sh,proposal.sh} "$bundle/lib/"
export SYNC_LOG="$scratch/sync.log"
cat >"$bundle/bin/knowledge-sync" <<'SYNC'
#!/bin/sh
printf '%s\n' "$@" >"$SYNC_LOG"
exit 7
SYNC
chmod +x "$bundle/bin/knowledge-sync"
run "$bundle/bin/knowledge-remember" fact manual-test --writer agent:demo <<<"Manual sync example."
check 'manual mode commits without running sync' test "$code" -eq 0
check 'manual mode leaves sync untouched' test ! -e "$SYNC_LOG"
run "$cli" setup --sync on-write
check 'on-write sync can be selected' test "$code" -eq 0
run "$bundle/bin/knowledge-remember" fact suppress-sync --writer agent:demo --no-sync <<<"Skip delivery."
check '--no-sync skips on-write sync' test ! -e "$SYNC_LOG"
run "$bundle/bin/knowledge-remember" fact failed-sync --writer agent:demo <<<"Keep my local commit."
check 'failed sync leaves the write successful' test "$code" -eq 0
check 'on-write sync receives the effective store, branch, remote and config' test "$(<"$SYNC_LOG")" = \
  "$(printf '%s\n' --repo "$repo" --branch main --remote upstream --config "$config")"
check 'failure reports the retained local commit' grep -Fq "local commit $(git -C "$repo" rev-parse HEAD) saved" "$scratch/err"
check 'failure reports a retry command' grep -Fq 'Sync exited 7. Retry with: knowledge-sync' "$scratch/err"

semantic_config="$scratch/semantic.json"
jq '.semantic = {enabled:true, url:"http://127.0.0.1:9/synthetic"}' "$config" >"$semantic_config"
run "$cli" doctor --config "$semantic_config"
check 'doctor does not contact the configured semantic service' test ! -e "$scratch/network.log"
check 'doctor reports that an endpoint is configured' grep -Fq 'Semantic endpoint: configured (config)' "$scratch/out"
endpoint_status=0
grep -Fq '127.0.0.1' "$scratch/out" || endpoint_status=$?
check 'doctor redacts the endpoint' test "$endpoint_status" -eq 1
run env KNOWLEDGE_SEMANTIC_URL='' "$remember" --config "$semantic_config" search guide
check 'empty semantic environment override disables the configured service' test ! -e "$scratch/network.log"
run "$remember" --config "$semantic_config" search --keyword guide
check '--keyword skips configured semantic search' test ! -e "$scratch/network.log"
run "$remember" --config "$semantic_config" search guide
check 'explicit configured search attempts the request' test -s "$scratch/network.log"
check 'failed semantic request returns keyword results' grep -Fq 'guide-location [example]' "$scratch/out"
check 'failed semantic request reports fallback' grep -Fq 'semantic search unavailable; using keyword results' "$scratch/err"
rm -f "$scratch/network.log"

other="$scratch/wrong-git"
git init -qb main "$other"
git -C "$other" commit -qm root --allow-empty
other_head="$(git -C "$other" rev-parse HEAD)"
run env GIT_DIR="$other/.git" GIT_WORK_TREE="$repo" "$remember" fact redirect-test --no-sync --writer agent:demo <<<"Selected checkout."
check 'ambient Git internals cannot redirect a fact commit' test "$(git -C "$other" rev-parse HEAD)" = "$other_head"
check 'fact is committed in the selected checkout' git -C "$repo" cat-file -e HEAD:knowledge/facts/redirect-test.md

run env KNOWLEDGE_REPO="$scratch/wrong" "$cli" setup --sync off
check 'setup refuses an environment-only repoint' test "$code" -eq 2
check 'setup did not repoint through the environment' test ! -e "$scratch/wrong"
run "$cli" setup --config "$scratch/nested.json" --repo "$repo/child"
check 'setup refuses nesting a store inside an existing Git checkout' test "$code" -eq 2
ln -s "$root" "$scratch/release-link"
run "$cli" setup --config "$scratch/overlap.json" --repo "$scratch/release-link/data"
check 'setup rejects a symlink into the release tree' test "$code" -eq 2
check 'setup leaves remote services untouched' test ! -e "$scratch/network.log"
for artifact in "$HOME/.ssh" "$HOME/.agents" "$XDG_CONFIG_HOME/systemd" "$HOME/.claude"; do
  check "local setup did not create ${artifact##*/}" test ! -e "$artifact"
done

if ((failures)); then
  printf '%d check(s) failed\n' "$failures" >&2
  exit 1
fi
