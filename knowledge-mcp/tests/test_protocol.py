from __future__ import annotations

import io
import json
import subprocess
import sys
from pathlib import Path
from typing import TYPE_CHECKING

import pytest

from knowledge_mcp.protocol import bind_tools, handle_message, serve
from knowledge_mcp.tools import LINES_PREFIX, TOOL_DEFINITIONS, call_tool

if TYPE_CHECKING:
    from knowledge_mcp.protocol import Json

RUN_PY = Path(__file__).resolve().parent.parent / "run.py"


@pytest.fixture(autouse=True)
def _bound_tools() -> None:
    bind_tools(TOOL_DEFINITIONS, call_tool)


def _request(
    method: str, params: dict[str, Json] | None = None, request_id: int | str = 1
) -> str:
    message: dict[str, Json] = {"jsonrpc": "2.0", "id": request_id, "method": method}
    if params is not None:
        message["params"] = params
    return json.dumps(message)


def _result(line: str) -> dict[str, Json]:
    response = handle_message(line)
    assert response is not None
    result = response["result"]
    assert isinstance(result, dict)
    return result


def test_initialize_echoes_protocol_version() -> None:
    result = _result(_request("initialize", {"protocolVersion": "2024-11-05"}))
    assert result["protocolVersion"] == "2024-11-05"
    assert result["serverInfo"] == {"name": "agent-knowledge", "version": "0.1.0"}
    assert result["capabilities"] == {"tools": {}}


def test_initialized_notification_gets_no_response() -> None:
    line = json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"})
    assert handle_message(line) is None


def test_notification_with_invalid_params_gets_no_response() -> None:
    line = '{"jsonrpc":"2.0","method":"notifications/initialized","params":[]}'
    assert handle_message(line) is None


def test_ping() -> None:
    assert _result(_request("ping")) == {}


def test_tools_list_names_and_required() -> None:
    tools = _result(_request("tools/list"))["tools"]
    assert isinstance(tools, list)
    names: list[Json] = []
    for tool in tools:
        assert isinstance(tool, dict)
        names.append(tool["name"])
        schema = tool["inputSchema"]
        assert isinstance(schema, dict)
        assert schema["type"] == "object"
        assert isinstance(schema["required"], list)
    assert names == [
        "knowledge_search",
        "knowledge_index",
        "knowledge_show",
        "knowledge_fact",
        "knowledge_propose",
    ]


def test_unknown_method() -> None:
    response = handle_message(_request("nope", request_id=7))
    assert response == {
        "jsonrpc": "2.0",
        "id": 7,
        "error": {"code": -32601, "message": "method not found: nope"},
    }


def test_malformed_json_then_server_keeps_running() -> None:
    source = io.StringIO("{not json\n\n" + _request("ping", request_id=2) + "\n")
    sink = io.StringIO()
    serve(source, sink)
    first, second = (json.loads(line) for line in sink.getvalue().splitlines())
    assert first["error"]["code"] == -32700
    assert first["id"] is None
    assert second == {"jsonrpc": "2.0", "id": 2, "result": {}}


def test_unknown_tool_is_invalid_params() -> None:
    response = handle_message(_request("tools/call", {"name": "nope", "arguments": {}}))
    assert response is not None
    error = response["error"]
    assert isinstance(error, dict)
    assert error["code"] == -32602


@pytest.mark.parametrize(
    ("tool", "selector"),
    [
        ("knowledge_fact", "scope"),
        ("knowledge_fact", "project"),
        ("knowledge_fact", "no_scope"),
        ("knowledge_fact", "no_project"),
        ("knowledge_search", "all"),
        ("knowledge_search", "limit"),
        ("knowledge_index", "all"),
        ("knowledge_index", "limit"),
    ],
)
def test_repeated_scope_selector_in_raw_json_is_a_tool_error(
    tool: str, selector: str
) -> None:
    arguments = f'"{selector}":"first","{selector}":"second"'
    prefix = '"slug":"s","body":"b","writer":"agent:codex",'
    if tool in {"knowledge_search", "knowledge_index"}:
        prefix = '"terms":"search",' if tool == "knowledge_search" else ""
        val1, val2 = ("1", "2") if selector == "limit" else ("true", "false")
        arguments = f'"{selector}":{val1},"{selector}":{val2}'
    line = (
        '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":'
        + f'{{"name":"{tool}","arguments":{{{prefix}{arguments}}}}}}}'
    )
    response = handle_message(line)
    assert response is not None
    assert response["error"] == {
        "code": -32602,
        "message": f"repeated scope selector: {selector}",
    }


@pytest.mark.parametrize("request_id", [0, "001"])
def test_run_py_validates_envelopes_over_stdio(request_id: int | str) -> None:
    invalid_notification = '{"method":"notifications/initialized"}'
    valid_notification = '{"jsonrpc":"2.0","method":"notifications/initialized"}'
    done = subprocess.run(
        [sys.executable, str(RUN_PY)],
        input="\n".join(
            (
                invalid_notification,
                valid_notification,
                _request("ping", request_id=request_id),
                "",
            )
        ),
        capture_output=True,
        text=True,
        timeout=15,
        check=False,
    )
    assert done.returncode == 0
    first, second = (json.loads(line) for line in done.stdout.splitlines())
    assert first["error"]["code"] == -32600
    assert first["id"] is None
    assert second == {"jsonrpc": "2.0", "id": request_id, "result": {}}
    assert type(second["id"]) is type(request_id)


