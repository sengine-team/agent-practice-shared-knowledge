"""SQLite vector store and refresh logic."""

from __future__ import annotations

import os
import sqlite3
import subprocess
import sys
import threading
from contextlib import closing
from dataclasses import dataclass
from pathlib import Path
from typing import IO, TYPE_CHECKING, final

import numpy as np

from knowledge_semantic.contracts import IndexNotReadyError, SearchFocus
from knowledge_semantic.facts import GIT_TIMEOUT_SECONDS, read_committed_facts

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
    scope TEXT,
    dim INTEGER NOT NULL,
    vector BLOB NOT NULL
);
CREATE TABLE IF NOT EXISTS meta (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
);
"""

CHUNK_SIZE = 32
_SNAPSHOT_FORMAT = "1"
_UNPUBLISH = "DELETE FROM meta WHERE key = 'commit'"


def _lock_exclusive(lock: IO[bytes]) -> None:
    """Block until this process holds the refresh lock.

    The lock file stays on disk so every writer locks the same file. POSIX locks
    the inode. Windows locks the first byte, which is the cross-process lock
    msvcrt provides.
    """
    if sys.platform == "win32":
        import msvcrt

        lock.seek(0, os.SEEK_END)
        if lock.tell() == 0:
            lock.write(b"\0")
            lock.flush()
        lock.seek(0)
        # LK_LOCK gives up after about 10 seconds. A refresh can hold the lock
        # longer, so keep asking until this process owns the byte.
        while True:
            try:
                msvcrt.locking(lock.fileno(), msvcrt.LK_LOCK, 1)
                return
            except OSError:
                lock.seek(0)
    import fcntl

    fcntl.flock(lock.fileno(), fcntl.LOCK_EX)


def _unlock_exclusive(lock: IO[bytes]) -> None:
    if sys.platform == "win32":
        import msvcrt

        lock.seek(0)
        msvcrt.locking(lock.fileno(), msvcrt.LK_UNLCK, 1)
        return
    import fcntl

    fcntl.flock(lock.fileno(), fcntl.LOCK_UN)


_SET_META = "INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)"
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
class _RefreshPlan:
    to_embed: list[Fact]
    to_retag: list[Fact]
    to_remove: list[str]
    counts: RefreshCounts


@dataclass(frozen=True, slots=True)
class SearchResult:
    slug: str
    first: str
    score: float
    project: str | None = None
    scope: str | None = None


@dataclass(frozen=True, slots=True)
class SearchResponse:
    """Results and metadata from one published snapshot."""

    commit: str | None
    results: list[SearchResult]
    model: str | None = None


@dataclass(frozen=True, slots=True)
class IndexState:
    """Stored metadata and row count. A missing commit means rows are unpublished."""

    commit: str | None
    model: str | None
    facts: int


@dataclass(frozen=True, slots=True)
class _Snapshot:
    key: tuple[str, str, str | None]
    commit: str
    model: str
    slugs: list[str]
    firsts: list[str]
    projects: list[str | None]
    scopes: list[str | None]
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
            self._add_metadata_columns(conn)

    @staticmethod
    def _add_metadata_columns(conn: sqlite3.Connection) -> None:
        """Upgrade older databases and force a metadata refresh."""
        missing = [
            column
            for column in ("project", "scope")
            if not Index._has_column(conn, column)
        ]
        if not missing:
            return
        try:
            Index._write(
                conn,
                [
                    *[
                        (f"ALTER TABLE facts ADD COLUMN {column} TEXT", ())
                        for column in missing
                    ],
                    # Without a stored commit the next check refreshes, which fills project.
                    (_UNPUBLISH, ()),
                ],
            )
        except sqlite3.OperationalError:
            # Another process may have upgraded the database first: its ALTER wins and
            # ours fails with "duplicate column name". Re-raise only if the column is
            # still missing, so a real failure (a lock, a full disk) is not hidden.
            if any(not Index._has_column(conn, column) for column in missing):
                raise

    @staticmethod
    def _has_column(conn: sqlite3.Connection, column: str) -> bool:
        columns: list[tuple[int, str]] = [
            (row[0], row[1]) for row in conn.execute("PRAGMA table_info(facts)")
        ]
        return any(name == column for _, name in columns)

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
            _lock_exclusive(lock)
            try:
                return self._refresh_locked(repo, embedder, conn)
            finally:
                _unlock_exclusive(lock)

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

        plan = self._plan_refresh(facts, stored_rows, same_model=same_model)
        if not same_model:
            self._reset_model(conn, model)
        self._checkpoint_vectors(
            conn, embedder, plan.to_embed, unpublish_first=same_model
        )
        self._publish_refresh(conn, commit, plan)
        return plan.counts

    @staticmethod
    def _plan_refresh(
        facts: list[Fact],
        stored_rows: list[tuple[str, str, str, str | None, str | None]],
        *,
        same_model: bool,
    ) -> _RefreshPlan:
        stored = {
            slug: (sha, first, project, scope)
            for slug, sha, first, project, scope in stored_rows
        }
        to_embed: list[Fact] = []
        to_retag: list[Fact] = []
        added = updated = unchanged = 0
        for fact in facts:
            previous = stored.get(fact.slug)
            if previous is None:
                added += 1
                to_embed.append(fact)
                continue

            sha, first, project, scope = previous
            if not same_model or (sha != fact.sha and sha != fact.raw_sha):
                updated += 1
                to_embed.append(fact)
            else:
                unchanged += 1
                if (
                    sha != fact.sha
                    or first != fact.first
                    or project != fact.project
                    or scope != fact.scope
                ):
                    to_retag.append(fact)

        current = {fact.slug for fact in facts}
        gone = [slug for slug in stored if slug not in current]
        counts = RefreshCounts(added, updated, len(gone), unchanged)
        # A model reset removes the stale rows before any vectors are written.
        return _RefreshPlan(to_embed, to_retag, gone if same_model else [], counts)

    def _reset_model(self, conn: sqlite3.Connection, model: str) -> None:
        # Replace the model and clear its publication in the same write.
        self._write(
            conn,
            [
                ("DELETE FROM facts", ()),
                (_UNPUBLISH, ()),
                (_SET_META, ("model", model)),
                (_SET_META, ("snapshot_format", _SNAPSHOT_FORMAT)),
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
                statements.insert(0, (_UNPUBLISH, ()))
            self._write(conn, statements)

    def _publish_refresh(
        self, conn: sqlite3.Connection, commit: str, plan: _RefreshPlan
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
        statements.append((_SET_META, ("commit", commit)))
        self._write(conn, statements)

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

    def _snapshot(self) -> _Snapshot | None:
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
        snap = _Snapshot(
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
        """Top k by similarity; with a project, its facts from the top 2k come first.

        The first k results are never hidden: the project's facts lead, then the
        remaining first-k results follow in rank order.
        """
        snap = self._snapshot()
        if snap is None:
            return SearchResponse(None, [])
        if snap.model != embedder.model_name:
            msg = "index was built with a different model"
            raise IndexNotReadyError(msg)
        if not snap.slugs:
            return SearchResponse(snap.commit, [], snap.model)
        query_vec = embedder.embed([query])[0]
        if query_vec.shape[0] != snap.matrix.shape[1]:
            msg = "query dimension does not match the index; refresh required"
            raise IndexNotReadyError(msg)
        scores = snap.matrix @ query_vec
        ranked = [int(i) for i in np.argsort(-scores, kind="stable")[: 2 * k]]
        target_scope = (focus if focus is not None else SearchFocus()).target_scope()
        if target_scope is None:
            chosen = ranked[:k]
        else:
            chosen = [j for j in ranked if snap.scopes[j] == target_scope] + [
                j for j in ranked[:k] if snap.scopes[j] != target_scope
            ]
        results = [
            SearchResult(
                snap.slugs[j],
                snap.firsts[j],
                round(float(scores[j]), 4),
                snap.projects[j],
                snap.scopes[j],
            )
            for j in chosen
        ]
        return SearchResponse(snap.commit, results, snap.model)
