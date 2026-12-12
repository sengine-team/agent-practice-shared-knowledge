"""Deterministic test doubles and repo helpers."""

from __future__ import annotations

import hashlib
import re
import subprocess
import time
from typing import TYPE_CHECKING, TypeIs, final

import numpy as np

if TYPE_CHECKING:
    from collections.abc import Callable, Sequence
    from pathlib import Path

    from numpy.typing import NDArray

DIM = 64


@final
class FakeEmbedder:
    """Hashed bag of words, L2-normalized."""

    def __init__(self, model_name: str = "fake-model") -> None:
        self._model_name: str = model_name
        self.texts_embedded: list[str] = []
        self.batch_sizes: list[int] = []
        self.fail_on_call: int | None = None
        self.on_embed: Callable[[], None] | None = None

    @property
    def model_name(self) -> str:
        return self._model_name

    def embed(self, texts: Sequence[str]) -> NDArray[np.float32]:
        if (
            self.fail_on_call is not None
            and len(self.batch_sizes) + 1 == self.fail_on_call
        ):
            msg = "simulated kill"
            raise RuntimeError(msg)
        self.batch_sizes.append(len(texts))
        self.texts_embedded.extend(texts)
        if self.on_embed is not None:
            self.on_embed()
        out = np.zeros((len(texts), DIM), dtype=np.float32)
        for row, text in enumerate(texts):
            for word in text.lower().split():
                digest = hashlib.md5(word.encode(), usedforsecurity=False).digest()
                out[row, digest[0] % DIM] += 1.0
        norms = np.linalg.norm(out, axis=1, keepdims=True)
        return (out / np.where(norms == 0, 1.0, norms)).astype(np.float32)


@final
class RankedEmbedder:
    """Vectors you control: a text holding the token `rN` sits at angle N/100 radians.

    The query (text "query") embeds to angle 0, so a fact's score is cos(N/100) and a
    smaller N ranks higher. A fact text with no `rN` token gets angle 1.5, ranking last.
    """

    _TOKEN = re.compile(r"\br(\d+)\b")

    def __init__(self, model_name: str = "ranked-model") -> None:
        self._model_name: str = model_name
        self.texts_embedded: list[str] = []

    @property
    def model_name(self) -> str:
        return self._model_name

    def embed(self, texts: Sequence[str]) -> NDArray[np.float32]:
        self.texts_embedded.extend(texts)
        out = np.zeros((len(texts), 2), dtype=np.float32)
        for row, text in enumerate(texts):
            match = self._TOKEN.search(text.lower())
            if match:
                angle = int(match.group(1)) / 100
            else:
                angle = 0.0 if text == "query" else 1.5
            out[row] = (np.cos(angle), np.sin(angle))
        return out


def wait_until(predicate: Callable[[], bool], timeout: float = 10.0) -> None:
    """Poll until predicate is true; fail the test after timeout seconds."""
    deadline = time.monotonic() + timeout
    while not predicate():
        if time.monotonic() > deadline:
            msg = "condition not met in time"
            raise AssertionError(msg)
        time.sleep(0.02)


def is_obj_dict(value: object) -> TypeIs[dict[str, object]]:
    return isinstance(value, dict)


def is_obj_list(value: object) -> TypeIs[list[object]]:
    return isinstance(value, list)


def git(repo: Path, *args: str) -> str:
    result = subprocess.run(
        [
            "git",
            "-C",
            str(repo),
            "-c",
            "user.name=t",
            "-c",
            "user.email=t@example.com",
            *args,
        ],
        check=True,
        capture_output=True,
        text=True,
    )
    return result.stdout.strip()


def write_fact(
    repo: Path,
    slug: str,
    line: str,
    project: str | None = None,
    scope: str | None = None,
) -> None:
    facts = repo / "knowledge" / "facts"
    facts.mkdir(parents=True, exist_ok=True)
    tag = f"project: {project}\n" if project is not None else ""
    scope_tag = f"scope: {scope}\n" if scope is not None else ""
    (facts / f"{slug}.md").write_text(
        f"---\nkind: fact\nwriter: agent:test\n{tag}{scope_tag}---\n{line}\nmore detail\n",
        newline="\n",
    )


def commit_all(repo: Path, message: str = "c") -> str:
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", message)
    return git(repo, "rev-parse", "HEAD")


def make_repo(root: Path) -> Path:
    repo = root / "repo"
    repo.mkdir()
    git(repo, "init", "-q")
    write_fact(repo, "gpu-vram", "The GPU has 16 GB of VRAM.")
    write_fact(repo, "printer-ip", "The printer lives at a fixed address.")
    write_fact(repo, "backup-schedule", "Backups run nightly.")
    commit_all(repo)
    return repo
