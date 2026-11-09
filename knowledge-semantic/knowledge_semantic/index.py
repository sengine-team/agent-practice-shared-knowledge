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

from knowledge_semantic.facts import read_facts

if TYPE_CHECKING:
    from numpy.typing import NDArray

    from knowledge_semantic.embedder import Embedder
    from knowledge_semantic.facts import Fact

SCHEMA = """
CREATE TABLE IF NOT EXISTS facts (
    slug TEXT PRIMARY KEY,
    sha TEXT NOT NULL,
    first TEXT NOT NULL,
    project TEXT,
    dim INTEGER NOT NULL,
    vector BLOB NOT NULL
);
CREATE TABLE IF NOT EXISTS meta (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
);
"""

CHUNK_SIZE = 32
GIT_TIMEOUT_SECONDS = 10
_BUMP_GENERATION = (
    "INSERT INTO meta (key, value) VALUES ('generation', '1') "
    "ON CONFLICT(key) DO UPDATE SET value = CAST(value AS INTEGER) + 1"
)


@dataclass(frozen=True, slots=True)
class RefreshCounts:
    added: int = 0
    updated: int = 0
    removed: int = 0
    unchanged: int = 0


@dataclass(frozen=True, slots=True)
class SearchResult:
    slug: str
    first: str
    score: float
    project: str | None = None


@dataclass(frozen=True, slots=True)
class SearchResponse:
    """Results together with the commit of the index they were read from."""

    commit: str | None
    results: list[SearchResult]


@dataclass(frozen=True, slots=True)
class IndexState:
    commit: str | None
    model: str | None
    facts: int


class IndexNotReadyError(RuntimeError):
    """The stored index was built with a different model; a refresh is needed."""


