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


def test_parse_fact_project() -> None:
    raw = b"---\nkind: fact\nproject: agent-knowledge\n---\nBody.\n"
    fact = parse_fact("s", raw)
    assert fact.project == "agent-knowledge"
    assert "agent-knowledge" not in fact.text
    assert "project" not in fact.body


def test_parse_fact_project_trimmed_like_fact_check() -> None:
    for line in (
        b"project:agent-knowledge",
        b"project:   agent-knowledge  ",
        b"project:\tagent-knowledge\r",
    ):
        raw = b"---\nkind: fact\n" + line + b"\n---\nBody.\n"
        assert parse_fact("s", raw).project == "agent-knowledge", line


def test_parse_fact_no_project() -> None:
    assert parse_fact("s", b"---\nkind: fact\n---\nBody.\n").project is None
    assert parse_fact("s", b"project: x\n").project is None  # no frontmatter
    assert parse_fact("s", b"---\nkind: fact\n---\nproject: x\n").project is None
    assert parse_fact("s", b"---\nproject: bad name!\n---\nB\n").project is None


def test_padded_opener_is_not_frontmatter() -> None:
    fact = parse_fact("s", b"--- \nproject: demo\n---\nBody.\n")
    assert fact.project is None
    assert fact.first == "---"


def test_crlf_file_has_no_frontmatter() -> None:
    fact = parse_fact("s", b"---\r\nproject: demo\r\n---\r\nBody.\r\n")
    assert fact.project is None
    assert fact.first == "---"
    assert fact.body == "---\nproject: demo\n---\nBody."


def test_body_lines_lose_their_carriage_return() -> None:
    fact = parse_fact("s", b"one\r\ntwo\r\n")
    assert fact.body == "one\ntwo"
    assert fact.first == "one"


def test_carriage_return_only_line_is_not_empty() -> None:
    # Bash first_body_line counts "\r" as a field, so it stops on this line.
    fact = parse_fact("s", b"\r\nReal line.\n")
    assert fact.first == ""


def test_unclosed_frontmatter_is_not_frontmatter() -> None:
    # The server refuses these files (fact-check.sh: frontmatter is not closed).
    fact = parse_fact("s", b"---\nproject: demo\nBody.\n")
    assert fact.project is None
    assert fact.first == "---"
    assert fact.body == "---\nproject: demo\nBody."


def test_bad_project_value_stays_none() -> None:
    fact = parse_fact("s", b"---\nproject: a b\n---\nBody.\n")
    assert fact.project is None
    assert fact.body == "Body."
