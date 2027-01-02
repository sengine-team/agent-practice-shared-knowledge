from __future__ import annotations

import hashlib
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import threading
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

import pytest

from knowledge_semantic import facts as semantic_facts
from knowledge_semantic.contracts import IndexNotReadyError, SearchFocus
from knowledge_semantic.index import (
    Index,
    default_db_path,
    head_commit,
)
from knowledge_semantic.refresh_plan import RefreshCounts
from tests.fakes import (
    FakeEmbedder,
    RankedEmbedder,
    commit_all,
    git,
    wait_until,
    write_fact,
)


def test_first_refresh_adds_all_and_records_commit(repo: Path, tmp_path: Path) -> None:
    index = Index(tmp_path / "state" / "index.sqlite")
    embedder = FakeEmbedder()
    counts = index.refresh(repo, embedder)
    assert counts == RefreshCounts(added=3, updated=0, removed=0, unchanged=0)
    assert index.commit() == head_commit(repo)
    assert index.model() == "fake-model"
    assert index.count() == 3
    assert (tmp_path / "state" / ".nobackup").is_file()


def test_second_refresh_reembeds_only_changed(repo: Path, tmp_path: Path) -> None:
    index = Index(tmp_path / "i.sqlite")
    embedder = FakeEmbedder()
    index.refresh(repo, embedder)
    embedder.texts_embedded.clear()
    write_fact(repo, "gpu-vram", "The GPU has 24 GB now.")
    head = commit_all(repo)
    counts = index.refresh(repo, embedder)
    assert counts == RefreshCounts(added=0, updated=1, removed=0, unchanged=2)
    assert len(embedder.texts_embedded) == 1
    assert index.commit() == head


def test_removed_fact_is_deleted(repo: Path, tmp_path: Path) -> None:
    index = Index(tmp_path / "i.sqlite")
    embedder = FakeEmbedder()
    index.refresh(repo, embedder)
    (repo / "knowledge" / "facts" / "printer-ip.md").unlink()
    commit_all(repo)
    counts = index.refresh(repo, embedder)
    assert counts.removed == 1
    assert index.count() == 2


def test_model_change_rebuilds_everything(repo: Path, tmp_path: Path) -> None:
    index = Index(tmp_path / "i.sqlite")
    index.refresh(repo, FakeEmbedder("a"))
    other = FakeEmbedder("b")
    counts = index.refresh(repo, other)
    assert counts == RefreshCounts(added=0, updated=3, removed=0, unchanged=0)
    assert len(other.texts_embedded) == 3
    assert index.model() == "b"


def test_search_orders_best_first(repo: Path, tmp_path: Path) -> None:
    index = Index(tmp_path / "i.sqlite")
    embedder = FakeEmbedder()
    index.refresh(repo, embedder)
    response = index.search("gpu vram", 2, embedder)
    assert response.commit == head_commit(repo)
    results = response.results
    assert len(results) == 2
    assert results[0].slug == "gpu-vram"
    assert results[0].first == "The GPU has 16 GB of VRAM."
    assert results[0].score >= results[1].score
    assert results[0].score == round(results[0].score, 4)


def test_search_empty_index(tmp_path: Path) -> None:
    assert Index(tmp_path / "i.sqlite").search("x", 5, FakeEmbedder()).results == []


