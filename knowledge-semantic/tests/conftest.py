from __future__ import annotations

from typing import TYPE_CHECKING

import pytest

from tests.fakes import make_repo

if TYPE_CHECKING:
    from pathlib import Path


@pytest.fixture
def repo(tmp_path: Path) -> Path:
    return make_repo(tmp_path)
