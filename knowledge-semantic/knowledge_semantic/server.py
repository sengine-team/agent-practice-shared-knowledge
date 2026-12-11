"""HTTP front end: /search and /health."""

from __future__ import annotations

import json
import logging
import threading
import time
from dataclasses import asdict
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import TYPE_CHECKING, ClassVar, final, override
from urllib.parse import SplitResult, parse_qs, urlsplit

from knowledge_semantic.facts import PROJECT_RE, SCOPE_RE
from knowledge_semantic.index import IndexNotReadyError, head_commit

if TYPE_CHECKING:
    from collections.abc import Callable, Mapping
    from pathlib import Path

    from knowledge_semantic.embedder import Embedder
    from knowledge_semantic.index import Index

log = logging.getLogger("knowledge_semantic")

MAX_QUERY_CHARS = 500
MAX_K = 50
DEFAULT_K = 10
DEFAULT_CHECK_INTERVAL = 10.0
DEFAULT_BACKGROUND_INTERVAL = 300.0
DEFAULT_MAX_CONCURRENT_SEARCHES = 4
REQUEST_TIMEOUT_SECONDS = 10

type Reply = tuple[int, Mapping[str, object]]


class BadRequestError(ValueError):
    """Raised for a request the client must fix."""


@final
class Service:
    def __init__(
        self,
        repo: Path,
        index: Index,
        embedder: Embedder,
        *,
        check_interval: float = DEFAULT_CHECK_INTERVAL,
        clock: Callable[[], float] = time.monotonic,
        max_concurrent_searches: int = DEFAULT_MAX_CONCURRENT_SEARCHES,
    ) -> None:
        self.repo: Path = repo
        self.index: Index = index
        self.embedder: Embedder = embedder
        self.search_slots: threading.BoundedSemaphore = threading.BoundedSemaphore(
            max_concurrent_searches
        )
        self._check_interval: float = check_interval
        self._clock: Callable[[], float] = clock
        self._last_check: float | None = None
        self._refresh_lock: threading.Lock = threading.Lock()
        self._worker_lock: threading.Lock = threading.Lock()
        self._worker: threading.Thread | None = None

    def _refresh_locked(self) -> None:
        try:
            head = head_commit(self.repo)
            state = self.index.state()
            if head != state.commit or state.model != self.embedder.model_name:
                counts = self.index.refresh(self.repo, self.embedder)
                log.info("refreshed %s", counts)
        except Exception:
            log.exception("refresh failed; serving the current index")
        finally:
            self._last_check = self._clock()

    def refresh_now(self) -> None:
        """Check HEAD and model, refresh if either moved; waits for any refresh in progress."""
        with self._refresh_lock:
            self._refresh_locked()

    def ensure_fresh(self) -> None:
        """Start a background refresh check if the throttle interval has passed; never blocks.

        The caller keeps serving the current snapshot while the check or refresh runs.
        """
        now = self._clock()
        last = self._last_check
        if last is not None and now - last <= self._check_interval:
            return
        with self._worker_lock:
            self._last_check = now
            if self._worker is not None and self._worker.is_alive():
                return
            self._worker = threading.Thread(
                target=self.refresh_now, name="refresh-on-demand", daemon=True
            )
            self._worker.start()


@final
class KnowledgeHTTPServer(ThreadingHTTPServer):
    daemon_threads: bool = True

    def __init__(self, address: tuple[str, int], service: Service) -> None:
        super().__init__(address, Handler)
        self.service: Service = service


def _route_of(path: str) -> str:
    """Path without query, safe on malformed input; used for logging only."""
    try:
        return urlsplit(path).path
    except ValueError:
        return "?"


