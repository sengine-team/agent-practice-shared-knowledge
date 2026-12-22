---
kind: feature
status: active
last_verified: 2026-12-16
actors: [human, llm]
surfaces: [cli, hook]
---
# Exchange commits and check managed roles

Share committed facts through Git and observe what each managed role may push.

## Sub-features

- `feat.exchange` (human, llm / cli) sends and receives committed facts.
- `feat.roles` (human, llm / hook) checks pushes under the managed Git roles.

## How to get to it

Use `knowledge-sync` on a configured facts checkout.

The verification skill runs two local checkouts against one temporary bare
remote with receive hooks. A separate review fixture exercises the approver role.

## Driving it

1. Commit a new fact on one checkout and run `knowledge-sync`. The receiving
   repository contains the commit. Sync the other checkout and read the new file.
2. Push a valid fact as the agent. The remote accepts it. Try to change an
   existing case as the agent. The remote rejects the push.
3. Use the approver role for a proposal approval. Check the approval commit
   on the remote. Use the owner fixture to create the initial main branch.
4. In the receive-hook suite, verify that an agent can fast-forward the managed
   branch with code changes outside `agents/` and `knowledge/`, or with an
   added or edited regular file directly under `knowledge/`. A deletion or
   rename of such a top-level knowledge file is refused. Managed recovery uses
   the same agent commit policy when it replays commits.

## Gotchas

Run sync from a clean checkout. Exit zero can also mean another process holds
the sync lock. Verify the receiving ref or file before recording a pass.

The role checks use a local Git transport. Production SSH enrollment and hosted
delivery require separate verification.
