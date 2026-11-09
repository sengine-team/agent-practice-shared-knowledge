from __future__ import annotations

from typing import TYPE_CHECKING

import pytest

from knowledge_semantic.index import (
    Index,
    IndexNotReadyError,
    RefreshCounts,
    default_db_path,
    head_commit,
)
from tests.fakes import FakeEmbedder, commit_all, write_fact

if TYPE_CHECKING:
    from pathlib import Path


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
