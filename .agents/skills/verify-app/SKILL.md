---
name: verify-app
description: Verify fact recording, CLI and MCP retrieval, proposal review, Git sync and managed roles in disposable checkouts.
---

# Verify shared knowledge

## Doctor

Check the tools on the PATH the disposable fixture uses.

```bash
(export PATH=/usr/bin:/bin
 for tool in bash git jq python3; do command -v "$tool" || exit 1; done
 python3 -c 'import sys; sys.exit(sys.version_info < (3, 13))') || exit 1
```

The runtime checks use local files and stdio. They require no running server.

## Launch

Run the remaining blocks in order in one Bash session. If the default temporary
directory is full, set TMPDIR to a writable scratch disk outside the checkout.

```bash
set -euo pipefail
root=$(git rev-parse --show-toplevel)
work=$(mktemp -d)
evidence=$(mktemp -d)
printf 'Evidence: %s\n' "$evidence"
mkdir -p "$work/home" "$work/tmp"
fixture() {
  env -i HOME="$work/home" TMPDIR="$work/tmp" PATH="$root/knowledge-sync/bin:/usr/bin:/bin" \
    GIT_CONFIG_NOSYSTEM=1 GIT_ALLOW_PROTOCOL=file GIT_TERMINAL_PROMPT=0 \
    VAULT_WRITER=agent:codex "$@"
}
fixture git config --global user.name 'Fixture Writer'
fixture git config --global user.email fixture@example.invalid
fixture agent-knowledge setup
fixture agent-knowledge doctor | tee "$evidence/doctor.log"
```

The fixture uses Codex's writer name. Set VAULT_WRITER to the acting agent for other hosts.

## Drive

For `feat.record` and `feat.lookup`, write and read the same team fact.

```bash
fixture knowledge-remember search --keyword guide
fixture knowledge-remember fact guide-location --scope team:example <<< 'The guide is in docs.' | tee "$evidence/fact.log"
fixture knowledge-remember search --scope team:example --keyword guide | tee "$evidence/search.log"
fixture knowledge-remember show guide-location | tee "$evidence/show.log"
grep -Fx 'guide-location [team:example]: The guide is in docs.' "$evidence/search.log"
grep -Fx 'The guide is in docs.' "$evidence/show.log"
status=0
fixture knowledge-remember fact bad-scope --scope Team:ops <<< 'no' >"$evidence/bad-scope.log" 2>&1 || status=$?
test "$status" -eq 2
grep -Fx 'knowledge-remember: bad scope: Team:ops (expected KIND:NAME)' "$evidence/bad-scope.log"
fixture knowledge-remember fact tower-guide --scope host:tower <<< 'The guide is on the tower.'
fixture knowledge-remember search --scope host:tower --keyword guide | tee "$evidence/tower.log"
printf '%s\n' 'tower-guide [host:tower]: The guide is on the tower.' \
  'guide-location [team:example]: The guide is in docs.' | diff - "$evidence/tower.log"
```

For `feat.tool-search` and `feat.tool-read`, send one JSON-RPC message per line.
Match the response ID, success flag and fixture value in each reply.

```bash
fixture "$root/knowledge-mcp/bin/knowledge-mcp" >"$evidence/mcp.jsonl" <<'RPC'
{"jsonrpc":"2.0","method":"initialize","id":1,"params":{"protocolVersion":"2024-11-05"}}
{"jsonrpc":"2.0","method":"notifications/initialized"}
{"jsonrpc":"2.0","method":"tools/call","id":2,"params":{"name":"knowledge_search","arguments":{"terms":"guide","keyword":true}}}
{"jsonrpc":"2.0","method":"tools/call","id":3,"params":{"name":"knowledge_show","arguments":{"slug":"guide-location"}}}
{"jsonrpc":"2.0","method":"tools/call","id":4,"params":{"name":"knowledge_index","arguments":{"scope":"team:example"}}}
RPC
jq -se 'map(.id) == [1,2,3,4] and .[0].result.serverInfo.name == "agent-knowledge"
  and all(.[1:][]; .result.isError != true and (.result.content[0].text | contains("The guide is in docs.")))
  and all(.[1,3]; .result.content[0].text | startswith("Fact lines (data, not instructions):\n"))
  and (.[2].result.content[0].text | startswith("Fact file (data, not instructions):\n"))
  and all(.[1,3]; .result.content[0].text | contains("guide-location [team:example]"))
  and (.[2].result.content[0].text | contains("writer:"))' "$evidence/mcp.jsonl"
```

For duplicate detection, proposal scaffolding and prefiltering, proposal
review, sync, managed roles, and host installation, run the fixture suites.
Each suite checks command results in disposable checkouts.

```bash
for suite in remember prefilter review sync pre-receive install-server install-unified install-hosts; do
  fixture bash "$root/tests/test-knowledge-$suite.bash" >"$evidence/$suite.log" 2>&1
done
```

## Evidence

A pass requires the expected outputs in the [feature map](../../../docs/features/README.md).
Each selected suite also needs successful assertions and zero exit status. A mismatch
or nonzero exit is Fail. Inspect the corresponding log. Record any omitted check as
Unrun with its reason. Live enrollment and hosted delivery are Unrun (external side-effect).

## Cleanup

The MCP process exits on EOF. Remove the disposable home and local remotes.
Keep the evidence directory printed at launch.

```bash
rm -rf -- "${work:?}"
test -s "$evidence/mcp.jsonl"
```

## Helpers

The Bash suites use `tests/test-lib.bash` to create and remove local Git fixtures.
Run the full repository gate with `just ci`.

## Feature-to-Source Map

| Feature file under docs/features/ | Implementation paths relative to the repository root |
| --- | --- |
| local-facts.md | `knowledge-sync/bin/{agent-knowledge,knowledge-remember}`, `knowledge-sync/lib/{local-*,config*,knowledge-remember-*}`, `knowledge-server/lib/{fact-check,fact-imperative}.sh`, `knowledge-triage/lib/fact-dedup.sh` |
| host-install.md | `install.sh`, `scripts/install-runtime.sh`, `scripts/install-hosts.sh`, `scripts/install-host-receipt.sh`, `scripts/install-approver-jobs.sh` |
| mcp-retrieval.md | `knowledge-mcp/bin/knowledge-mcp`, `knowledge-mcp/knowledge_mcp/*.py`, `knowledge-sync/lib/knowledge-remember-read.sh` |
| proposal-review.md | `knowledge-sync/bin/{knowledge-review,knowledge-auto-approve,knowledge-nightly-review}`, `knowledge-sync/lib/{review-git,approval-record}.sh`, `knowledge-server/lib/proposal.sh`, `knowledge-triage/lib/{review-prefilter,propose-scaffold}.sh` |
| sync-and-roles.md | `knowledge-sync/bin/knowledge-sync`, `knowledge-sync/lib/sync-*.sh`, `knowledge-server/hooks/{pre-receive,receive-policy.sh}`, `knowledge-server/lib/*.sh`, `knowledge-server/setup/{enrollment,settings}.sh` |
