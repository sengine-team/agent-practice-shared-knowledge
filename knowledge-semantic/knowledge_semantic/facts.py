"""Read fact files from a repository checkout."""

from __future__ import annotations

import hashlib
import re
from dataclasses import dataclass
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from pathlib import Path

FACTS_SUBDIR = "knowledge/facts"
PROJECT_RE = re.compile(r"[A-Za-z0-9_][A-Za-z0-9._-]{0,99}")
_PROJECT_KEY = "project:"


@dataclass(frozen=True, slots=True)
class Fact:
    slug: str
    body: str
    first: str
    sha: str
    project: str | None = None

    @property
    def text(self) -> str:
        """Text to embed: the slug as words, a newline, then the body."""
        return self.slug.replace("-", " ") + "\n" + self.body


def _frontmatter_project(lines: list[str]) -> str | None:
    """The first `project:` line's value, or None when absent or not a valid name.

    Trims spaces, tabs and carriage returns around the value, as fact-check.sh does,
    so `project:name` and `project:  name ` both read as `name`.
    """
    for line in lines:
        if line.startswith(_PROJECT_KEY):
            value = line[len(_PROJECT_KEY) :].strip(" \t\r")
            return value if PROJECT_RE.fullmatch(value) else None
    return None


def parse_fact(slug: str, raw: bytes) -> Fact:
    # Split on "\n" only and compare raw lines, as fact-check.sh does: `--- ` and
    # `---\r` are not fences.
    lines = raw.decode("utf-8", errors="replace").split("\n")
    if lines[-1] == "":
        lines.pop()
    body_lines = [ln.removesuffix("\r") for ln in lines]
    project: str | None = None
    # `first` mirrors first_body_line in knowledge-remember (awk): a line 1 of exactly
    # `---` opens frontmatter, the next exact `---` closes it, and without a close
    # there is no body line at all. The first line with a field (not only spaces and
    # tabs) is kept raw, minus a trailing "\r"; a "\r" line is not empty.
    first_from = 0
    if lines and lines[0] == "---":
        close = next((i for i in range(1, len(lines)) if lines[i] == "---"), None)
        if close is None:
            first_from = len(lines)
        else:
            first_from = close + 1
            body_lines = body_lines[close + 1 :]
            project = _frontmatter_project(lines[1:close])
    first = next((ln for ln in lines[first_from:] if ln.strip(" \t")), "")
    first = first.removesuffix("\r")
    return Fact(
        slug=slug,
        body="\n".join(body_lines).strip("\n"),
        first=first,
        sha=hashlib.sha256(raw).hexdigest(),
        project=project,
    )


def read_facts(repo: Path) -> list[Fact]:
    facts_dir = repo / FACTS_SUBDIR
    if not facts_dir.is_dir():
        return []
    return [
        parse_fact(path.stem, path.read_bytes())
        for path in sorted(facts_dir.glob("*.md"))
    ]