def test_default_path_uses_xdg_state_home(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    monkeypatch.setenv("XDG_STATE_HOME", str(tmp_path))
    assert default_db_path() == tmp_path / "knowledge-semantic" / "index.sqlite"


def _many_facts(repo: Path, n: int) -> None:
    for i in range(n):
        write_fact(repo, f"bulk-{i:03d}", f"Bulk fact number {i}.")
    commit_all(repo, "bulk")


def test_refresh_embeds_in_chunks_and_commit_comes_last(
    repo: Path, tmp_path: Path
) -> None:
    _many_facts(repo, 67)  # 70 facts in total
    index = Index(tmp_path / "i.sqlite")
    embedder = FakeEmbedder()
    embedder.fail_on_call = 3
    with pytest.raises(RuntimeError):
        index.refresh(repo, embedder)
    assert embedder.batch_sizes == [32, 32]
    state = index.state()
    assert state.facts == 64  # progress survives the kill
    assert state.commit is None  # commit only after the last chunk

    embedder.fail_on_call = None
    counts = index.refresh(repo, embedder)
    assert counts == RefreshCounts(added=6, updated=0, removed=0, unchanged=64)
    assert index.state().commit == head_commit(repo)
    assert index.count() == 70


def test_model_change_killed_midway_resumes(repo: Path, tmp_path: Path) -> None:
    _many_facts(repo, 67)
    index = Index(tmp_path / "i.sqlite")
    index.refresh(repo, FakeEmbedder("a"))
    new = FakeEmbedder("b")
    new.fail_on_call = 2
    with pytest.raises(RuntimeError):
        index.refresh(repo, new)
    state = index.state()
    assert (state.model, state.commit, state.facts) == ("b", None, 32)
    new.fail_on_call = None
    index.refresh(repo, new)
    assert index.count() == 70
    assert index.state().commit == head_commit(repo)


def test_interrupted_incremental_refresh_hides_partial_rows_and_resumes(
    repo: Path, tmp_path: Path
) -> None:
    path = tmp_path / "i.sqlite"
    index = Index(path)
    embedder = FakeEmbedder()
    index.refresh(repo, embedder)
    reader = Index(path)
    assert reader.search("gpu", 50, FakeEmbedder()).results
    (repo / "knowledge" / "facts" / "printer-ip.md").unlink()
    write_fact(repo, "backup-schedule", "Backups run weekly.", project="backup")
    _many_facts(repo, 35)
    embedder.fail_on_call = 3  # Fail after one batch of the incremental refresh.

    with pytest.raises(RuntimeError, match="simulated kill"):
        index.refresh(repo, embedder)
    interrupted = reader.search("gpu", 50, FakeEmbedder())
    assert (interrupted.commit, interrupted.results) == (None, [])

    retry = FakeEmbedder()
    assert Index(path).refresh(repo, retry).removed == 1
    assert retry.batch_sizes == [4]
    response = reader.search("gpu", 50, FakeEmbedder())
    assert response.commit == head_commit(repo)
    results = {result.slug: result for result in response.results}
    assert len(results) == 37
    assert "printer-ip" not in results
    assert results["backup-schedule"].project == "backup"


def test_refresh_reads_committed_facts_with_dirty_working_tree(
    repo: Path, tmp_path: Path
) -> None:
    commit = head_commit(repo)
    write_fact(repo, "gpu-vram", "A staged edit.")
    git(repo, "add", "knowledge/facts/gpu-vram.md")
    write_fact(repo, "gpu-vram", "An unstaged edit.")
    write_fact(repo, "untracked", "An untracked fact.")
    (repo / "knowledge" / "facts" / "printer-ip.md").unlink()

    index = Index(tmp_path / "i.sqlite")
    embedder = FakeEmbedder()
    index.refresh(repo, embedder)
    response = index.search("gpu", 10, embedder)

    assert response.commit == commit
    assert {r.slug: r.first for r in response.results} == {
        "backup-schedule": "Backups run nightly.",
        "gpu-vram": "The GPU has 16 GB of VRAM.",
        "printer-ip": "The printer lives at a fixed address.",
    }


def test_refresh_serializes_across_processes(repo: Path, tmp_path: Path) -> None:
    path = tmp_path / "i.sqlite"
    index = Index(path)
    _many_facts(repo, 33)
    entered = threading.Event()
    release = threading.Event()
    first = FakeEmbedder("first")

    def block_first_batch() -> None:
        entered.set()
        assert release.wait(15)

    first.on_embed = block_first_batch
    started = tmp_path / "started"
    script = """
import sys
from pathlib import Path
from knowledge_semantic.index import Index
from tests.fakes import RankedEmbedder

index = Index(Path(sys.argv[2]))
Path(sys.argv[3]).touch()
index.refresh(Path(sys.argv[1]), RankedEmbedder("second"))
"""
    with ThreadPoolExecutor(max_workers=1) as executor:
        future = executor.submit(index.refresh, repo, first)
        try:
            assert entered.wait(10)
            (repo / "knowledge" / "facts" / "printer-ip.md").unlink()
            write_fact(repo, "backup-schedule", "Revised r1.")
            latest = commit_all(repo)
            with subprocess.Popen(
                [sys.executable, "-c", script, str(repo), str(path), str(started)],
                stderr=subprocess.PIPE,
                text=True,
            ) as process:
                try:
                    wait_until(started.exists)
                    with pytest.raises(subprocess.TimeoutExpired):
                        process.communicate(timeout=0.5)
                finally:
                    release.set()
                _, stderr = process.communicate(timeout=10)
                assert process.returncode == 0, stderr
        finally:
            release.set()
        future.result(timeout=10)

    assert (index.commit(), index.model(), index.count()) == (latest, "second", 35)
    response = index.search("query", 50, RankedEmbedder("second"))
    assert {r.slug for r in response.results}.isdisjoint({"printer-ip"})
    assert response.results[0].first == "Revised r1."


def test_commit_is_read_before_facts(repo: Path, tmp_path: Path) -> None:
    index = Index(tmp_path / "i.sqlite")
    before = head_commit(repo)
    embedder = FakeEmbedder()

    def move_head() -> None:
        embedder.on_embed = None
        write_fact(repo, "late", "Arrived while embedding.")
        commit_all(repo, "late")

    embedder.on_embed = move_head
    index.refresh(repo, embedder)
    assert index.commit() == before
    assert head_commit(repo) != before
    assert index.refresh(repo, embedder).added == 1


def test_matrix_cache_reused_until_index_changes(repo: Path, tmp_path: Path) -> None:
    index = Index(tmp_path / "i.sqlite")
    embedder = FakeEmbedder()
    index.refresh(repo, embedder)
    first = index.search("gpu", 1, embedder)
    index.search("printer", 1, embedder)
    assert index.matrix_loads == 1
    write_fact(repo, "gpu-vram", "Changed.")
    commit_all(repo)
    index.refresh(repo, embedder)
    assert index.search("gpu", 1, embedder).commit != first.commit
    assert index.matrix_loads == 2


def test_search_with_other_model_is_not_ready(repo: Path, tmp_path: Path) -> None:
    index = Index(tmp_path / "i.sqlite")
    index.refresh(repo, FakeEmbedder("a"))
    with pytest.raises(IndexNotReadyError):
        index.search("gpu", 1, FakeEmbedder("b"))


def test_legacy_database_rebuilds_unverified_vectors(
    repo: Path, tmp_path: Path
) -> None:
    path = tmp_path / "i.sqlite"
    Index(path).refresh(repo, FakeEmbedder())
    with closing(sqlite3.connect(path, isolation_level=None)) as conn:
        conn.execute("DELETE FROM meta WHERE key = 'snapshot_format'")
        conn.execute("UPDATE facts SET vector = zeroblob(dim * 4)")

    reopened = Index(path)
    embedder = FakeEmbedder()
    assert reopened.commit() is None
    assert reopened.search("gpu", 10, embedder).results == []
    assert reopened.refresh(repo, embedder) == RefreshCounts(updated=3)
    assert embedder.batch_sizes == [3]
    response = reopened.search("gpu", 10, embedder)
    assert response.commit == head_commit(repo)
    assert response.results[0].score > 0


def test_search_result_has_project(repo: Path, tmp_path: Path) -> None:
    write_fact(repo, "tagged", "The GPU tagged fact.", project="proj-a")
    commit_all(repo)
    index = Index(tmp_path / "i.sqlite")
    embedder = FakeEmbedder()
    index.refresh(repo, embedder)
    by_slug = {r.slug: r.project for r in index.search("gpu", 10, embedder).results}
    assert by_slug["tagged"] == "proj-a"
    assert by_slug["gpu-vram"] is None


def test_search_scope_is_exact_and_preserves_project_alias(
    repo: Path, tmp_path: Path
) -> None:
    write_fact(repo, "host-tagged", "The GPU host fact.", scope="host:workstation")
    write_fact(repo, "project-tagged", "The GPU project fact.", project="workstation")
    commit_all(repo)
    index = Index(tmp_path / "i.sqlite")
    embedder = FakeEmbedder()
    index.refresh(repo, embedder)

    results = index.search(
        "gpu", 10, embedder, SearchFocus(scope="host:workstation")
    ).results
    by_slug = {result.slug: result for result in results}
    assert by_slug["host-tagged"].scope == "host:workstation"
    assert by_slug["host-tagged"].project is None
    assert by_slug["project-tagged"].scope == "project:workstation"
    assert by_slug["project-tagged"].project == "workstation"

    boosted = index.search(
        "gpu", 1, embedder, SearchFocus(scope="host:workstation")
    ).results
    assert boosted[0].slug == "host-tagged"


def _slugs(
    index: Index, embedder: FakeEmbedder, k: int, project: str | None
) -> list[str]:
    return [
        r.slug
        for r in index.search("gpu", k, embedder, SearchFocus(project=project)).results
    ]


def test_search_project_boost_never_hides(repo: Path, tmp_path: Path) -> None:
    # Lexical overlap with the query "gpu" ranks the gpu-* facts first.
    for i in range(3):
        write_fact(repo, f"gpu-note-{i}", "gpu gpu gpu", project="other")
    write_fact(repo, "far-mine", "zebra giraffe", project="mine")
    write_fact(repo, "near-mine", "gpu", project="mine")
    commit_all(repo)
    index = Index(tmp_path / "i.sqlite")
    embedder = FakeEmbedder()
    index.refresh(repo, embedder)

    plain = _slugs(index, embedder, 3, None)
    assert len(plain) == 3
    ranked = _slugs(index, embedder, 100, None)
    assert ranked.index("far-mine") >= 3  # outside the first k

    boosted = _slugs(index, embedder, 3, "mine")
    top_2k = ranked[:6]
    expected_mine = [s for s in top_2k if s in {"near-mine", "far-mine"}]
    assert boosted[: len(expected_mine)] == expected_mine
    # Every plain result is still present, in rank order, after the project's.
    rest = [s for s in boosted if s not in expected_mine]
    assert rest == [s for s in plain if s not in expected_mine]
    assert set(plain) <= set(boosted)
    # A project with no facts changes nothing.
    assert _slugs(index, embedder, 3, "nobody") == plain


def test_boost_pulls_from_second_k_only(repo: Path, tmp_path: Path) -> None:
    # Six facts ranked r1..r6 for the query. With k=2 the boost looks at the top 4:
    # "mine-at-3" (rank k+1) is pulled in; "mine-at-5" (rank 2k+1) is not.
    for rank in range(1, 7):
        project = "mine" if rank in {3, 5} else "other"
        slug = f"mine-at-{rank}" if rank in {3, 5} else f"other-at-{rank}"
        write_fact(repo, slug, f"rank r{rank}", project=project)
    commit_all(repo)
    index = Index(tmp_path / "i.sqlite")
    embedder = RankedEmbedder()
    index.refresh(repo, embedder)

    def slugs(project: str | None) -> list[str]:
        return [
            r.slug
            for r in index.search(
                "query", 2, embedder, SearchFocus(project=project)
            ).results
        ]

    ranked = [r.slug for r in index.search("query", 100, embedder).results]
    # The repo fixture's three seed facts have no rank token: they sort last.
    assert ranked[:6] == [
        "other-at-1",
        "other-at-2",
        "mine-at-3",
        "other-at-4",
        "mine-at-5",
        "other-at-6",
    ]
    assert slugs(None) == ["other-at-1", "other-at-2"]
    assert slugs("mine") == ["mine-at-3", "other-at-1", "other-at-2"]


def test_unchanged_sha_with_wrong_project_is_retagged_without_embedding(
    repo: Path, tmp_path: Path
) -> None:
    write_fact(repo, "tagged", "Tagged fact.", project="proj-a")
    commit_all(repo)
    path = tmp_path / "i.sqlite"
    index = Index(path)
    embedder = FakeEmbedder()
    index.refresh(repo, embedder)
    with closing(sqlite3.connect(path, isolation_level=None)) as conn:
        conn.execute("UPDATE facts SET project = 'wrong' WHERE slug = 'tagged'")
        conn.execute("UPDATE facts SET project = 'stale' WHERE slug = 'gpu-vram'")
    embedder.texts_embedded.clear()
    write_fact(repo, "extra", "A new fact so the commit moves.")
    commit_all(repo)

    counts = index.refresh(repo, embedder)

    assert counts == RefreshCounts(added=1, updated=0, removed=0, unchanged=4)
    assert len(embedder.texts_embedded) == 1  # only the new fact
    by_slug = {r.slug: r.project for r in index.search("tagged", 10, embedder).results}
    assert by_slug["tagged"] == "proj-a"
    assert by_slug["gpu-vram"] is None


def test_unchanged_sha_with_wrong_scope_is_retagged_without_embedding(
    repo: Path, tmp_path: Path
) -> None:
    write_fact(repo, "tagged", "Tagged fact.", scope="host:workstation")
    commit_all(repo)
    path = tmp_path / "i.sqlite"
    index = Index(path)
    embedder = FakeEmbedder()
    index.refresh(repo, embedder)
    with closing(sqlite3.connect(path, isolation_level=None)) as conn:
        conn.execute("UPDATE facts SET scope = 'host:wrong' WHERE slug = 'tagged'")
    embedder.texts_embedded.clear()
    write_fact(repo, "extra", "A new fact so the commit moves.")
    commit_all(repo)

    counts = index.refresh(repo, embedder)

    assert counts == RefreshCounts(added=1, updated=0, removed=0, unchanged=4)
    assert len(embedder.texts_embedded) == 1
    results = index.search("tagged", 10, embedder).results
    assert (
        next(result for result in results if result.slug == "tagged").scope
        == "host:workstation"
    )


def test_scope_only_change_reuses_existing_vector(repo: Path, tmp_path: Path) -> None:
    write_fact(repo, "tagged", "Tagged fact.", scope="host:workstation")
    commit_all(repo)
    index = Index(tmp_path / "i.sqlite")
    embedder = FakeEmbedder()
    index.refresh(repo, embedder)
    embedder.texts_embedded.clear()
    write_fact(repo, "tagged", "Tagged fact.", scope="host:server")
    commit_all(repo)

    counts = index.refresh(repo, embedder)

    assert counts == RefreshCounts(added=0, updated=0, removed=0, unchanged=4)
    assert embedder.texts_embedded == []
    result = next(
        result
        for result in index.search("tagged", 10, embedder).results
        if result.slug == "tagged"
    )
    assert result.scope == "host:server"


def test_first_line_only_change_reuses_existing_vector(
    repo: Path, tmp_path: Path
) -> None:
    facts = repo / "knowledge" / "facts"
    path = facts / "tagged.md"
    path.write_bytes(b"---\nkind: fact\n---\n\r\nTagged fact.\n")
    commit_all(repo)
    index = Index(tmp_path / "i.sqlite")
    embedder = FakeEmbedder()
    index.refresh(repo, embedder)
    embedder.texts_embedded.clear()
    path.write_bytes(b"---\nkind: fact\n---\nTagged fact.\n")
    commit_all(repo)

    counts = index.refresh(repo, embedder)

    assert counts == RefreshCounts(added=0, updated=0, removed=0, unchanged=4)
    assert embedder.texts_embedded == []
    result = next(
        result
        for result in index.search("tagged", 10, embedder).results
        if result.slug == "tagged"
    )
    assert result.first == "Tagged fact."


def test_old_db_gets_project_column(repo: Path, tmp_path: Path) -> None:
    write_fact(repo, "tagged", "Tagged fact.", project="proj-a")
    commit_all(repo)
    path = tmp_path / "i.sqlite"
    index = Index(path)
    embedder = FakeEmbedder()
    index.refresh(repo, embedder)
    head = index.commit()
    # Rebuild the table the way an old release had it: no project column.
    with closing(sqlite3.connect(path, isolation_level=None)) as conn:
        conn.execute("ALTER TABLE facts DROP COLUMN project")
    embedder.texts_embedded.clear()

    reopened = Index(path)
    assert reopened.commit() is None  # forces the next refresh to run
    counts = reopened.refresh(repo, embedder)
    assert counts == RefreshCounts(added=0, updated=0, removed=0, unchanged=4)
    assert embedder.texts_embedded == []  # nothing re-embedded
    assert reopened.commit() == head
    by_slug = {
        r.slug: r.project for r in reopened.search("tagged", 10, embedder).results
    }
    assert by_slug["tagged"] == "proj-a"
    assert by_slug["gpu-vram"] is None


def test_old_raw_sha_and_missing_scope_reuses_vectors(
    repo: Path, tmp_path: Path
) -> None:
    write_fact(repo, "tagged", "Tagged fact.", project="proj-a")
    commit_all(repo)
    path = tmp_path / "i.sqlite"
    index = Index(path)
    embedder = FakeEmbedder()
    index.refresh(repo, embedder)
    facts_dir = repo / "knowledge" / "facts"
    with closing(sqlite3.connect(path, isolation_level=None)) as conn:
        for fact_path in facts_dir.glob("*.md"):
            conn.execute(
                "UPDATE facts SET sha = ? WHERE slug = ?",
                (hashlib.sha256(fact_path.read_bytes()).hexdigest(), fact_path.stem),
            )
        conn.execute("ALTER TABLE facts DROP COLUMN scope")
    embedder.texts_embedded.clear()

    reopened = Index(path)
    counts = reopened.refresh(repo, embedder)

    assert counts == RefreshCounts(added=0, updated=0, removed=0, unchanged=4)
    assert embedder.texts_embedded == []
    assert reopened.search("tagged", 10, embedder).results[0].scope in {
        None,
        "project:proj-a",
    }


def _make_old_db(repo: Path, path: Path) -> None:
    index = Index(path)
    index.refresh(repo, FakeEmbedder())
    with closing(sqlite3.connect(path, isolation_level=None)) as conn:
        conn.execute("ALTER TABLE facts DROP COLUMN project")


def _columns(path: Path) -> list[str]:
    with closing(sqlite3.connect(path)) as conn:
        return [row[1] for row in conn.execute("PRAGMA table_info(facts)")]


def test_second_opener_of_an_old_db_loses_the_alter_race_quietly(
    repo: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    path = tmp_path / "i.sqlite"
    _make_old_db(repo, path)

    def other_process_wins(
        conn: sqlite3.Connection, statements: list[tuple[str, tuple[object, ...]]]
    ) -> None:
        del statements
        # The other opener adds the column between our table_info check and our ALTER;
        # SQLite then raises its own duplicate-column error for ours.
        with closing(sqlite3.connect(path, isolation_level=None)) as other:
            other.execute("ALTER TABLE facts ADD COLUMN project TEXT")
        conn.execute("ALTER TABLE facts ADD COLUMN project TEXT")

    monkeypatch.setattr("knowledge_semantic.database.write", other_process_wins)
    Index(path)  # must not raise "duplicate column name"
    assert "project" in _columns(path)


def test_alter_failure_with_the_column_still_missing_is_raised(
    repo: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    path = tmp_path / "i.sqlite"
    _make_old_db(repo, path)

    def locked(
        conn: sqlite3.Connection, statements: list[tuple[str, tuple[object, ...]]]
    ) -> None:
        del conn, statements
        msg = "database is locked"
        raise sqlite3.OperationalError(msg)

    monkeypatch.setattr("knowledge_semantic.database.write", locked)
    with pytest.raises(sqlite3.OperationalError, match="locked"):
        Index(path)


def measure_search_index_work() -> dict[str, int]:
    root = Path(__file__).resolve().parents[2]
    cli = str(root / "knowledge-sync/bin/knowledge-remember")
    counts: dict[str, int] = {}
    with tempfile.TemporaryDirectory(prefix="knowledge-perf-") as tmp:
        base, repo_dir, shims = Path(tmp), Path(tmp) / "repo", Path(tmp) / "shims"
        repo_dir.mkdir()
        shims.mkdir()
        for a in (("init", "-q", "-b", "main"), ("config", "user.name", "P"), ("config", "user.email", "p@t")):  # fmt: skip
            git(repo_dir, *a)
        for i in range(30):
            write_fact(repo_dir, f"fact-{i:02d}", f"{'marker-alpha ' if i < 5 else ''}Fact {i}.")  # fmt: skip
        commit_all(repo_dir, "seed 30 facts")
        log = base / "forks.log"
        log.write_text("", encoding="utf-8")
        for cmd in ("git", "awk", "sqlite3"):
            real = shutil.which(cmd)
            assert real is not None
            shim = shims / cmd
            shim.write_text(f"#!/usr/bin/env bash\nprintf '%s %s\\n' '{cmd}' \"${{1-}}\" >>'{log}'\nexec '{real}' \"$@\"\n")  # fmt: skip
            shim.chmod(0o755)
        cfg = base / "c.json"
        cfg.write_text('{"version":1,"sync":{"mode":"off"}}\n')
        env = {**os.environ, "PATH": f"{shims}:{os.environ.get('PATH', '')}", "HOME": str(base / "h"), "XDG_CONFIG_HOME": str(base / "c"), "XDG_STATE_HOME": str(base / "s"), "KNOWLEDGE_CONFIG": str(cfg)}  # fmt: skip
        cases = (("cli.cold", ["search", "--keyword", "--all", "marker-alpha"], 5), ("cli.warm", ["search", "--keyword", "--all", "marker-alpha"], 5), ("cli.index", ["index", "--all"], 30))  # fmt: skip
        for phase, args, want in cases:
            out = subprocess.run([cli, "--repo", str(repo_dir), *args], env=env, check=True, capture_output=True, text=True).stdout  # fmt: skip
            assert len(out.splitlines()) == want
            forks: Counter[str] = Counter()
            for line in log.read_text(encoding="utf-8").splitlines():
                c, _, sub = line.strip().partition(" ")
                forks[c] += bool(c)
                forks["git_index"] += c == "git" and sub in {"ls-tree", "cat-file"}
            log.write_text("", encoding="utf-8")
            for k in ("git", "git_index", "awk", "sqlite3"):
                counts[f"{phase}.{k}_forks"] = forks[k]
        index, emb = Index(base / "semantic.sqlite"), FakeEmbedder()
        with patch.object(
            semantic_facts.subprocess, "run", wraps=semantic_facts.subprocess.run
        ) as run_spy:
            assert index.refresh(repo_dir, emb).added == 30
            counts["semantic.cold.embedded_facts"] = len(emb.texts_embedded)
            counts["semantic.cold.git_forks"] = run_spy.call_count
            assert len(index.search("marker alpha", 5, emb).results) == 5
            counts["semantic.cold.matrix_loads"] = index.matrix_loads
            assert len(index.search("marker alpha", 5, emb).results) == 5
            counts["semantic.warm.matrix_loads"] = index.matrix_loads - counts["semantic.cold.matrix_loads"]  # fmt: skip
            emb.texts_embedded.clear()
            assert index.refresh(repo_dir, emb).unchanged == 30
            counts["semantic.warm.embedded_facts"] = len(emb.texts_embedded)
            write_fact(repo_dir, "fact-00", "marker-alpha updated fact.")
            commit_all(repo_dir, "update 1 fact")
            assert index.refresh(repo_dir, emb).updated == 1
            counts["semantic.edit.embedded_facts"] = len(emb.texts_embedded)
    return {k: counts[k] for k in sorted(counts)}


def test_search_index_work_budget() -> None:
    m = measure_search_index_work()
    assert (m["cli.cold.git_index_forks"], m["cli.warm.git_index_forks"], m["cli.index.awk_forks"]) == (2, 0, 1)  # fmt: skip
    assert m["cli.warm.git_forks"] < m["cli.cold.git_forks"]
    assert m["cli.warm.awk_forks"] < m["cli.cold.awk_forks"]
    assert (m["semantic.cold.embedded_facts"], m["semantic.warm.embedded_facts"], m["semantic.edit.embedded_facts"]) == (30, 0, 1)  # fmt: skip
    assert (m["semantic.cold.matrix_loads"], m["semantic.warm.matrix_loads"], m["semantic.cold.git_forks"]) == (1, 0, 3)  # fmt: skip


if __name__ == "__main__":
    print(json.dumps(measure_search_index_work()))
