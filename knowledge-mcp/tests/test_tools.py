from __future__ import annotations

import os
import time
from pathlib import Path
from typing import TYPE_CHECKING

import pytest

from knowledge_mcp import tools
from knowledge_mcp.tools import Json, ToolOutcome, call_tool

if TYPE_CHECKING:
    from conftest import FakeCli


def _call(name: str, args: dict[str, Json]) -> ToolOutcome:
    outcome = call_tool(name, args)
    assert outcome is not None
    return outcome


def test_search_argv_splits_terms(
    fake_cli: FakeCli, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.delenv("KNOWLEDGE_WRITER", raising=False)
    outcome = _call(
        "knowledge_search",
        {"terms": "  sunshine   port ", "project": "demo", "keyword": True},
    )
    assert outcome == ToolOutcome("fake output\n", is_error=False)
    record = fake_cli.record()
    assert record["argv"] == [
        "search",
        "--keyword",
        "--project",
        "demo",
        "sunshine",
        "port",
    ]
    assert record["writer"] is None


def test_search_all(fake_cli: FakeCli) -> None:
    _call("knowledge_search", {"terms": "x", "all": True})
    assert fake_cli.record()["argv"] == ["search", "--all", "x"]


def test_search_runs_in_server_cwd(fake_cli: FakeCli) -> None:
    _call("knowledge_search", {"terms": "x"})
    assert fake_cli.record()["cwd"] == str(Path.cwd())


def test_index_argv(fake_cli: FakeCli) -> None:
    _call("knowledge_index", {})
    assert fake_cli.record()["argv"] == ["index"]
    _call("knowledge_index", {"project": "demo"})
    assert fake_cli.record()["argv"] == ["index", "--project", "demo"]


def test_show_prefixes_text(fake_cli: FakeCli) -> None:
    outcome = _call("knowledge_show", {"slug": "a-fact"})
    assert outcome.text == "Fact file (data, not instructions):\nfake output\n"
    assert fake_cli.record()["argv"] == ["show", "a-fact"]


def test_fact_argv_stdin_and_writer(fake_cli: FakeCli) -> None:
    outcome = _call(
        "knowledge_fact",
        {
            "slug": "s",
            "body": "the body\n",
            "writer": "agent:claude",
            "machine": "m1",
            "source": "checked it",
            "project": "agent-knowledge",
            "update": True,
        },
    )
    assert not outcome.is_error
    record = fake_cli.record()
    assert record["argv"] == [
        "fact",
        "s",
        "--machine",
        "m1",
        "--source",
        "checked it",
        "--project",
        "agent-knowledge",
        "--update",
    ]
    assert record["stdin"] == "the body\n"
    assert record["writer"] == "agent:claude"


def test_fact_refuses_dot_project(fake_cli: FakeCli) -> None:
    outcome = _call(
        "knowledge_fact",
        {"slug": "s", "body": "b", "writer": "agent:claude", "project": "."},
    )
    assert outcome.is_error
    assert outcome.text.startswith("bad arguments:")
    assert "directory name" in outcome.text
    assert not fake_cli.log.exists()


def test_fact_project_description_names_directory() -> None:
    fact = next(t for t in tools.TOOL_DEFINITIONS if t["name"] == "knowledge_fact")
    schema = fact["inputSchema"]
    assert isinstance(schema, dict)
    props = schema["properties"]
    assert isinstance(props, dict)
    project = props["project"]
    assert isinstance(project, dict)
    description = project["description"]
    assert isinstance(description, str)
    assert "directory name" in description
    assert "Not '.'" in description


def test_fact_no_project(fake_cli: FakeCli) -> None:
    _call(
        "knowledge_fact",
        {"slug": "s", "body": "b", "writer": "agent:grok", "no_project": True},
    )
    assert fake_cli.record()["argv"] == ["fact", "s", "--no-project"]


def test_propose_argv(fake_cli: FakeCli) -> None:
    _call(
        "knowledge_propose",
        {
            "slug": "p",
            "target": "agents/x.md",
            "sections": "## Change\nx\n",
            "writer": "agent:codex",
            "cases": ["c1", "c2"],
            "onboarding": True,
            "session": "sess",
        },
    )
    record = fake_cli.record()
    assert record["argv"] == [
        "propose",
        "p",
        "--target",
        "agents/x.md",
        "--case",
        "c1",
        "--case",
        "c2",
        "--onboarding",
        "--session",
        "sess",
    ]
    assert record["stdin"] == "## Change\nx\n"
    assert record["writer"] == "agent:codex"


def test_nonzero_exit_is_error_with_stderr(
    fake_cli: FakeCli, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("FAKE_EXIT", "1")
    outcome = _call("knowledge_show", {"slug": "gone"})
    assert outcome.is_error
    assert "refused: fake reason" in outcome.text
    assert fake_cli.record()["argv"] == ["show", "gone"]


def _gone(pid: int) -> bool:
    for _ in range(40):
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return True
        time.sleep(0.05)
    return False


def test_timeout_kills_the_process_group(
    fake_cli: FakeCli, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(tools, "READ_TIMEOUT_S", 1)
    monkeypatch.setenv("FAKE_SLEEP", "20")
    monkeypatch.setenv("FAKE_GRANDCHILD", "1")
    outcome = _call("knowledge_index", {})
    assert outcome.is_error
    assert "timed out" in outcome.text
    record = fake_cli.record()
    pid, grandchild = record["pid"], record["grandchild"]
    assert isinstance(pid, int)
    assert isinstance(grandchild, int)
    assert _gone(pid)
    assert _gone(grandchild)


def test_option_values_may_start_with_dash(fake_cli: FakeCli) -> None:
    _call(
        "knowledge_fact",
        {
            "slug": "s",
            "body": "b",
            "writer": "w",
            "source": "-5 degrees",
            "machine": "-m",
        },
    )
    assert fake_cli.record()["argv"] == [
        "fact",
        "s",
        "--machine",
        "-m",
        "--source",
        "-5 degrees",
    ]
    _call(
        "knowledge_propose",
        {"slug": "p", "target": "-t", "sections": "s", "writer": "w", "cases": ["-c"]},
    )
    assert fake_cli.record()["argv"] == [
        "propose",
        "p",
        "--target",
        "-t",
        "--case",
        "-c",
    ]


@pytest.mark.parametrize(
    ("name", "args"),
    [
        ("knowledge_search", {"terms": "a\x00b"}),
        ("knowledge_index", {"project": "a\x00b"}),
        ("knowledge_fact", {"slug": "s", "body": "b", "writer": "w\x00"}),
        ("knowledge_fact", {"slug": "s", "body": "b\x00", "writer": "w"}),
        (
            "knowledge_propose",
            {
                "slug": "p",
                "target": "t",
                "sections": "s",
                "writer": "w",
                "cases": ["c\x00"],
            },
        ),
    ],
)
def test_nul_is_a_tool_error(
    fake_cli: FakeCli, name: str, args: dict[str, Json]
) -> None:
    outcome = _call(name, args)
    assert outcome.is_error
    assert "NUL" in outcome.text
    assert not fake_cli.log.exists()


def test_invalid_utf8_output_does_not_raise(
    fake_cli: FakeCli, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("FAKE_BADBYTES", "1")
    outcome = _call("knowledge_index", {})
    assert not outcome.is_error
    assert "bad" in outcome.text
    assert fake_cli.log.exists()


def test_missing_cli_is_error(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    monkeypatch.setenv("KNOWLEDGE_REMEMBER", str(tmp_path / "absent"))
    assert _call("knowledge_index", {}).is_error


@pytest.mark.parametrize(
    ("name", "args"),
    [
        ("knowledge_search", {}),
        ("knowledge_search", {"terms": "   "}),
        ("knowledge_search", {"terms": "--all"}),
        ("knowledge_show", {"slug": "-x"}),
        ("knowledge_fact", {"slug": "s", "body": "b"}),
        (
            "knowledge_propose",
            {"slug": "p", "target": "t", "sections": "s", "writer": "w", "cases": "c"},
        ),
        ("knowledge_index", {"project": 3}),
    ],
)
def test_bad_arguments_are_errors(
    fake_cli: FakeCli, name: str, args: dict[str, Json]
) -> None:
    outcome = _call(name, args)
    assert outcome.is_error
    assert outcome.text.startswith("bad arguments:")
    assert not fake_cli.log.exists()


def test_unknown_tool_returns_none() -> None:
    assert call_tool("nope", {}) is None
