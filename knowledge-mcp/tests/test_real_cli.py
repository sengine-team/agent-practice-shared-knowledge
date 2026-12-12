"""Exercise MCP against the real CLI in a disposable home and Git checkout."""

from __future__ import annotations

import json
import shutil
import subprocess
from pathlib import Path
from typing import TYPE_CHECKING

import pytest

from knowledge_mcp.tools import LINES_PREFIX, SHOW_PREFIX, ToolOutcome, call_tool

if TYPE_CHECKING:
    from knowledge_mcp.protocol import Json

REPO_ROOT = Path(__file__).resolve().parents[2]
REAL_CLI = REPO_ROOT / "knowledge-sync" / "bin" / "knowledge-remember"
FACT = (
    "---\nmachine: test-host\nverified: 2026-11-01\nsource: smoke\n"
    "project: demo\n---\nSunshine listens on port 47989.\n"
)


def _git(repo: Path, *args: str) -> str:
    git = shutil.which("git") or "git"
    target = str(repo)
    if repo.drive:
        target = subprocess.check_output(["cygpath", "-u", target], text=True).strip()
    return subprocess.run(
        [git, "-C", target, *args], check=True, capture_output=True, text=True
    ).stdout


@pytest.fixture
def data_repo(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    home = tmp_path / "home"
    config = home / "config" / "agent-knowledge"
    config.mkdir(parents=True)
    bash_home = home.as_posix()
    if home.drive:
        bash_home = subprocess.check_output(
            ["cygpath", "-u", str(home)], text=True
        ).strip()
    monkeypatch.setenv("HOME", bash_home)
    monkeypatch.setenv("XDG_CONFIG_HOME", f"{bash_home}/config")
    monkeypatch.setenv("XDG_DATA_HOME", f"{bash_home}/data")
    monkeypatch.setenv("XDG_STATE_HOME", f"{bash_home}/state")
    monkeypatch.setenv("GIT_CONFIG_GLOBAL", "/dev/null")
    monkeypatch.setenv("GIT_CONFIG_SYSTEM", "/dev/null")
    monkeypatch.setenv("GIT_TERMINAL_PROMPT", "0")
    for key in (
        "GIT_AUTHOR_NAME",
        "GIT_AUTHOR_EMAIL",
        "GIT_AUTHOR_DATE",
        "GIT_COMMITTER_NAME",
        "GIT_COMMITTER_EMAIL",
        "GIT_COMMITTER_DATE",
        "KNOWLEDGE_CONFIG",
        "KNOWLEDGE_HOSTNAME",
        "KNOWLEDGE_REPO",
        "KNOWLEDGE_SEMANTIC_URL",
    ):
        monkeypatch.delenv(key, raising=False)

    repo = home / "data" / "facts checkout"
    (config / "config.json").write_text(
        json.dumps({"version": 1, "facts_repo": repo.name, "host": "test-host"})
    )
    for sub in ("knowledge/facts", "knowledge/inbox", "agents/cases"):
        (repo / sub).mkdir(parents=True)
    (repo / "knowledge" / "facts" / "sunshine-port.md").write_text(FACT, newline="\n")
    (repo / "agents" / "cases" / "case-one.md").write_text("# Case one\n")
    _git(repo, "init", "-q", "-b", "main")
    _git(repo, "config", "core.autocrlf", "false")
    _git(repo, "config", "core.filemode", "false")
    _git(repo, "config", "user.name", "Owner")
    _git(repo, "config", "user.email", "owner@example.invalid")
    _git(repo, "add", "-A")
    _git(repo, "commit", "-q", "-m", "seed")
    assert (
        _git(
            repo,
            "status",
            "--porcelain",
            "--untracked-files=all",
            "--ignored",
            "--",
            "knowledge/facts",
        )
        == ""
    )

    monkeypatch.setenv("KNOWLEDGE_REMEMBER", str(REAL_CLI))
    monkeypatch.chdir(tmp_path)
    return repo


def _call(name: str, args: dict[str, Json]) -> ToolOutcome:
    outcome = call_tool(name, args)
    assert outcome is not None
    return outcome


def test_search_finds_the_fact(data_repo: Path) -> None:
    outcome = _call("knowledge_search", {"terms": "sunshine", "keyword": True})
    assert not outcome.is_error, outcome.text
    assert (data_repo / ".git" / "knowledge-search.sqlite").is_file(), (
        sorted(p.name for p in (data_repo / ".git").iterdir()),
        outcome.text,
        outcome.diagnostics,
    )
    bash = shutil.which("bash")
    assert bash is not None
    direct = subprocess.run(
        [bash, REAL_CLI.as_posix(), "search", "--keyword", "sunshine"],
        check=False,
        capture_output=True,
        text=True,
    )
    assert direct.returncode == 0, (direct.args, direct.stdout, direct.stderr)
    assert "sunshine-port [demo]" in direct.stdout
    assert outcome.text == LINES_PREFIX + direct.stdout


def test_search_later_dash_term_is_a_word_not_an_option(data_repo: Path) -> None:
    (data_repo / "knowledge" / "facts" / "flag-fact.md").write_text(
        FACT.replace(
            "Sunshine listens on port 47989.", "Sunshine beacon accepts --all here."
        ).replace("project: demo", "project: other"),
        newline="\n",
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
    assert lines[0].startswith("sunshine-port"), lines


def test_search_boosts_crlf_fact(data_repo: Path) -> None:
    (data_repo / "knowledge" / "facts" / "sunshine-port.md").write_text(
        FACT, newline="\r\n"
    )
    (data_repo / "knowledge" / "facts" / "flag-fact.md").write_text(
        FACT.replace(
            "Sunshine listens on port 47989.", "Sunshine beacon accepts --all here."
        ).replace("project: demo", "project: other"),
        newline="\r\n",
    )
    outcome = _call(
        "knowledge_search",
        {"terms": "sunshine --all", "project": "demo", "keyword": True},
    )
    assert not outcome.is_error, outcome.text
    lines = outcome.text.removeprefix(LINES_PREFIX).splitlines()
    assert lines[0] == "sunshine-port [demo]: Sunshine listens on port 47989.", lines
    assert lines[1] == "flag-fact [other]: Sunshine beacon accepts --all here.", lines


@pytest.mark.usefixtures("data_repo")
def test_index_lists_the_fact() -> None:
    outcome = _call("knowledge_index", {})
    assert not outcome.is_error, outcome.text
    assert outcome.text.startswith(LINES_PREFIX)
    assert "sunshine-port [demo]" in outcome.text


def test_index_and_search_limits(data_repo: Path) -> None:
    for i in range(1, 29):
        (data_repo / "knowledge" / "facts" / f"bulk-{i:02d}.md").write_text(
            FACT.replace("Sunshine listens on port 47989.", f"Bulk entry {i:02d}."),
            newline="\n",
        )
    bounded = _call("knowledge_index", {})
    assert not bounded.is_error, bounded.text
    lines = bounded.text.removeprefix(LINES_PREFIX).splitlines()
    assert len(lines) == 26
    assert "showing 25 of 29 facts" in lines[-1]
    full = _call("knowledge_index", {"all": True})
    assert not full.is_error, full.text
    assert len(full.text.removeprefix(LINES_PREFIX).splitlines()) == 29
    capped = _call(
        "knowledge_search",
        {"terms": "bulk", "all": True, "limit": 4, "keyword": True},
    )
    assert not capped.is_error, capped.text
    assert len(capped.text.removeprefix(LINES_PREFIX).splitlines()) == 4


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
    assert "\nscope: project:demo\n" in text
    assert "\nwriter: agent:claude\n" in text
    assert "\nmachine: test-host\n" in text
    assert "The router is at 192.168.1.1." in text
    assert outcome.diagnostics == ""


def test_fact_writes_a_typed_scope(data_repo: Path) -> None:
    outcome = _call(
        "knowledge_fact",
        {
            "slug": "host-fact",
            "body": "The host is available.\n",
            "writer": "agent:claude",
            "scope": "host:test-host",
            "source": "checked in smoke test",
        },
    )
    assert not outcome.is_error, outcome.text
    text = (data_repo / "knowledge" / "facts" / "host-fact.md").read_text()
    assert "\nscope: host:test-host\n" in text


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
    assert outcome.diagnostics == ""
