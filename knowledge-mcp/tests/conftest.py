from __future__ import annotations

import json
import stat
import sys
from dataclasses import dataclass
from typing import TYPE_CHECKING

import pytest

if TYPE_CHECKING:
    from pathlib import Path

FAKE_SOURCE = f"""#!{sys.executable}
import json, os, subprocess, sys, time
log = os.environ["FAKE_LOG"]
record = {{
    "argv": sys.argv[1:],
    "writer": os.environ.get("KNOWLEDGE_WRITER"),
    "stdin": sys.stdin.read(),
    "cwd": os.getcwd(),
    "pid": os.getpid(),
}}
if os.environ.get("FAKE_GRANDCHILD"):
    record["grandchild"] = subprocess.Popen(["sleep", "30"]).pid
if os.environ.get("FAKE_DETACHED"):
    record["detached"] = subprocess.Popen(["sleep", "60"], start_new_session=True).pid
with open(log, "w") as handle:
    json.dump(record, handle)
sleep = float(os.environ.get("FAKE_SLEEP", "0"))
if sleep:
    time.sleep(sleep)
code = int(os.environ.get("FAKE_EXIT", "0"))
if code:
    sys.stderr.write("refused: fake reason\\n")
elif os.environ.get("FAKE_BADBYTES"):
    sys.stdout.buffer.write(b"bad \\xff byte\\n")
else:
    sys.stdout.write("fake output\\n")
    sys.stderr.write(os.environ.get("FAKE_WARNING", ""))
sys.exit(code)
"""


@dataclass(frozen=True)
class FakeCli:
    log: Path

    def record(self) -> dict[str, object]:
        loaded: dict[str, object] = json.loads(self.log.read_text())
        return loaded


@pytest.fixture
def fake_cli(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> FakeCli:
    script = tmp_path / "knowledge-remember"
    script.write_text(FAKE_SOURCE)
    script.chmod(script.stat().st_mode | stat.S_IXUSR)
    log = tmp_path / "log.json"
    monkeypatch.setenv("KNOWLEDGE_REMEMBER", str(script))
    monkeypatch.setenv("FAKE_LOG", str(log))
    monkeypatch.delenv("FAKE_EXIT", raising=False)
    monkeypatch.delenv("FAKE_SLEEP", raising=False)
    monkeypatch.delenv("FAKE_GRANDCHILD", raising=False)
    monkeypatch.delenv("FAKE_BADBYTES", raising=False)
    monkeypatch.delenv("FAKE_WARNING", raising=False)
    monkeypatch.delenv("FAKE_DETACHED", raising=False)
    return FakeCli(log)