@dataclass(frozen=True, slots=True)
class _Snapshot:
    key: tuple[str | None, str | None, str | None]
    commit: str | None
    model: str | None
    slugs: list[str]
    firsts: list[str]
    projects: list[str | None]
    matrix: NDArray[np.float32]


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
        self._cache: _Snapshot | None = None
        self.matrix_loads: int = 0  # how many times the matrix was rebuilt from SQLite
        self._cache_lock: threading.Lock = threading.Lock()
        state_dir = self.path.parent
        state_dir.mkdir(parents=True, exist_ok=True)
        (state_dir / ".nobackup").touch()
        with closing(self._connect()) as conn:
            conn.execute("PRAGMA journal_mode=WAL")
            conn.executescript(SCHEMA)
            self._add_project_column(conn)

    @staticmethod
    def _add_project_column(conn: sqlite3.Connection) -> None:
        """Upgrade a database from before `project`: add the column, force a refresh."""
        if Index._has_project_column(conn):
            return
        try:
            Index._write(
                conn,
                [
                    ("ALTER TABLE facts ADD COLUMN project TEXT", ()),
                    # Without a stored commit the next check refreshes, which fills project.
                    ("DELETE FROM meta WHERE key = 'commit'", ()),
                ],
            )
        except sqlite3.OperationalError:
            # Another process may have upgraded the database first: its ALTER wins and
            # ours fails with "duplicate column name". Re-raise only if the column is
            # still missing, so a real failure (a lock, a full disk) is not hidden.
            if not Index._has_project_column(conn):
                raise

    @staticmethod
    def _has_project_column(conn: sqlite3.Connection) -> bool:
        columns: list[tuple[int, str]] = [
            (row[0], row[1]) for row in conn.execute("PRAGMA table_info(facts)")
        ]
        return any(name == "project" for _, name in columns)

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
        return IndexState(meta.get("commit"), meta.get("model"), row[0])

    def commit(self) -> str | None:
        return self.state().commit

    def model(self) -> str | None:
        return self.state().model

    def count(self) -> int:
        return self.state().facts

    def refresh(self, repo: Path, embedder: Embedder) -> RefreshCounts:
        # HEAD first: if it moves while we read, the stored commit is older than the
        # facts and the next check simply refreshes again.
        commit = head_commit(repo)
        facts = read_facts(repo)
        with closing(self._connect()) as conn:
            stored_rows: list[tuple[str, str, str | None]] = conn.execute(
                "SELECT slug, sha, project FROM facts"
            ).fetchall()
            stored = {slug: sha for slug, sha, _ in stored_rows}
            stored_projects = {slug: project for slug, _, project in stored_rows}
            same_model = self._meta_all(conn).get("model") == embedder.model_name

            todo: list[Fact] = []
            retag: list[Fact] = []
            added = updated = unchanged = 0
            for fact in facts:
                if fact.slug not in stored:
                    added += 1
                    todo.append(fact)
                elif not same_model or stored[fact.slug] != fact.sha:
                    updated += 1
                    todo.append(fact)
                else:
                    unchanged += 1
                    if stored_projects[fact.slug] != fact.project:
                        retag.append(fact)
            current = {f.slug for f in facts}
            gone = [s for s in stored if s not in current]
            removed = len(gone)

            if not same_model:
                # Old vectors are in another space. Drop them and the commit now, so a kill
                # mid-rebuild leaves a model-consistent partial index that resumes by sha.
                self._write(
                    conn,
                    [
                        ("DELETE FROM facts", ()),
                        ("DELETE FROM meta WHERE key = 'commit'", ()),
                        (
                            "INSERT OR REPLACE INTO meta (key, value) VALUES ('model', ?)",
                            (embedder.model_name,),
                        ),
                    ],
                )
                gone = []
                retag = []

            for start in range(0, len(todo), CHUNK_SIZE):
                chunk = todo[start : start + CHUNK_SIZE]
                vectors = embedder.embed([f.text for f in chunk])
                if vectors.shape[0] != len(chunk):
                    msg = f"embedder returned {vectors.shape[0]} vectors for {len(chunk)} texts"
                    raise ValueError(msg)
                dim = int(vectors.shape[1])
                self._write(
                    conn,
                    [
                        (
                            "INSERT OR REPLACE INTO facts (slug, sha, first, project, dim, vector) VALUES (?, ?, ?, ?, ?, ?)",
                            (
                                f.slug,
                                f.sha,
                                f.first,
                                f.project,
                                dim,
                                vectors[i].astype(np.float32).tobytes(),
                            ),
                        )
                        for i, f in enumerate(chunk)
                    ],
                )

            # The commit is recorded only now, after the last chunk.
            self._write(
                conn,
                [
                    *[("DELETE FROM facts WHERE slug = ?", (s,)) for s in gone],
                    *[
                        (
                            "UPDATE facts SET project = ? WHERE slug = ?",
                            (f.project, f.slug),
                        )
                        for f in retag
                    ],
                    (
                        "INSERT OR REPLACE INTO meta (key, value) VALUES ('commit', ?)",
                        (commit,),
                    ),
                    (
                        "INSERT OR REPLACE INTO meta (key, value) VALUES ('model', ?)",
                        (embedder.model_name,),
                    ),
                ],
            )
        return RefreshCounts(added, updated, removed, unchanged)

    @staticmethod
    def _write(
        conn: sqlite3.Connection, statements: list[tuple[str, tuple[object, ...]]]
    ) -> None:
        """Run statements in one transaction and bump the generation."""
        conn.execute("BEGIN IMMEDIATE")
        try:
            for sql, params in statements:
                conn.execute(sql, params)
            conn.execute(_BUMP_GENERATION)
        except BaseException:
            conn.execute("ROLLBACK")
            raise
        conn.execute("COMMIT")

    def _snapshot(self) -> _Snapshot:
        """One consistent read of meta and vectors; the matrix is reused while the key holds."""
        with closing(self._connect()) as conn:
            conn.execute("BEGIN")
            try:
                meta = self._meta_all(conn)
                key = (meta.get("commit"), meta.get("model"), meta.get("generation"))
                with self._cache_lock:
                    cached = self._cache
                if cached is not None and cached.key == key:
                    return cached
                rows: list[tuple[str, str, str | None, bytes]] = conn.execute(
                    "SELECT slug, first, project, vector FROM facts ORDER BY slug"
                ).fetchall()
            finally:
                conn.execute("COMMIT")
        matrix: NDArray[np.float32] = (
            np.stack([np.frombuffer(r[3], dtype=np.float32) for r in rows])
            if rows
            else np.zeros((0, 0), dtype=np.float32)
        )
        snap = _Snapshot(
            key,
            key[0],
            key[1],
            [r[0] for r in rows],
            [r[1] for r in rows],
            [r[2] for r in rows],
            matrix,
        )
        with self._cache_lock:
            self._cache = snap
            self.matrix_loads += 1
        return snap

    def search(
        self, query: str, k: int, embedder: Embedder, *, project: str | None = None
    ) -> SearchResponse:
        """Top k by similarity; with a project, its facts from the top 2k come first.

        The first k results are never hidden: the project's facts lead, then the
        remaining first-k results follow in rank order.
        """
        snap = self._snapshot()
        if snap.model is not None and snap.model != embedder.model_name:
            msg = "index was built with a different model"
            raise IndexNotReadyError(msg)
        if not snap.slugs:
            return SearchResponse(snap.commit, [])
        query_vec = embedder.embed([query])[0]
        if query_vec.shape[0] != snap.matrix.shape[1]:
            msg = "query dimension does not match the index; refresh required"
            raise IndexNotReadyError(msg)
        scores = snap.matrix @ query_vec
        ranked = [int(i) for i in np.argsort(-scores, kind="stable")[: 2 * k]]
        if project is None:
            chosen = ranked[:k]
        else:
            chosen = [j for j in ranked if snap.projects[j] == project] + [
                j for j in ranked[:k] if snap.projects[j] != project
            ]
        results = [
            SearchResult(
                snap.slugs[j],
                snap.firsts[j],
                round(float(scores[j]), 4),
                snap.projects[j],
            )
            for j in chosen
        ]
        return SearchResponse(snap.commit, results)
