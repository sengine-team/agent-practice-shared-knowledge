"""Background index refresh for the semantic service."""

from __future__ import annotations

import logging
import threading
import time
from dataclasses import dataclass
from typing import TYPE_CHECKING, final

from knowledge_semantic.contracts import SearchFocus
from knowledge_semantic.index import Index, SearchResponse, head_commit

DEFAULT_CHECK_INTERVAL = 10.0
DEFAULT_MAX_CONCURRENT_SEARCHES = 4

if TYPE_CHECKING:
    from collections.abc import Callable
    from pathlib import Path

    from knowledge_semantic.embedder import Embedder

log = logging.getLogger("knowledge_semantic")


@dataclass(frozen=True, slots=True)
class RefreshPolicy:
    """How often to recheck the checkout, and how many searches may run at once."""

    check_interval: float = DEFAULT_CHECK_INTERVAL
    clock: Callable[[], float] = time.monotonic
    max_concurrent_searches: int = DEFAULT_MAX_CONCURRENT_SEARCHES


@final
class Service:
    def __init__(
        self,
        repo: Path,
        index: Index,
        embedder: Embedder,
        policy: RefreshPolicy | None = None,
    ) -> None:
        settings = policy if policy is not None else RefreshPolicy()
        self.repo: Path = repo
        self.index: Index = index
        self.embedder: Embedder = embedder
        self.search_slots: threading.BoundedSemaphore = threading.BoundedSemaphore(
            settings.max_concurrent_searches
        )
        self._check_interval: float = settings.check_interval
        self._clock: Callable[[], float] = settings.clock
        self._last_check: float | None = None
        self._refresh_lock: threading.Lock = threading.Lock()
        self._refresh_state_lock: threading.Lock = threading.Lock()
        self._worker: threading.Thread | None = None

    def _refresh_locked(self) -> None:
        try:
            head = head_commit(self.repo)
            state = self.index.state()
            if head != state.commit or state.model != self.embedder.model_name:
                counts = self.index.refresh(self.repo, self.embedder)
                log.info("refreshed %s", counts)
        except Exception:
            log.exception("refresh failed; serving the current index")
        finally:
            with self._refresh_state_lock:
                self._last_check = self._clock()

    def refresh_now(self) -> None:
        """Check HEAD and model, refresh if either moved; waits for any refresh in progress."""
        with self._refresh_lock:
            self._refresh_locked()

    def ensure_fresh(self) -> None:
        """Start a background refresh check if the throttle interval has passed; never blocks.

        The caller keeps serving the current snapshot while the check or refresh runs.
        """
        with self._refresh_state_lock:
            now = self._clock()
            last = self._last_check
            if last is not None and now - last <= self._check_interval:
                return
            if self._worker is not None and self._worker.is_alive():
                return
            self._last_check = now
            self._worker = threading.Thread(
                target=self.refresh_now, name="refresh-on-demand", daemon=True
            )
            self._worker.start()

    def search(
        self, q: str, k: int, project: str | None, scope: str | None
    ) -> SearchResponse:
        return self.index.search(
            q, k, self.embedder, SearchFocus(project=project, scope=scope)
        )

    def index_health(self) -> tuple[str | None, int, str | None]:
        state = self.index.state()
        if state.commit is None:
            return None, 0, None
        return state.commit, state.facts, state.model
