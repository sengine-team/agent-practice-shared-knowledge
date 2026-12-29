"""An exclusive lock between processes, held on an open file."""

from __future__ import annotations

import os
import sys
from typing import IO


def lock_exclusive(lock: IO[bytes]) -> None:
    """Block until this process holds the refresh lock.

    The lock file stays on disk so every writer locks the same file. POSIX locks
    the inode. Windows locks the first byte, which is the cross-process lock
    msvcrt provides.
    """
    if sys.platform == "win32":
        import msvcrt

        lock.seek(0, os.SEEK_END)
        if lock.tell() == 0:
            lock.write(b"\0")
            lock.flush()
        lock.seek(0)
        # LK_LOCK gives up after about 10 seconds. A refresh can hold the lock
        # longer, so keep asking until this process owns the byte.
        while True:
            try:
                msvcrt.locking(lock.fileno(), msvcrt.LK_LOCK, 1)
                return
            except OSError:
                lock.seek(0)
    import fcntl

    fcntl.flock(lock.fileno(), fcntl.LOCK_EX)


def unlock_exclusive(lock: IO[bytes]) -> None:
    if sys.platform == "win32":
        import msvcrt

        lock.seek(0)
        msvcrt.locking(lock.fileno(), msvcrt.LK_UNLCK, 1)
        return
    import fcntl

    fcntl.flock(lock.fileno(), fcntl.LOCK_UN)
