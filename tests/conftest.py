"""Shared helper for the tests that start the virtual board."""
import ctypes
import signal
import sys


def die_with_parent() -> None:
    """preexec_fn: end the virtual board when pytest itself is killed, instead of leaving it running."""
    if sys.platform == "linux":
        ctypes.CDLL(None).prctl(1, signal.SIGTERM)  # PR_SET_PDEATHSIG
