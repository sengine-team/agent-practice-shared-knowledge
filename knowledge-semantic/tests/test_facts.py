from __future__ import annotations

import hashlib
import subprocess
from typing import TYPE_CHECKING

import pytest

from knowledge_semantic.facts import parse_fact, read_facts

if TYPE_CHECKING:
    from pathlib import Path


def test_parse_strips_frontmatter_and_finds_first_line() -> None:
    raw = b"---\nkind: fact\n---\n\nFirst line.\nSecond.\n"
    fact = parse_fact("some-slug", raw)
    assert fact.first == "First line."
    assert "kind" not in fact.body
    assert fact.body.splitlines()[-1] == "Second."
    assert fact.sha == "body:" + hashlib.sha256(b"First line.\nSecond.").hexdigest()
    assert fact.raw_sha == hashlib.sha256(raw).hexdigest()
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


def test_parse_fact_scope_and_project_alias() -> None:
    scoped = parse_fact("s", b"---\nkind: fact\nscope: host:omarchy-main\n---\nBody.\n")
    legacy = parse_fact("s", b"---\nkind: fact\nproject: agent-knowledge\n---\nBody.\n")
    project_scope = parse_fact("s", b"---\nscope: project:demo\n---\nBody.\n")
    assert (scoped.scope, scoped.project) == ("host:omarchy-main", None)
    assert (legacy.scope, legacy.project) == (
        "project:agent-knowledge",
        "agent-knowledge",
    )
    assert (project_scope.scope, project_scope.project) == ("project:demo", "demo")


def test_bad_scope_value_stays_none() -> None:
    fact = parse_fact("s", b"---\nscope: Host:demo\n---\nBody.\n")
    assert fact.scope is None


@pytest.mark.parametrize(
    "raw",
    [
        b"---\nscope: host:one\nscope: host:two\n---\nBody.\n",
        b"---\nscope: host:one\nproject: demo\n---\nBody.\n",
        b"---\nscope: host:one\nscope: host:two\nproject: demo\n---\nBody.\n",
        b"---\nproject: one\nproject: two\n---\nBody.\n",
    ],
)
def test_mixed_or_duplicate_scope_metadata_stays_unscoped(raw: bytes) -> None:
    fact = parse_fact("s", raw)
    assert fact.scope is None
    assert fact.project is None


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
    assert fact.first == "--- "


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
    assert fact.first == ""
    assert fact.body == "---\nproject: demo\nBody."


def test_bad_project_value_stays_none() -> None:
    fact = parse_fact("s", b"---\nproject: a b\n---\nBody.\n")
    assert fact.project is None
    assert fact.body == "Body."


# Copied from first_body_line in knowledge-sync/bin/knowledge-remember.
_AWK_FIRST = (
    'NR == 1 && $0 == "---" { fm = 1; next }'
    ' fm && $0 == "---" { fm = 0; next }'
    " !fm && NF { print; exit }"
)


def _awk_first(raw: bytes) -> str:
    done = subprocess.run(
        ["awk", _AWK_FIRST], input=raw, capture_output=True, check=True
    )
    return done.stdout.decode("utf-8", errors="replace").removesuffix("\n")


@pytest.mark.parametrize(
    "raw",
    [
        b"---\nkind: fact\n---\n  padded line  \nnext\n",
        b"---\nkind: fact\n---\n\t tab\t\n",
        b"   leading\ntext\n",
        b"---\nproject: demo\nBody.\n",
        b"---\nproject: demo\n",
        b"--- \nproject: demo\n---\nBody.\n",
        b"---\n---\n \t \n\nlate\n",
        b"---\nk: v\n---\nwith cr\r\nnext\n",
    ],
)
def test_first_equals_the_awk_reader(raw: bytes) -> None:
    expected = _awk_first(raw).removesuffix("\r")
    assert parse_fact("s", raw).first == expected


def test_padded_first_line_is_kept_raw() -> None:
    fact = parse_fact("s", b"---\nk: v\n---\n  padded  \n")
    assert fact.first == "  padded  "


def test_unclosed_frontmatter_gives_no_first_and_no_project() -> None:
    fact = parse_fact("s", b"---\nproject: demo\nBody.\n")
    assert fact.first == ""
    assert fact.project is None
