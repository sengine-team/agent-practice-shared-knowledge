"""SQLite vector store and refresh logic."""

from __future__ import annotations

import os
import sqlite3
import subprocess
import threading
from contextlib import closing
from dataclasses import dataclass
from pathlib import Path
from typing import TYPE_CHECKING, final

import numpy as np

from knowledge_semantic.contracts import SearchFocus
from knowledge_semantic.database import (
    SCHEMA,
    SET_META,
    UNPUBLISH,
    add_metadata_columns,
    write,
)
from knowledge_semantic.facts import GIT_TIMEOUT_SECONDS, read_committed_facts
from knowledge_semantic.file_lock import lock_exclusive, unlock_exclusive
from knowledge_semantic.ranking import SearchResponse, Snapshot, rank
from knowledge_semantic.refresh_plan import RefreshCounts, RefreshPlan, plan_refresh

if TYPE_CHECKING:
    from numpy.typing import NDArray

    from knowledge_semantic.embedder import Embedder
    from knowledge_semantic.facts import Fact

CHUNK_SIZE = 32
_SNAPSHOT_FORMAT = "1"


@dataclass(frozen=True, slots=True)
class IndexState:
    """Stored metadata and row count. A missing commit means rows are unpublished."""

    commit: str | None
    model: str | None
    facts: int


def default_db_path() -> Path:
    state = os.environ.get("XDG_STATE_HOME")
    base = Path(state) if state else Path.home() / ".local" / "state"
    return base / "knowledge-semantic" / "index.sqlite"


def head_commit(repo: Path) -> str:
    out = subprocess.run(
        ["git", "-C", str(repo), "rev-parse", "HEAD"],
        check=True,
        capture_output=True,
        text=True,
        timeout=GIT_TIMEOUT_SECONDS,
    )
    return out.stdout.strip()


