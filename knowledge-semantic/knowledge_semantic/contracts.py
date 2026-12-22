"""Scope grammar and the search focus shared by indexing and HTTP."""

from __future__ import annotations

import re
from dataclasses import dataclass

PROJECT_RE = re.compile(r"[A-Za-z0-9_][A-Za-z0-9._-]{0,99}")
SCOPE_RE = re.compile(r"[a-z]+:([A-Za-z0-9_][A-Za-z0-9._-]{0,99})")


class IndexNotReadyError(RuntimeError):
    """The published vectors are incompatible with the query embedder."""


@dataclass(frozen=True, slots=True)
class SearchFocus:
    """Which facts lead a ranked search. An explicit scope wins over a project."""

    project: str | None = None
    scope: str | None = None

    def target_scope(self) -> str | None:
        if self.scope is not None:
            return self.scope
        if self.project is not None:
            return f"project:{self.project}"
        return None
