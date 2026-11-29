"""Smoke tests: each tool against the real knowledge-remember and a temporary data repo.

The MCP tools cannot pass --no-sync, so the CLI runs from a copy with no knowledge-sync
beside it, and the PATH holds a stub that records the call instead of pushing anything.
The copy includes the CLI's libraries from knowledge-sync/lib and knowledge-server/lib.
"""

from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path

import pytest

from knowledge_mcp.tools import LINES_PREFIX, SHOW_PREFIX, Json, ToolOutcome, call_tool

REPO_ROOT = Path(__file__).resolve().parents[2]
REAL_CLI = REPO_ROOT / "knowledge-sync" / "bin" / "knowledge-remember"
SYNC_LIB = REPO_ROOT / "knowledge-sync" / "lib"
SERVER_LIB = REPO_ROOT / "knowledge-server" / "lib"
FACT = (
    "---\nmachine: omarchy-main\nverified: 2026-11-01\nsource: smoke\n"
    "project: demo\n---\nSunshine listens on port 47989.\n"
)


def _git(repo: Path, *args: str) -> None:
    subprocess.run(["git", "-C", str(repo), *args], check=True, capture_output=True)


@pytest.fixture
def data_repo(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    tree = tmp_path / "tree"
    bin_dir = tree / "knowledge-sync" / "bin"
    bin_dir.mkdir(parents=True)
    cli = bin_dir / "knowledge-remember"
    shutil.copy2(REAL_CLI, cli)
    shutil.copytree(SYNC_LIB, tree / "knowledge-sync" / "lib")
    shutil.copytree(SERVER_LIB, tree / "knowledge-server" / "lib")

    stub_dir = tmp_path / "stubbin"
    stub_dir.mkdir()
    sync_log = tmp_path / "sync.log"
    stub = stub_dir / "knowledge-sync"
    stub.write_text(f'#!/bin/sh\necho called >>"{sync_log}"\n')
    stub.chmod(0o755)

    repo = tmp_path / "data"
    for sub in ("knowledge/facts", "knowledge/inbox", "agents/cases"):
        (repo / sub).mkdir(parents=True)
    (repo / "knowledge" / "facts" / "sunshine-port.md").write_text(FACT)
    (repo / "agents" / "cases" / "case-one.md").write_text("# Case one\n")
    _git(repo, "init", "-q", "-b", "main")
    _git(repo, "add", "-A")
    identity = {
        "GIT_AUTHOR_NAME": "Owner",
        "GIT_AUTHOR_EMAIL": "owner@example.invalid",
        "GIT_COMMITTER_NAME": "Owner",
        "GIT_COMMITTER_EMAIL": "owner@example.invalid",
    }
    for key, value in identity.items():
        monkeypatch.setenv(key, value)
    _git(repo, "commit", "-q", "-m", "seed")

    home = tmp_path / "home"
    home.mkdir()
    monkeypatch.setenv("HOME", str(home))
    monkeypatch.setenv("KNOWLEDGE_REMEMBER", str(cli))
    monkeypatch.setenv("KNOWLEDGE_REPO", str(repo))
    monkeypatch.setenv("KNOWLEDGE_SEMANTIC_URL", "")
    monkeypatch.setenv("KNOWLEDGE_HOSTNAME", "test-host")
    monkeypatch.setenv("PATH", f"{stub_dir}{os.pathsep}{os.environ['PATH']}")
    monkeypatch.chdir(tmp_path)
    return repo


def _call(name: str, args: dict[str, Json]) -> ToolOutcome:
    outcome = call_tool(name, args)
    assert outcome is not None
    return outcome


@pytest.mark.usefixtures("data_repo")
def test_search_finds_the_fact() -> None:
    outcome = _call("knowledge_search", {"terms": "sunshine", "keyword": True})
    assert not outcome.is_error, outcome.text
    assert outcome.text.startswith(LINES_PREFIX)
    assert "sunshine-port" in outcome.text


def test_search_later_dash_term_is_a_word_not_an_option(data_repo: Path) -> None:
    (data_repo / "knowledge" / "facts" / "flag-fact.md").write_text(
        FACT.replace(
            "Sunshine listens on port 47989.", "Sunshine beacon accepts --all here."
        ).replace("project: demo", "project: other")
    )
    # If "--all" were read as an option, --project demo would make the CLI refuse it.
    outcome = _call(
        "knowledge_search",
        {"terms": "sunshine --all", "project": "demo", "keyword": True},
    )
    assert not outcome.is_error, outcome.text
    lines = outcome.text.removeprefix(LINES_PREFIX).splitlines()
    # "--all" was searched as a word: it alone matches flag-fact.
    assert any(line.startswith("flag-fact") for line in lines)
    # flag-fact matches both words, so it outranks sunshine-port without the boost.
    unboosted = _call(
        "knowledge_search", {"terms": "sunshine --all", "all": True, "keyword": True}
    )
    assert (
        unboosted.text.removeprefix(LINES_PREFIX)
        .splitlines()[0]
        .startswith("flag-fact")
    )
    # The demo boost is still on: the tagged fact comes first despite the rank.
    assert lines[0].startswith("sunshine-port")


@pytest.mark.usefixtures("data_repo")
def test_index_lists_the_fact() -> None:
    outcome = _call("knowledge_index", {})
    assert not outcome.is_error, outcome.text
    assert outcome.text.startswith(LINES_PREFIX)
    assert "sunshine-port [demo]" in outcome.text


@pytest.mark.usefixtures("data_repo")
def test_show_has_the_data_prefix() -> None:
    outcome = _call("knowledge_show", {"slug": "sunshine-port"})
    assert not outcome.is_error, outcome.text
    assert outcome.text.startswith(SHOW_PREFIX)
    assert "port 47989" in outcome.text


def test_fact_writes_the_file_with_its_project(data_repo: Path) -> None:
    outcome = _call(
        "knowledge_fact",
        {
            "slug": "new-fact",
            "body": "The router is at 192.168.1.1.\n",
            "writer": "agent:claude",
            "project": "demo",
            "source": "checked in smoke test",
        },
    )
    assert not outcome.is_error, outcome.text
    text = (data_repo / "knowledge" / "facts" / "new-fact.md").read_text()
    assert "\nproject: demo\n" in text
    assert "The router is at 192.168.1.1." in text
    assert (data_repo.parent / "sync.log").read_text() == "called\n"


def test_propose_writes_an_inbox_file(data_repo: Path) -> None:
    outcome = _call(
        "knowledge_propose",
        {
            "slug": "prefer-x",
            "target": "agents/AGENTS.md",
            "sections": (
                "## Change\n```diff\n--- /dev/null\n+++ b/agents/AGENTS.md\n"
                "@@ -0,0 +1 @@\n+Use x.\n```\n"
                "## Failure\nY broke.\n## Cause\nZ.\n"
                "## Risk\nLow.\n## Case results\nRe-ran case-one: pass.\n"
            ),
            "writer": "agent:claude",
            "cases": ["agents/cases/case-one.md"],
        },
    )
    assert not outcome.is_error, outcome.text
    written = [p for p in (data_repo / "knowledge" / "inbox").iterdir() if p.is_file()]
    assert len(written) == 1
    assert "prefer-x" in written[0].name
    assert "agents/AGENTS.md" in written[0].read_text()
    assert (data_repo.parent / "sync.log").read_text() == "called\n"