@final
class Index:
    def __init__(self, path: Path | None = None) -> None:
        self.path: Path = path if path is not None else default_db_path()
        self._cache: Snapshot | None = None
        self.matrix_loads: int = 0  # how many times the matrix was rebuilt from SQLite
        self._cache_lock: threading.Lock = threading.Lock()
        state_dir = self.path.parent
        state_dir.mkdir(parents=True, exist_ok=True)
        (state_dir / ".nobackup").touch()
        with closing(self._connect()) as conn:
            conn.execute("PRAGMA journal_mode=WAL")
            conn.executescript(SCHEMA)
            add_metadata_columns(conn)

    def _connect(self) -> sqlite3.Connection:
        return sqlite3.connect(self.path, timeout=30, isolation_level=None)

    @staticmethod
    def _meta_all(conn: sqlite3.Connection) -> dict[str, str]:
        rows: list[tuple[str, str]] = conn.execute(
            "SELECT key, value FROM meta"
        ).fetchall()
        return dict(rows)

    def state(self) -> IndexState:
        with closing(self._connect()) as conn:
            conn.execute("BEGIN")
            meta = self._meta_all(conn)
            row: tuple[int] = conn.execute("SELECT COUNT(*) FROM facts").fetchone()
            conn.execute("COMMIT")
        return IndexState(self._published_commit(meta), meta.get("model"), row[0])

    @staticmethod
    def _published_commit(meta: dict[str, str]) -> str | None:
        if meta.get("snapshot_format") == _SNAPSHOT_FORMAT and "model" in meta:
            return meta.get("commit")
        return None

    def commit(self) -> str | None:
        return self.state().commit

    def model(self) -> str | None:
        return self.state().model

    def count(self) -> int:
        return self.state().facts

    def refresh(self, repo: Path, embedder: Embedder) -> RefreshCounts:
        # SQLite readers remain free to run while the lock spans each checkpoint.
        # Keep the lock file on disk so every writer locks the same inode.
        path = self.path.resolve()
        with (
            path.with_name(path.name + ".refresh.lock").open("a+b") as lock,
            closing(self._connect()) as conn,
        ):
            lock_exclusive(lock)
            try:
                return self._refresh_locked(repo, embedder, conn)
            finally:
                unlock_exclusive(lock)

    def _refresh_locked(
        self, repo: Path, embedder: Embedder, conn: sqlite3.Connection
    ) -> RefreshCounts:
        commit = head_commit(repo)
        facts = read_committed_facts(repo, commit)
        stored_rows: list[tuple[str, str, str, str | None, str | None]] = conn.execute(
            "SELECT slug, sha, first, project, scope FROM facts"
        ).fetchall()
        meta = self._meta_all(conn)
        model = embedder.model_name
        # Older writers could interleave models in the same table. Rebuild
        # those vectors once, then retain checkpoints from this protocol.
        same_model = (
            meta.get("snapshot_format") == _SNAPSHOT_FORMAT
            and meta.get("model") == model
        )

        plan = plan_refresh(facts, stored_rows, same_model=same_model)
        if not same_model:
            self._reset_model(conn, model)
        self._checkpoint_vectors(
            conn, embedder, plan.to_embed, unpublish_first=same_model
        )
        self._publish_refresh(conn, commit, plan)
        return plan.counts

    def _reset_model(self, conn: sqlite3.Connection, model: str) -> None:
        # Replace the model and clear its publication in the same write.
        write(
            conn,
            [
                ("DELETE FROM facts", ()),
                (UNPUBLISH, ()),
                (SET_META, ("model", model)),
                (SET_META, ("snapshot_format", _SNAPSHOT_FORMAT)),
            ],
        )

    def _checkpoint_vectors(
        self,
        conn: sqlite3.Connection,
        embedder: Embedder,
        facts: list[Fact],
        *,
        unpublish_first: bool,
    ) -> None:
        for start in range(0, len(facts), CHUNK_SIZE):
            chunk = facts[start : start + CHUNK_SIZE]
            vectors = embedder.embed([fact.text for fact in chunk])
            if vectors.shape[0] != len(chunk):
                msg = f"embedder returned {vectors.shape[0]} vectors for {len(chunk)} texts"
                raise ValueError(msg)
            dim = int(vectors.shape[1])
            statements: list[tuple[str, tuple[object, ...]]] = [
                (
                    "INSERT OR REPLACE INTO facts (slug, sha, first, project, scope, dim, vector) VALUES (?, ?, ?, ?, ?, ?, ?)",
                    (
                        fact.slug,
                        fact.sha,
                        fact.first,
                        fact.project,
                        fact.scope,
                        dim,
                        vectors[i].astype(np.float32).tobytes(),
                    ),
                )
                for i, fact in enumerate(chunk)
            ]
            if start == 0 and unpublish_first:
                # Unpublish in the same transaction as the first changed vectors.
                statements.insert(0, (UNPUBLISH, ()))
            write(conn, statements)

    def _publish_refresh(
        self, conn: sqlite3.Connection, commit: str, plan: RefreshPlan
    ) -> None:
        statements: list[tuple[str, tuple[object, ...]]] = [
            ("DELETE FROM facts WHERE slug = ?", (slug,)) for slug in plan.to_remove
        ]
        statements.extend(
            (
                "UPDATE facts SET sha = ?, first = ?, project = ?, scope = ? WHERE slug = ?",
                (fact.sha, fact.first, fact.project, fact.scope, fact.slug),
            )
            for fact in plan.to_retag
        )
        statements.append((SET_META, ("commit", commit)))
        write(conn, statements)

    def _snapshot(self) -> Snapshot | None:
        """One consistent read of meta and vectors; the matrix is reused while the key holds."""
        with closing(self._connect()) as conn:
            conn.execute("BEGIN")
            try:
                meta = self._meta_all(conn)
                commit = self._published_commit(meta)
                if commit is None:
                    return None
                key = (commit, meta["model"], meta.get("generation"))
                with self._cache_lock:
                    cached = self._cache
                if cached is not None and cached.key == key:
                    return cached
                rows: list[tuple[str, str, str | None, str | None, bytes]] = (
                    conn.execute(
                        "SELECT slug, first, project, scope, vector FROM facts ORDER BY slug"
                    ).fetchall()
                )
            finally:
                conn.execute("COMMIT")
        matrix: NDArray[np.float32] = (
            np.stack([np.frombuffer(r[4], dtype=np.float32) for r in rows])
            if rows
            else np.zeros((0, 0), dtype=np.float32)
        )
        snap = Snapshot(
            key,
            key[0],
            key[1],
            [r[0] for r in rows],
            [r[1] for r in rows],
            [r[2] for r in rows],
            [r[3] for r in rows],
            matrix,
        )
        with self._cache_lock:
            self._cache = snap
            self.matrix_loads += 1
        return snap

    def search(
        self,
        query: str,
        k: int,
        embedder: Embedder,
        focus: SearchFocus | None = None,
    ) -> SearchResponse:
        """Top k facts by similarity; the focus's facts lead."""
        snap = self._snapshot()
        if snap is None:
            return SearchResponse(None, [])
        target_scope = (focus if focus is not None else SearchFocus()).target_scope()
        return rank(snap, query, k, embedder, target_scope)
