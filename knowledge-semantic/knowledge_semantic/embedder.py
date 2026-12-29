"""Embedding backends."""

from __future__ import annotations

import threading
from typing import TYPE_CHECKING, Protocol, final

import numpy as np

if TYPE_CHECKING:
    from collections.abc import Callable, Sequence

    from numpy.typing import NDArray

MAX_SEQ_LENGTH = 512
BATCH_SIZE = 16


class Embedder(Protocol):
    @property
    def model_name(self) -> str: ...

    def embed(self, texts: Sequence[str]) -> NDArray[np.float32]:
        """Return L2-normalized vectors, shape (len(texts), dim)."""
        ...


class _Encoder(Protocol):
    """The one SentenceTransformer method used here; its own signature is not fully typed."""

    @property
    def encode(self) -> Callable[..., object]: ...


@final
class BgeM3Embedder:
    """sentence-transformers wrapper, loaded on first use, CPU only."""

    def __init__(self, model: str) -> None:
        self._model_name: str = model
        self._model: _Encoder | None = None
        self._lock: threading.Lock = threading.Lock()

    @property
    def model_name(self) -> str:
        return self._model_name

    def _load(self) -> _Encoder:
        if self._model is None:
            from sentence_transformers import SentenceTransformer

            model = SentenceTransformer(
                self._model_name, device="cpu", local_files_only=True
            )
            model.max_seq_length = MAX_SEQ_LENGTH
            self._model = model
        return self._model

    def embed(self, texts: Sequence[str]) -> NDArray[np.float32]:
        with self._lock:
            model = self._load()
            vectors = model.encode(
                list(texts),
                batch_size=BATCH_SIZE,
                convert_to_numpy=True,
                normalize_embeddings=True,
                show_progress_bar=False,
            )
        return np.asarray(vectors, dtype=np.float32)
