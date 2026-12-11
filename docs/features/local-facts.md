---
kind: feature
status: active
last_verified: 2026-12-11
actors: [human, llm]
surfaces: [cli]
---
# Record and retrieve a local fact

Record a checked observation once and retrieve it by slug or search term.

## Sub-features

- `feat.record` (human, llm / cli) commits a fact with its writer and optional scope.
- `feat.lookup` (human, llm / cli) finds a fact and opens its full text.

## How to get to it

Create a local store with `agent-knowledge setup`. Then run `agent-knowledge doctor`
to check the checkout and Git identity. Use `knowledge-remember` for reads and writes.

## Driving it

1. Search first with `knowledge-remember search --keyword guide`.
2. Pipe `The guide is in docs.` to `knowledge-remember fact guide-location --scope team:example`
   with the acting agent's writer set. Expect `knowledge/facts/guide-location.md`.
3. Run `knowledge-remember search --scope team:example --keyword guide`. The result
   includes `guide-location [team:example]: The guide is in docs.`.
4. Open it with `knowledge-remember show guide-location`. Check the writer,
   scope and full body. The same slug works with the MCP tool `knowledge_show`.

## Name a scope

A scope is `KIND:NAME`. KIND is one or more lowercase ASCII letters. NAME starts with an ASCII letter, digit, or underscore, then up to 99 more of those characters, plus dots and hyphens.

The usual kinds are host, division, team, project, domain, and topic. Any other lowercase kind is accepted. `Team:ops` and `host:../x` are rejected.

The command exits 2 and prints `knowledge-remember: bad scope: Team:ops (expected KIND:NAME)`. The receive hook rejects a fact with an invalid scope and reports `fact scope must be KIND:NAME`.

`--project NAME` is the older spelling of `project:NAME`. Search accepts one of `--scope`, `--project`, or `--all`. A scoped search ranks matching facts first and keeps other matches. A scoped index lists only facts in that scope.

## Gotchas

Git author and committer identities are separate from the fact's writer.
Set the writer with `--writer` or `VAULT_WRITER`.

Recheck an existing fact before using `--update`.

Local setup defaults to offline storage.
