"""Entry point: serve MCP over stdio."""

from __future__ import annotations

import io
import sys

from knowledge_mcp.protocol import serve


def main() -> int:
    source = io.TextIOWrapper(sys.stdin.buffer, encoding="utf-8", errors="replace")
    sink = io.TextIOWrapper(sys.stdout.buffer, encoding="utf-8", newline="\n")
    serve(source, sink)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
