"""Entry point: serve MCP over stdio."""

from __future__ import annotations

import sys

from knowledge_mcp.protocol import serve


def main() -> int:
    serve(sys.stdin, sys.stdout)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
