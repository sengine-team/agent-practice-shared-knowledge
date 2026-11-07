"""Read fact files from a repository checkout."""

from __future__ import annotations

import hashlib
from dataclasses import dataclass
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from pathlib import Path

FACTS_SUBDIR = "knowledge/facts"


@dataclass(frozen=True, slots=True)
class Fact:
    slug: str
    body: str
    first: str
    sha: str

    @property
    def text(self) -> str:
        """Text to embed: the slug as words, a newline, then the body."""
        return self.slug.replace("-", " ") + "\n" + self.body


def parse_fact(slug: str, raw: bytes) -> Fact:
    lines = raw.decode("utf-8", errors="replace").splitlines()
    body_lines = lines
    if lines and lines[0].strip() == "---":
        for i in range(1, len(lines)):
            if lines[i].strip() == "---":
                body_lines = lines[i + 1 :]
                break
    first = next((ln.strip() for ln in body_lines if ln.strip()), "")
    return Fact(
        slug=slug,
        body="\n".join(body_lines).strip("\n"),
        first=first,
        sha=hashlib.sha256(raw).hexdigest(),
    )


def read_facts(repo: Path) -> list[Fact]:
    facts_dir = repo / FACTS_SUBDIR
    if not facts_dir.is_dir():
        return []
    return [
        parse_fact(path.stem, path.read_bytes())
        for path in sorted(facts_dir.glob("*.md"))
    ]
