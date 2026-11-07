from __future__ import annotations

import hashlib
from typing import TYPE_CHECKING

from knowledge_semantic.facts import parse_fact, read_facts

if TYPE_CHECKING:
    from pathlib import Path


def test_parse_strips_frontmatter_and_finds_first_line() -> None:
    raw = b"---\nkind: fact\n---\n\nFirst line.\nSecond.\n"
    fact = parse_fact("some-slug", raw)
    assert fact.first == "First line."
    assert "kind" not in fact.body
    assert fact.body.splitlines()[-1] == "Second."
    assert fact.sha == hashlib.sha256(raw).hexdigest()
    assert fact.text.startswith("some slug\n")


def test_parse_without_frontmatter() -> None:
    assert parse_fact("x", b"just text\n").first == "just text"


def test_read_facts_sorted(repo: Path) -> None:
    assert [f.slug for f in read_facts(repo)] == [
        "backup-schedule",
        "gpu-vram",
        "printer-ip",
    ]


def test_read_facts_missing_dir(tmp_path: Path) -> None:
    assert read_facts(tmp_path) == []
