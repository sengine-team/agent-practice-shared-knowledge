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
SCOPE_RE = re.compile(r"[a-z]+:([A-Za-z0-9_][A-Za-z0-9._-]{0,99})")
_PROJECT_KEY = "project:"
_SCOPE_KEY = "scope:"


@dataclass(frozen=True, slots=True)
class Fact:
    slug: str
    body: str
    first: str
    sha: str
    raw_sha: str
    project: str | None = None
    scope: str | None = None

    @property
    def text(self) -> str:
        """Text to embed: the slug as words, a newline, then the body."""
        return self.slug.replace("-", " ") + "\n" + self.body


def parse_fact(slug: str, raw: bytes) -> Fact:
    lines = _lines(raw)
    frontmatter, first_from = _frontmatter(lines)
    body_lines = [line.removesuffix("\r") for line in lines]
    scope: str | None = None
    project: str | None = None
    if frontmatter is not None:
        body_lines = body_lines[first_from:]
        scope, project = _metadata_scope(frontmatter)
    body = "\n".join(body_lines).strip("\n")
    return Fact(
        slug=slug,
        body=body,
        first=_first_body_line(lines, first_from),
        sha="body:" + hashlib.sha256(body.encode()).hexdigest(),
        raw_sha=hashlib.sha256(raw).hexdigest(),
        project=project,
        scope=scope,
    )


def _lines(raw: bytes) -> list[str]:
    # Split on "\n" only and compare raw lines, as fact-check.sh does: `--- ` and
    # `---\r` are not fences.
    lines = raw.decode("utf-8", errors="replace").split("\n")
    if lines[-1] == "":
        lines.pop()
    return lines


def _frontmatter(lines: list[str]) -> tuple[list[str] | None, int]:
    # `first` mirrors first_body_line in knowledge-remember (awk): a line 1 of exactly
    # `---` opens frontmatter, the next exact `---` closes it, and without a close
    # there is no body line at all. The first line with a field (not only spaces and
    # tabs) is kept raw, minus a trailing "\r"; a "\r" line is not empty.
    if not lines or lines[0] != "---":
        return None, 0
    close = next(
        (index for index in range(1, len(lines)) if lines[index] == "---"), None
    )
    if close is None:
        return None, len(lines)
    return lines[1:close], close + 1


def _metadata_scope(frontmatter: list[str]) -> tuple[str | None, str | None]:
    metadata = [
        line for line in frontmatter if line.startswith((_PROJECT_KEY, _SCOPE_KEY))
    ]
    if len(metadata) != 1:
        return None, None
    key, value = metadata[0].split(":", maxsplit=1)
    value = value.strip(" \t\r")
    if key == "scope" and SCOPE_RE.fullmatch(value):
        return value, value.removeprefix("project:") if value.startswith(
            "project:"
        ) else None
    if key == "project" and PROJECT_RE.fullmatch(value):
        return f"project:{value}", value
    return None, None


def _first_body_line(lines: list[str], first_from: int) -> str:
    first = next((line for line in lines[first_from:] if line.strip(" \t")), "")
    return first.removesuffix("\r")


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