@final
class Handler(BaseHTTPRequestHandler):
    timeout: ClassVar[float | None] = REQUEST_TIMEOUT_SECONDS

    def _send(self, status: int, payload: Mapping[str, object]) -> None:
        data = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    @staticmethod
    def _parse_search(query: str) -> tuple[str, int, str | None, str | None]:
        params = parse_qs(query, keep_blank_values=True)
        q = params.get("q", [""])[0].strip()
        if not 1 <= len(q) <= MAX_QUERY_CHARS:
            msg = f"q is required, 1..{MAX_QUERY_CHARS} characters"
            raise BadRequestError(msg)
        k = DEFAULT_K
        if "k" in params:
            try:
                k = int(params["k"][0])
            except ValueError:
                msg = "k must be an integer"
                raise BadRequestError(msg) from None
        if not 1 <= k <= MAX_K:
            msg = f"k must be 1..{MAX_K}"
            raise BadRequestError(msg)
        project: str | None = None
        if "project" in params:
            if len(params["project"]) != 1:
                raise BadRequestError("project may only be given once")
            project = params["project"][0]
            if not PROJECT_RE.fullmatch(project):
                msg = "project must match [A-Za-z0-9_][A-Za-z0-9._-]{0,99}"
                raise BadRequestError(msg)
        scope: str | None = None
        if "scope" in params:
            if len(params["scope"]) != 1:
                raise BadRequestError("scope may only be given once")
            scope = params["scope"][0]
            if not SCOPE_RE.fullmatch(scope):
                msg = "scope must match [a-z]+:[A-Za-z0-9_][A-Za-z0-9._-]{0,99}"
                raise BadRequestError(msg)
        if project is not None and scope is not None:
            msg = "project and scope cannot be used together"
            raise BadRequestError(msg)
        return q, k, project, scope

    @staticmethod
    def _health(service: Service) -> Reply:
        state = service.index.state()
        return 200, {
            "ok": True,
            "commit": state.commit,
            "facts": state.facts if state.commit is not None else 0,
            "model": state.model if state.commit is not None else None,
        }

    def _search(self, service: Service, query: str) -> Reply:
        q, k, project, scope = self._parse_search(query)
        log.info("search q_len=%d k=%d", len(q), k)
        if not service.search_slots.acquire(blocking=False):
            return 503, {"error": "busy"}
        try:
            service.ensure_fresh()
            response = service.index.search(
                q, k, service.embedder, project=project, scope=scope
            )
        finally:
            service.search_slots.release()
        return 200, {
            "commit": response.commit,
            "model": response.model,
            "results": [asdict(r) for r in response.results],
        }

    def _route(self, service: Service, parts: SplitResult) -> Reply:
        if parts.path == "/health":
            return self._health(service)
        if parts.path == "/search":
            return self._search(service, parts.query)
        return 404, {"error": "not found"}

    def do_GET(self) -> None:
        try:
            parts = urlsplit(self.path)
        except ValueError:
            self._send(400, {"error": "malformed request target"})
            return
        server = self.server
        if not isinstance(server, KnowledgeHTTPServer):
            self._send(500, {"error": "internal"})
            return
        try:
            reply = self._route(server.service, parts)
        except BadRequestError as exc:
            reply = 400, {"error": str(exc)}
        except IndexNotReadyError:
            reply = 503, {"error": "index not ready"}
        except Exception:
            # Log the route and traceback only; never the query text.
            log.exception("request failed on %s", parts.path)
            reply = 500, {"error": "internal"}
        self._send(*reply)

    @override
    def log_request(self, code: int | str = "-", size: int | str = "-") -> None:
        log.info(
            "%s %s -> %s",
            getattr(self, "command", "?"),
            _route_of(getattr(self, "path", "")),
            code,
        )

    @override
    def log_error(self, format: str, *args: object) -> None:
        log.warning("http error: %s", format)  # args may carry request text


def make_server(service: Service, host: str, port: int) -> KnowledgeHTTPServer:
    return KnowledgeHTTPServer((host, port), service)


def start_background_refresher(
    service: Service, stop: threading.Event, interval: float
) -> threading.Thread:
    def run() -> None:
        while True:
            service.refresh_now()
            if stop.wait(interval):
                return

    thread = threading.Thread(target=run, name="refresher", daemon=True)
    thread.start()
    return thread
