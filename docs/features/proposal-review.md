---
kind: feature
status: active
last_verified: 2026-12-28
actors: [human, llm]
surfaces: [cli]
---
# Audit facts and decide proposals

Review recent fact changes by date. Use the separate proposal inbox to decide
whether a suggested change should take effect.

## Sub-features

- `feat.audit` (human, llm / cli) lists changed facts and pending proposals as JSON.
- `feat.decide` (human / cli) approves a proposal or rejects it with a reason.
- `feat.auto-approve` (llm / cli) approves every waiting proposal and has an agent review the
  day's changes. `tests/test-knowledge-auto-approve.bash` drives both against a temporary server.
  `tests/test-knowledge-approval-record.bash` checks what the next run reports after an
  interrupted approval. `tests/test-knowledge-approval-delivery.bash` covers alert delivery and retry.

## How to get to it

Use `knowledge-review` against the facts checkout.

The verification skill's review suite supplies a temporary managed remote,
proposals and reviewer identity. Its prefilter suite checks local review windows
and reports. [Command reference](../../knowledge-sync/README.md#prefilter-changes-before-review)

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
5. In a local fixture with a clean fact-only commit, run
   `knowledge-review prefilter --range HEAD^..HEAD --no-sync --keyword --json`.
   Expect exit 0 and `"skip_llm": true`. Repeat with a case or rule change in
   the range. Expect exit 1 and `"skip_llm": false`.

## Gotchas

The date filter follows Git changes.

Approval and rejection apply to proposal IDs.

Use `knowledge-remember propose --scaffold` with a slug and target to print a
draft before submitting it. A managed approval rejects a patch with incorrect
hunk line counts. [Draft a proposal](../../knowledge-sync/README.md#draft-a-proposal)

Use a fresh fixture for each decision because each consumes its inbox entry.
