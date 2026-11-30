"""Read fact files from a repository checkout."""

from __future__ import annotations

import hashlib
import os
import re
import subprocess
from dataclasses import dataclass
from io import BytesIO
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from pathlib import Path

FACTS_SUBDIR = "knowledge/facts"
GIT_TIMEOUT_SECONDS = 10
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


def read_committed_facts(repo: Path, commit: str) -> list[Fact]:
    """Read fact blobs from one Git tree, even if the checkout changes."""
    git = ["git", "--no-replace-objects", "-C", str(repo)]
    entries = subprocess.run(
        [*git, "ls-tree", "-rz", "--full-tree", commit, "--", FACTS_SUBDIR + "/"],
        check=True,
        capture_output=True,
        timeout=GIT_TIMEOUT_SECONDS,
    ).stdout
    blobs: list[tuple[str, bytes]] = []
    prefix = os.fsencode(FACTS_SUBDIR + "/")
    for entry in entries.split(b"\0"):
        metadata, _, path = entry.partition(b"\t")
        name = path.removeprefix(prefix)
        if metadata.startswith(b"100") and b"/" not in name and name.endswith(b".md"):
            blobs.append((os.fsdecode(name[:-3]), metadata.split()[-1]))
    if not blobs:
        return []

    stream = BytesIO(
        subprocess.run(
            [*git, "cat-file", "--batch"],
            input=b"\n".join(oid for _, oid in blobs) + b"\n",
            check=True,
            capture_output=True,
            timeout=GIT_TIMEOUT_SECONDS,
        ).stdout
    )
    facts: list[Fact] = []
    for slug, oid in blobs:
        header = stream.readline().split()
        if len(header) != 3 or header[:2] != [oid, b"blob"]:
            msg = f"could not read committed fact {slug} from {commit}"
            raise ValueError(msg)
        size = int(header[2])
        raw = stream.read(size)
        if len(raw) != size or stream.read(1) != b"\n":
            msg = f"incomplete Git blob for fact {slug} from {commit}"
            raise ValueError(msg)
        facts.append(parse_fact(slug, raw))
    return facts
