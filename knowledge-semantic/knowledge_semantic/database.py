"""The vector store's SQLite schema, its upgrade, and its one way to write."""

from __future__ import annotations

import sqlite3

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

UNPUBLISH = "DELETE FROM meta WHERE key = 'commit'"
SET_META = "INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)"
_BUMP_GENERATION = (
    "INSERT INTO meta (key, value) VALUES ('generation', '1') "
    "ON CONFLICT(key) DO UPDATE SET value = CAST(value AS INTEGER) + 1"
)


def write(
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


def _has_column(conn: sqlite3.Connection, column: str) -> bool:
    columns: list[tuple[int, str]] = [
        (row[0], row[1]) for row in conn.execute("PRAGMA table_info(facts)")
    ]
    return any(name == column for _, name in columns)


def add_metadata_columns(conn: sqlite3.Connection) -> None:
    """Upgrade older databases and force a metadata refresh."""
    missing = [
        column for column in ("project", "scope") if not _has_column(conn, column)
    ]
    if not missing:
        return
    try:
        write(
            conn,
            [
                *[
                    (f"ALTER TABLE facts ADD COLUMN {column} TEXT", ())
                    for column in missing
                ],
                # Without a stored commit the next check refreshes, which fills project.
                (UNPUBLISH, ()),
            ],
        )
    except sqlite3.OperationalError:
        # Another process may have upgraded the database first: its ALTER wins and
        # ours fails with "duplicate column name". Re-raise only if the column is
        # still missing, so a real failure (a lock, a full disk) is not hidden.
        if any(not _has_column(conn, column) for column in missing):
            raise
