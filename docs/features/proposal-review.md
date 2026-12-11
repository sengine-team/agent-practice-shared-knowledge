---
kind: feature
status: active
last_verified: 2026-12-11
actors: [human, llm]
surfaces: [cli]
---
# Audit facts and decide proposals

Review recent fact changes by date. Use the separate proposal inbox to decide
whether a suggested change should take effect.

## Sub-features

- `feat.audit` (human, llm / cli) lists changed facts and pending proposals as JSON.
- `feat.decide` (human / cli) approves a proposal or rejects it with a reason.

## How to get to it

Use `knowledge-review` against the facts checkout.

The verification skill's review suite supplies a temporary managed remote,
proposals and reviewer identity.

## Driving it

1. Run `knowledge-review facts --since 1d --json`. In the dated fixture,
   only the recent change appears, with its path, machine, check date and first line.
2. Run `knowledge-review list --json`. Read the proposal ID, target and
   failure summary. Use that ID for the decision.
3. In the approval fixture, run `knowledge-review approve 20261029-m1-good`.
   The target changes from `old line` to `new line`, the inbox entry disappears
   and the remote records the approval commit.
4. In a fresh copy, run `knowledge-review reject 20261029-m1-good "not needed"`.
   Look under `knowledge/rejected/` for the proposal and dated reason.

## Gotchas

The date filter follows Git changes.

Approval and rejection apply to proposal IDs.

Use a fresh fixture for each decision because each consumes its inbox entry.
