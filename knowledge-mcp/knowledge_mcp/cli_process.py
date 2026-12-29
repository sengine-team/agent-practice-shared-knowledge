"""Run one knowledge-remember command with a time limit, never through a shell."""

from __future__ import annotations

import contextlib
import os
import shutil
import signal
import subprocess
from dataclasses import dataclass
from pathlib import Path

KILL_WAIT_S = 5
CLI_NAME = "knowledge-remember"


@dataclass(frozen=True)
class ToolOutcome:
    text: str
    is_error: bool
    diagnostics: str = ""


@dataclass(frozen=True)
class CliCall:
    argv: list[str]
    stdin: str
    timeout: int
    writer: str | None = None
    prefix: str = ""


def find_cli() -> str:
    """KNOWLEDGE_REMEMBER, else ../bin beside the package (plugin bundle), else PATH."""
    override = os.environ.get("KNOWLEDGE_REMEMBER")
    if override:
        return override
    bundled = Path(__file__).resolve().parents[2] / "bin" / CLI_NAME
    if bundled.is_file() and os.access(bundled, os.X_OK):
        return str(bundled)
    return shutil.which(CLI_NAME) or CLI_NAME


def windows_interpreter(cli: str) -> str | None:
    """Program named by a shebang, so Windows can start a script CreateProcess cannot."""
    try:
        first = Path(cli).read_text(encoding="utf-8").splitlines()[0]
    except (OSError, IndexError, UnicodeError):
        return None
    if not first.startswith("#!"):
        return None
    rest = first[2:].strip()
    if "/env " in rest or rest.startswith("env "):
        tail = rest.split("/env ", 1)[1] if "/env " in rest else rest[4:]
        words = tail.split()
        return (shutil.which(words[0]) or words[0]) if words else None
    return rest


def _cli_argv(cli: str, args: list[str]) -> list[str]:
    if os.name != "nt":
        return [cli, *args]
    program = windows_interpreter(cli)
    if program is None:
        return [cli, *args]
    return [program, Path(cli).as_posix(), *args]


def _taskkill(pid: int) -> bool:
    command = ["taskkill", "/F", "/T", "/PID", str(pid)]
    done = subprocess.run(command, capture_output=True, text=True, check=False)
    return done.returncode == 0


def _kill_group(proc: subprocess.Popen[bytes]) -> bool:
    """Kill the child and everything it started (curl, git, ssh), then reap it.

    Returns False when a descendant that left the group still holds the pipes: the
    pipes are closed and the child reaped, but its output is lost.
    """
    if os.name == "nt":
        killed = _taskkill(proc.pid)
        try:
            proc.wait(timeout=KILL_WAIT_S)
        except subprocess.TimeoutExpired:
            _taskkill(proc.pid)
            proc.kill()
            proc.wait()
            return False
        return killed
    with contextlib.suppress(ProcessLookupError):
        os.killpg(proc.pid, signal.SIGKILL)
    proc.kill()
    try:
        proc.communicate(timeout=KILL_WAIT_S)
    except subprocess.TimeoutExpired:
        for pipe in (proc.stdin, proc.stdout, proc.stderr):
            if pipe is not None:
                with contextlib.suppress(OSError, ValueError):
                    pipe.close()
        proc.wait()
        return False
    return True


def run_cli(call: CliCall) -> ToolOutcome:
    env = dict(os.environ)
    if call.writer is not None:
        env["KNOWLEDGE_WRITER"] = call.writer
    argv = _cli_argv(find_cli(), list(call.argv))
    try:
        proc = subprocess.Popen(
            argv,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            env=env,
            creationflags=subprocess.CREATE_NEW_PROCESS_GROUP if os.name == "nt" else 0,
            start_new_session=os.name != "nt",
        )
    except (OSError, ValueError) as exc:
        return ToolOutcome(f"cannot run knowledge-remember: {exc}", is_error=True)
    try:
        # Bash parses proposal headings byte for byte. Text pipes add CR on Windows.
        out, err = proc.communicate(call.stdin.encode(), timeout=call.timeout)
        stdout = out.decode(errors="replace").replace("\r\n", "\n")
        stderr = err.decode(errors="replace").replace("\r\n", "\n")
    except subprocess.TimeoutExpired:
        clean = _kill_group(proc)
        detail = (
            ""
            if clean
            else "; a leftover child still holds its output, which is dropped"
        )
        return ToolOutcome(
            f"knowledge-remember timed out after {call.timeout} s{detail}",
            is_error=True,
        )
    except (ValueError, UnicodeError) as exc:
        _ = _kill_group(proc)
        return ToolOutcome(f"cannot talk to knowledge-remember: {exc}", is_error=True)
    if proc.returncode != 0:
        detail = stderr.strip() or stdout.strip() or "no output"
        return ToolOutcome(
            f"knowledge-remember exited {proc.returncode}: {detail}", is_error=True
        )
    return ToolOutcome(call.prefix + stdout, is_error=False, diagnostics=stderr)
