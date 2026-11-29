"""Newline-delimited JSON-RPC 2.0 for the MCP stdio transport."""

from __future__ import annotations

import json
import sys
import traceback
from typing import TYPE_CHECKING

from knowledge_mcp.tools import TOOL_DEFINITIONS, Json, call_tool

if TYPE_CHECKING:
    from collections.abc import Callable
    from typing import TextIO

SERVER_NAME = "agent-knowledge"
SERVER_VERSION = "0.1.0"
DEFAULT_PROTOCOL_VERSION = "2025-06-18"

PARSE_ERROR = -32700
INVALID_REQUEST = -32600
METHOD_NOT_FOUND = -32601
INVALID_PARAMS = -32602
INTERNAL_ERROR = -32603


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
    outcome = call_tool(name, arguments)
    if outcome is None:
        return _error(request_id, INVALID_PARAMS, f"unknown tool: {name}")
    content: list[Json] = [{"type": "text", "text": outcome.text}]
    if outcome.diagnostics:
        content.append({"type": "text", "text": outcome.diagnostics})
    return _result(
        request_id,
        {
            "content": content,
            "isError": outcome.is_error,
        },
    )


def handle_message(line: str) -> dict[str, Json] | None:
    """Return the response for one input line, or None when none is owed."""
    try:
        message: Json = json.loads(line)
    except json.JSONDecodeError:
        return _error(None, PARSE_ERROR, "parse error")
    if not isinstance(message, dict):
        return _error(None, INVALID_REQUEST, "a request must be a JSON object")
    method = message.get("method")
    request_id = message.get("id")
    if not isinstance(method, str):
        return _error(request_id, INVALID_REQUEST, "missing method")
    if "id" not in message:
        return None  # a notification, such as notifications/initialized
    raw_params = message.get("params", {})
    params = raw_params if isinstance(raw_params, dict) else {}
    match method:
        case "initialize":
            return _result(request_id, _initialize(params))
        case "ping":
            return _result(request_id, {})
        case "tools/list":
            return _result(request_id, {"tools": list(TOOL_DEFINITIONS)})
        case "tools/call":
            return _tools_call(request_id, params)
        case _:
            return _error(request_id, METHOD_NOT_FOUND, f"method not found: {method}")


def _recover_id(line: str) -> Json:
    """Best-effort request id from a line whose handler failed."""
    try:
        message: Json = json.loads(line)
    except (ValueError, RecursionError):
        return None
    if isinstance(message, dict):
        request_id = message.get("id")
        if isinstance(request_id, str | int):
            return request_id
    return None


def _safe_handle(
    line: str, handler: Callable[[str], dict[str, Json] | None]
) -> dict[str, Json] | None:
    try:
        return handler(line)
    except Exception:  # keep the session alive; report and log everything else
        traceback.print_exc(file=sys.stderr)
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
