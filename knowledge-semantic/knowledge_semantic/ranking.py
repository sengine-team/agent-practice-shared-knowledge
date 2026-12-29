"""Rank one published snapshot of the vectors against a query."""

from __future__ import annotations

from dataclasses import dataclass
from typing import TYPE_CHECKING

import numpy as np

from knowledge_semantic.contracts import IndexNotReadyError

if TYPE_CHECKING:
    from numpy.typing import NDArray

    from knowledge_semantic.embedder import Embedder


@dataclass(frozen=True, slots=True)
class SearchResult:
    slug: str
    first: str
    score: float
    project: str | None = None
    scope: str | None = None


@dataclass(frozen=True, slots=True)
class SearchResponse:
    """Results and metadata from one published snapshot."""

    commit: str | None
    results: list[SearchResult]
    model: str | None = None


@dataclass(frozen=True, slots=True)
class Snapshot:
    key: tuple[str, str, str | None]
    commit: str
    model: str
    slugs: list[str]
    firsts: list[str]
    projects: list[str | None]
    scopes: list[str | None]
    matrix: NDArray[np.float32]


def rank(
    snap: Snapshot,
    query: str,
    k: int,
    embedder: Embedder,
    target_scope: str | None,
) -> SearchResponse:
    """Top k by similarity; with a target scope, its facts from the top 2k come first.

    The first k results are never hidden: the scope's facts lead, then the
    remaining first-k results follow in rank order.
    """
    if snap.model != embedder.model_name:
        msg = "index was built with a different model"
        raise IndexNotReadyError(msg)
    if not snap.slugs:
        return SearchResponse(snap.commit, [], snap.model)
    query_vec = embedder.embed([query])[0]
    if query_vec.shape[0] != snap.matrix.shape[1]:
        msg = "query dimension does not match the index; refresh required"
        raise IndexNotReadyError(msg)
    scores = snap.matrix @ query_vec
    ranked = [int(i) for i in np.argsort(-scores, kind="stable")[: 2 * k]]
    if target_scope is None:
        chosen = ranked[:k]
    else:
        chosen = [j for j in ranked if snap.scopes[j] == target_scope] + [
            j for j in ranked[:k] if snap.scopes[j] != target_scope
        ]
    results = [
        SearchResult(
            snap.slugs[j],
            snap.firsts[j],
            round(float(scores[j]), 4),
            snap.projects[j],
            snap.scopes[j],
        )
        for j in chosen
    ]
    return SearchResponse(snap.commit, results, snap.model)
