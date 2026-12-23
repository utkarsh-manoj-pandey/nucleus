"""Minimal serial-port access for the Nucleus host tools.

Uses pyserial when it is installed. Without it, any POSIX tty (a USB-UART, or the
pseudo-terminal of the virtual board) is driven through termios, so the tools have no
third-party dependency on Linux and macOS.
"""

from __future__ import annotations

import os
import select
import time


class _PosixPort:
    def __init__(self, path: str, baud: int) -> None:
        import termios
        import tty

        self._termios = termios
        self.fd = os.open(path, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
        tty.setraw(self.fd)
        attr = termios.tcgetattr(self.fd)
        speed = getattr(termios, f"B{baud}", None)
        if speed is None:
            raise SystemExit(f"baud rate {baud} needs pyserial (pip install pyserial)")
        attr[2] = (attr[2] | termios.CLOCAL | termios.CREAD) & ~getattr(termios, "CRTSCTS", 0)
        attr[4] = attr[5] = speed
        termios.tcsetattr(self.fd, termios.TCSANOW, attr)

    def read(self, timeout: float) -> bytes:
        if not select.select([self.fd], [], [], max(timeout, 0))[0]:
            return b""
        try:
            return os.read(self.fd, 4096)
        except BlockingIOError:
            return b""

    def write(self, data: bytes) -> None:
        view = memoryview(data)
        while view:
            select.select([], [self.fd], [], 1.0)
            try:
                view = view[os.write(self.fd, view):]
            except BlockingIOError:
                time.sleep(0.001)

    def close(self) -> None:
        os.close(self.fd)


class _PySerialPort:
    def __init__(self, path: str, baud: int) -> None:
        import serial  # type: ignore[import-not-found]

        self.ser = serial.Serial(path, baud, timeout=0)

    def read(self, timeout: float) -> bytes:
        self.ser.timeout = max(timeout, 0)
        first = self.ser.read(1)
        return first + self.ser.read(self.ser.in_waiting) if first else b""

    def write(self, data: bytes) -> None:
        self.ser.write(data)
        self.ser.flush()

    def close(self) -> None:
        self.ser.close()


def open_port(path: str, baud: int = 115_200):
    """Return an object with read(timeout) -> bytes, write(bytes) and close()."""
    try:
        import serial  # type: ignore[import-not-found]  # noqa: F401
    except ImportError:
        if os.name != "posix":
            raise SystemExit("error: pyserial is required on this system: pip install pyserial") from None
        return _PosixPort(path, baud)
    return _PySerialPort(path, baud)


def drain(port, quiet: float = 0.05) -> bytes:
    """Read until the line has been silent for `quiet` seconds."""
    data = b""
    while chunk := port.read(quiet):
        data += chunk
    return data
