"""Command line entry point."""

from __future__ import annotations

import argparse
import logging
import signal
import sqlite3
import subprocess
import sys
import threading
import urllib.request
from pathlib import Path
from typing import TYPE_CHECKING

from knowledge_semantic.embedder import BgeM3Embedder
from knowledge_semantic.index import Index
from knowledge_semantic.refresh import Service
from knowledge_semantic.server import (
    DEFAULT_BACKGROUND_INTERVAL,
    make_server,
    start_background_refresher,
)

if TYPE_CHECKING:
    from collections.abc import Sequence

DEFAULT_PORT = 8765
# What a bad repo, database, model or index raises. Anything else is a bug: it keeps its
# traceback, and Python exits 1 for it too.
_REPORTED_ERRORS = (
    ImportError,
    OSError,
    RuntimeError,
    ValueError,
    sqlite3.Error,
    subprocess.SubprocessError,
)


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="knowledge-semantic")
    sub = parser.add_subparsers(dest="command", required=True)

    def common(p: argparse.ArgumentParser) -> None:
        p.add_argument("--repo", type=Path, required=True)
        p.add_argument("--db", type=Path, default=None)
        p.add_argument(
            "--model", required=True, help="local snapshot path or cached model name"
        )

    serve = sub.add_parser("serve", help="run the HTTP service")
    common(serve)
    serve.add_argument("--host", default="127.0.0.1")
    serve.add_argument("--port", type=int, default=DEFAULT_PORT)

    refresh = sub.add_parser("refresh", help="update the index from the repo")
    common(refresh)

    search = sub.add_parser("search", help="refresh, then search")
    common(search)
    search.add_argument("-k", type=int, default=10)
    search.add_argument("query", nargs="+")

    health = sub.add_parser("health", help="query a running service")
    health.add_argument("--host", default="127.0.0.1")
    health.add_argument("--port", type=int, default=DEFAULT_PORT)
    return parser


def _serve(repo: Path, db: Path | None, model: str, host: str, port: int) -> int:
    service = Service(repo, Index(db), BgeM3Embedder(model))
    server = make_server(service, host, port)
    stop = threading.Event()

    def on_term(_signum: int, _frame: object) -> None:
        stop.set()
        # shutdown() blocks until serve_forever exits, so it must not run on this thread.
        threading.Thread(target=server.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, on_term)
    start_background_refresher(service, stop, DEFAULT_BACKGROUND_INTERVAL)
    try:
        server.serve_forever()
    finally:
        stop.set()
        server.server_close()
    return 0


def _health(host: str, port: int) -> int:
    url = f"http://{host}:{port}/health"
    try:
        with urllib.request.urlopen(url, timeout=5) as resp:
            body = resp.read().decode("utf-8")
    except OSError as exc:  # URLError is an OSError
        print(f"health check failed: {exc}", file=sys.stderr)
        return 1
    print(body)
    return 0


class Args(argparse.Namespace):
    command: str = ""
    repo: Path = Path()
    db: Path | None = None
    model: str = ""
    host: str = "127.0.0.1"
    port: int = DEFAULT_PORT
    k: int = 10
    query: Sequence[str] = ()


def main(argv: Sequence[str] | None = None) -> int:
    args = _parser().parse_args(argv, namespace=Args())
    logging.basicConfig(
        level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s"
    )
    try:
        if args.command == "health":
            return _health(args.host, args.port)
        if args.command == "serve":
            return _serve(args.repo, args.db, args.model, args.host, args.port)
        index = Index(args.db)
        embedder = BgeM3Embedder(args.model)
        counts = index.refresh(args.repo, embedder)
        if args.command == "refresh":
            print(counts)
            return 0
        for r in index.search(" ".join(args.query), args.k, embedder).results:
            print(f"{r.slug}: {r.first}  ({r.score})")
    except _REPORTED_ERRORS as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    return 0
