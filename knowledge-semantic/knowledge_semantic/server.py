"""HTTP front end: /search and /health."""

from __future__ import annotations

import json
import logging
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import TYPE_CHECKING, ClassVar, Protocol, final, override
from urllib.parse import SplitResult, parse_qs, urlsplit

from knowledge_semantic.contracts import PROJECT_RE, SCOPE_RE, IndexNotReadyError

if TYPE_CHECKING:
    import re
    from collections.abc import Mapping, Sequence

log = logging.getLogger("knowledge_semantic")

MAX_QUERY_CHARS = 500
MAX_K = 50
DEFAULT_K = 10
DEFAULT_BACKGROUND_INTERVAL = 300.0
REQUEST_TIMEOUT_SECONDS = 10

type Reply = tuple[int, Mapping[str, object]]
type _Params = dict[str, list[str]]


class BadRequestError(ValueError):
    """Raised for a request the client must fix."""


class _QueryHit(Protocol):
    @property
    def slug(self) -> str: ...

    @property
    def first(self) -> str: ...

    @property
    def score(self) -> float: ...

    @property
    def project(self) -> str | None: ...

    @property
    def scope(self) -> str | None: ...


class _QueryAnswer(Protocol):
    @property
    def commit(self) -> str | None: ...

    @property
    def model(self) -> str | None: ...

    @property
    def results(self) -> Sequence[_QueryHit]: ...


class _HttpService(Protocol):
    search_slots: threading.BoundedSemaphore

    def ensure_fresh(self) -> None: ...

    def refresh_now(self) -> None: ...

    def search(
        self, q: str, k: int, project: str | None, scope: str | None
    ) -> _QueryAnswer: ...

    def index_health(self) -> tuple[str | None, int, str | None]: ...


@final
class KnowledgeHTTPServer(ThreadingHTTPServer):
    daemon_threads: bool = True

    def __init__(self, address: tuple[str, int], service: _HttpService) -> None:
        super().__init__(address, Handler)
        self.service: _HttpService = service


def _route_of(path: str) -> str:
    """Path without query, safe on malformed input; used for logging only."""
    try:
        return urlsplit(path).path
    except ValueError:
        return "?"


def _required_query(params: _Params) -> str:
    q = params.get("q", [""])[0].strip()
    if not 1 <= len(q) <= MAX_QUERY_CHARS:
        msg = f"q is required, 1..{MAX_QUERY_CHARS} characters"
        raise BadRequestError(msg)
    return q


def _bounded_k(params: _Params) -> int:
    if "k" not in params:
        return DEFAULT_K
    try:
        k = int(params["k"][0])
    except ValueError:
        msg = "k must be an integer"
        raise BadRequestError(msg) from None
    if not 1 <= k <= MAX_K:
        msg = f"k must be 1..{MAX_K}"
        raise BadRequestError(msg)
    return k


def _one_value(
    params: _Params, key: str, pattern: re.Pattern[str], detail: str
) -> str | None:
    if key not in params:
        return None
    if len(params[key]) != 1:
        raise BadRequestError(f"{key} may only be given once")
    value = params[key][0]
    if pattern.fullmatch(value) is None:
        raise BadRequestError(detail)
    return value


def _parse_search(query: str) -> tuple[str, int, str | None, str | None]:
    params = parse_qs(query, keep_blank_values=True)
    q = _required_query(params)
    k = _bounded_k(params)
    project = _one_value(
        params,
        "project",
        PROJECT_RE,
        "project must match [A-Za-z0-9_][A-Za-z0-9._-]{0,99}",
    )
    scope = _one_value(
        params,
        "scope",
        SCOPE_RE,
        "scope must match [a-z]+:[A-Za-z0-9_][A-Za-z0-9._-]{0,99}",
    )
    if project is not None and scope is not None:
        msg = "project and scope cannot be used together"
        raise BadRequestError(msg)
    return q, k, project, scope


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
    def _health(service: _HttpService) -> Reply:
        commit, facts, model = service.index_health()
        return 200, {"ok": True, "commit": commit, "facts": facts, "model": model}

    def _search(self, service: _HttpService, query: str) -> Reply:
        q, k, project, scope = _parse_search(query)
        log.info("search q_len=%d k=%d", len(q), k)
        if not service.search_slots.acquire(blocking=False):
            return 503, {"error": "busy"}
        try:
            service.ensure_fresh()
            response = service.search(q, k, project, scope)
        finally:
            service.search_slots.release()
        return 200, {
            "commit": response.commit,
            "model": response.model,
            "results": [
                {
                    "slug": hit.slug,
                    "first": hit.first,
                    "score": hit.score,
                    "project": hit.project,
                    "scope": hit.scope,
                }
                for hit in response.results
            ],
        }

    def _route(self, service: _HttpService, parts: SplitResult) -> Reply:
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
        del size  # http.server passes only the code.
        log.info(
            "%s %s -> %s",
            getattr(self, "command", "?"),
            _route_of(getattr(self, "path", "")),
            code,
        )

    @override
    def log_error(self, format: str, *args: object) -> None:
        log.warning("http error: %s", format)  # args may carry request text


def make_server(service: _HttpService, host: str, port: int) -> KnowledgeHTTPServer:
    return KnowledgeHTTPServer((host, port), service)


def start_background_refresher(
    service: _HttpService, stop: threading.Event, interval: float
) -> threading.Thread:
    def run() -> None:
        while True:
            service.refresh_now()
            if stop.wait(interval):
                return

    thread = threading.Thread(target=run, name="refresher", daemon=True)
    thread.start()
    return thread
