"""Newline-delimited JSON-RPC 2.0 for the MCP stdio transport."""

from __future__ import annotations

import json
import logging
import sys
from collections.abc import Callable, Sequence
from typing import TYPE_CHECKING, Protocol

if TYPE_CHECKING:
    from typing import TextIO

log = logging.getLogger("knowledge_mcp")

type Json = bool | int | float | str | list[Json] | dict[str, Json] | None

SERVER_NAME = "agent-knowledge"
SERVER_VERSION = "0.1.0"
DEFAULT_PROTOCOL_VERSION = "2025-06-18"

PARSE_ERROR = -32700
INVALID_REQUEST = -32600
METHOD_NOT_FOUND = -32601
INVALID_PARAMS = -32602
INTERNAL_ERROR = -32603
_SCOPE_SELECTOR_KEYS = frozenset({"scope", "project", "no_scope", "no_project"})
_READ_SELECTOR_KEYS = _SCOPE_SELECTOR_KEYS | {"all", "limit"}


class _ToolOutcome(Protocol):
    @property
    def text(self) -> str: ...

    @property
    def is_error(self) -> bool: ...

    @property
    def diagnostics(self) -> str: ...


_ToolCaller = Callable[[str, dict[str, Json]], _ToolOutcome | None]
_definitions: tuple[dict[str, Json], ...] = ()
_call: _ToolCaller | None = None


def bind_tools(definitions: Sequence[dict[str, Json]], call: _ToolCaller) -> None:
    """Attach the tool list and caller. The parent wires these before serve()."""
    global _definitions, _call
    _definitions = tuple(definitions)
    _call = call


class _JsonObject(dict[str, Json]):
    duplicate_keys: frozenset[str]

    def __init__(self, pairs: list[tuple[str, Json]]) -> None:
        super().__init__()
        repeated: set[str] = set()
        for key, value in pairs:
            if key in self:
                repeated.add(key)
            self[key] = value
        self.duplicate_keys = frozenset(repeated)


def _decode(line: str) -> Json:
    return json.loads(line, object_pairs_hook=_JsonObject)


def _error(request_id: Json, code: int, message: str) -> dict[str, Json]:
    return {
        "jsonrpc": "2.0",
        "id": request_id,
        "error": {"code": code, "message": message},
    }


def _result(request_id: Json, result: dict[str, Json]) -> dict[str, Json]:
    return {"jsonrpc": "2.0", "id": request_id, "result": result}


def _initialize(params: dict[str, Json]) -> dict[str, Json]:
    version = params.get("protocolVersion")
    return {
        "protocolVersion": version
        if isinstance(version, str)
        else DEFAULT_PROTOCOL_VERSION,
        "capabilities": {"tools": {}},
        "serverInfo": {"name": SERVER_NAME, "version": SERVER_VERSION},
    }


def _tools_call(request_id: Json, params: dict[str, Json]) -> dict[str, Json]:
    name = params.get("name")
    arguments = params.get("arguments", {})
    if not isinstance(name, str) or not isinstance(arguments, dict):
        return _error(
            request_id,
            INVALID_PARAMS,
            "tools/call needs a name and an arguments object",
        )
    selector_keys = (
        _READ_SELECTOR_KEYS
        if name in {"knowledge_search", "knowledge_index"}
        else _SCOPE_SELECTOR_KEYS
    )
    duplicate_selectors: frozenset[str] = (
        arguments.duplicate_keys & selector_keys
        if isinstance(arguments, _JsonObject)
        else frozenset()
    )
    if duplicate_selectors:
        selectors = ", ".join(sorted(duplicate_selectors))
        return _error(
            request_id, INVALID_PARAMS, f"repeated scope selector: {selectors}"
        )
    if _call is None:
        return _error(request_id, INTERNAL_ERROR, "tools are not configured")
    outcome = _call(name, arguments)
    if outcome is None:
        return _error(request_id, INVALID_PARAMS, f"unknown tool: {name}")
    content: list[Json] = [{"type": "text", "text": outcome.text}]
    if outcome.diagnostics:
        content.append({"type": "text", "text": outcome.diagnostics})
    return _result(request_id, {"content": content, "isError": outcome.is_error})


def _request_id(value: Json) -> str | int | None:
    # bool is a subclass of int in Python, but a distinct JSON type.
    if isinstance(value, str) or type(value) is int:
        return value
    return None


def _request_problem(message: dict[str, Json]) -> str:
    if message.get("jsonrpc") != "2.0":
        return 'jsonrpc must be "2.0"'
    if not isinstance(message.get("method"), str):
        return "missing method"
    if "id" in message and _request_id(message["id"]) is None:
        return "id must be a string or integer"
    return ""


def _dispatch(request_id: Json, method: Json, params: Json) -> dict[str, Json]:
    if not isinstance(params, dict):
        return _error(request_id, INVALID_PARAMS, "params must be an object")
    match method:
        case "initialize":
            return _result(request_id, _initialize(params))
        case "ping":
            return _result(request_id, {})
        case "tools/list":
            return _result(request_id, {"tools": list(_definitions)})
        case "tools/call":
            return _tools_call(request_id, params)
        case _:
            return _error(request_id, METHOD_NOT_FOUND, f"method not found: {method}")


def handle_message(line: str) -> dict[str, Json] | None:
    """Return the response for one input line, or None when none is owed."""
    try:
        message = _decode(line)
    except json.JSONDecodeError:
        return _error(None, PARSE_ERROR, "parse error")
    if not isinstance(message, dict):
        return _error(None, INVALID_REQUEST, "a request must be a JSON object")
    request_id = _request_id(message.get("id"))
    if problem := _request_problem(message):
        return _error(request_id, INVALID_REQUEST, problem)
    if request_id is None:
        return None  # notifications receive no response, even for invalid params
    return _dispatch(request_id, message["method"], message.get("params", {}))


def _recover_id(line: str) -> str | int | None:
    """Best-effort request id from a line whose handler failed."""
    try:
        message = _decode(line)
    except (ValueError, RecursionError):
        return None
    if isinstance(message, dict):
        return _request_id(message.get("id"))
    return None


def _safe_handle(
    line: str, handler: Callable[[str], dict[str, Json] | None]
) -> dict[str, Json] | None:
    try:
        return handler(line)
    except Exception:  # keep the session alive; report and log everything else
        log.exception("agent-knowledge: request failed")
        return _error(_recover_id(line), INTERNAL_ERROR, "internal error")


def serve(
    source: TextIO,
    sink: TextIO,
    handler: Callable[[str], dict[str, Json] | None] = handle_message,
) -> None:
    """Read one message per line from source; write one response per line to sink."""
    for raw in source:
        line = raw.strip()
        if not line:
            continue
        response = _safe_handle(line, handler)
        if response is None:
            continue
        sink.write(json.dumps(response, separators=(",", ":")) + "\n")
        sink.flush()
    print("agent-knowledge: input closed", file=sys.stderr)