@pytest.mark.parametrize(
    "version_field",
    [{}, {"jsonrpc": "1.0"}, {"jsonrpc": 2.0}, {"jsonrpc": None}],
    ids=["missing", "old-version", "number", "null"],
)
def test_rejects_invalid_jsonrpc_version(version_field: dict[str, Json]) -> None:
    response = handle_message(
        json.dumps({"method": "ping", "id": "001", **version_field})
    )
    assert response is not None
    error = response["error"]
    assert isinstance(error, dict)
    assert error["code"] == -32600
    assert response["id"] == "001"


@pytest.mark.parametrize("request_id", [None, True, False, 1.0, 1.5, [], {}])
def test_rejects_invalid_request_id(request_id: Json) -> None:
    response = handle_message(
        json.dumps({"jsonrpc": "2.0", "method": "ping", "id": request_id})
    )
    assert response is not None
    error = response["error"]
    assert isinstance(error, dict)
    assert error["code"] == -32600
    assert response["id"] is None


@pytest.mark.parametrize("params", [None, False, 1, "text", []])
def test_rejects_non_object_params(params: Json) -> None:
    response = handle_message(
        json.dumps({"jsonrpc": "2.0", "method": "ping", "id": "001", "params": params})
    )
    assert response is not None
    error = response["error"]
    assert isinstance(error, dict)
    assert error["code"] == -32602
    assert response["id"] == "001"


@pytest.mark.parametrize("request_id", [7, "abc-1"])
@pytest.mark.usefixtures("fake_cli")
def test_tools_call_success_shape_and_id_echo(request_id: int | str) -> None:
    message: dict[str, Json] = {
        "jsonrpc": "2.0",
        "id": request_id,
        "method": "tools/call",
        "params": {"name": "knowledge_index", "arguments": {}},
    }
    response = handle_message(json.dumps(message))
    assert response == {
        "jsonrpc": "2.0",
        "id": request_id,
        "result": {
            "content": [{"type": "text", "text": LINES_PREFIX + "fake output\n"}],
            "isError": False,
        },
    }


@pytest.mark.usefixtures("fake_cli")
def test_successful_tool_preserves_cli_diagnostics(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv(
        "FAKE_WARNING", "committed locally; run knowledge-sync to retry\n"
    )
    result = _result(
        _request("tools/call", {"name": "knowledge_index", "arguments": {}})
    )
    assert result == {
        "content": [
            {"type": "text", "text": LINES_PREFIX + "fake output\n"},
            {
                "type": "text",
                "text": "committed locally; run knowledge-sync to retry\n",
            },
        ],
        "isError": False,
    }


@pytest.mark.parametrize(
    "params",
    [{"arguments": {}}, {"name": "knowledge_index", "arguments": "no"}],
    ids=["missing-name", "non-dict-arguments"],
)
def test_tools_call_bad_params_is_invalid_params(params: dict[str, Json]) -> None:
    response = handle_message(_request("tools/call", params))
    assert response is not None
    error = response["error"]
    assert isinstance(error, dict)
    assert error["code"] == -32602


def test_json_array_body_is_invalid_request() -> None:
    response = handle_message("[1, 2]")
    assert response is not None
    error = response["error"]
    assert isinstance(error, dict)
    assert error["code"] == -32600
    assert response["id"] is None


def _ids(sink: io.StringIO) -> list[Json]:
    return [json.loads(line) for line in sink.getvalue().splitlines()]


@pytest.mark.usefixtures("fake_cli")
def test_nul_argument_then_server_answers_next_request() -> None:
    call = _request(
        "tools/call",
        {"name": "knowledge_search", "arguments": {"terms": "a\u0000b"}},
        1,
    )
    sink = io.StringIO()
    serve(io.StringIO(call + "\n" + _request("ping", request_id=2) + "\n"), sink)
    first, second = _ids(sink)
    assert isinstance(first, dict)
    result = first["result"]
    assert isinstance(result, dict)
    assert result["isError"] is True
    assert second == {"jsonrpc": "2.0", "id": 2, "result": {}}


def test_raising_handler_returns_internal_error_and_continues() -> None:
    def handler(line: str) -> dict[str, Json] | None:
        if '"id":1' in line:
            raise RuntimeError("boom")
        return handle_message(line)

    source = io.StringIO(
        _request("ping", request_id=1).replace(" ", "")
        + "\n"
        + _request("ping", request_id=2)
        + "\n"
    )
    sink = io.StringIO()
    serve(source, sink, handler)
    first, second = _ids(sink)
    assert first == {
        "jsonrpc": "2.0",
        "id": 1,
        "error": {"code": -32603, "message": "internal error"},
    }
    assert second == {"jsonrpc": "2.0", "id": 2, "result": {}}


def test_deeply_nested_json_does_not_end_the_session() -> None:
    deep = "[" * 100000 + "]" * 100000
    sink = io.StringIO()
    serve(io.StringIO(deep + "\n" + _request("ping", request_id=3) + "\n"), sink)
    first, second = _ids(sink)
    assert isinstance(first, dict)
    assert first["error"] == {"code": -32603, "message": "internal error"}
    assert second == {"jsonrpc": "2.0", "id": 3, "result": {}}


def test_invalid_utf8_input_bytes_do_not_end_the_loop() -> None:
    payload = b"\xff\xfe bad\n" + _request("ping", request_id=4).encode() + b"\n"
    done = subprocess.run(
        [sys.executable, str(RUN_PY)],
        input=payload,
        capture_output=True,
        timeout=15,
        check=False,
    )
    lines = [json.loads(line) for line in done.stdout.decode().splitlines()]
    assert lines[0]["error"]["code"] == -32700
    assert lines[1] == {"jsonrpc": "2.0", "id": 4, "result": {}}
