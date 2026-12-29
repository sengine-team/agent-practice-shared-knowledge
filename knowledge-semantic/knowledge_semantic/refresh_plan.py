"""Decide which stored facts a refresh must embed, retag or remove."""

from __future__ import annotations

from dataclasses import dataclass
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from knowledge_semantic.facts import Fact


@dataclass(frozen=True, slots=True)
class RefreshCounts:
    added: int = 0
    updated: int = 0
    removed: int = 0
    unchanged: int = 0


@dataclass(frozen=True, slots=True)
class RefreshPlan:
    to_embed: list[Fact]
    to_retag: list[Fact]
    to_remove: list[str]
    counts: RefreshCounts


def plan_refresh(
    facts: list[Fact],
    stored_rows: list[tuple[str, str, str, str | None, str | None]],
    *,
    same_model: bool,
) -> RefreshPlan:
    stored = {
        slug: (sha, first, project, scope)
        for slug, sha, first, project, scope in stored_rows
    }
    to_embed: list[Fact] = []
    to_retag: list[Fact] = []
    added = updated = unchanged = 0
    for fact in facts:
        previous = stored.get(fact.slug)
        if previous is None:
            added += 1
            to_embed.append(fact)
            continue

        sha, first, project, scope = previous
        if not same_model or (sha != fact.sha and sha != fact.raw_sha):
            updated += 1
            to_embed.append(fact)
        else:
            unchanged += 1
            if (
                sha != fact.sha
                or first != fact.first
                or project != fact.project
                or scope != fact.scope
            ):
                to_retag.append(fact)

    current = {fact.slug for fact in facts}
    gone = [slug for slug in stored if slug not in current]
    counts = RefreshCounts(added, updated, len(gone), unchanged)
    # A model reset removes the stale rows before any vectors are written.
    return RefreshPlan(to_embed, to_retag, gone if same_model else [], counts)
