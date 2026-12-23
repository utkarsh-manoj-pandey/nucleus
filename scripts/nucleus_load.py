#!/usr/bin/env python3
"""Load and run a program on a Nucleus board over the USB-UART: no flash writes needed.

    python3 scripts/nucleus_load.py /dev/ttyUSB1 app.s          # assemble for TCM, load, run
    python3 scripts/nucleus_load.py /dev/ttyUSB1 app.ms32x      # send a prebuilt MS32X image
    python3 scripts/nucleus_load.py /dev/ttyUSB1 app.s --no-console

How it works (Stage-0 Boot ROM v3.0 serial boot):
  1. This script resets the board over the debug link. If the debug port is locked (or the
     bitstream has none), press S1 (reset) on the Dock instead.
  2. It sends sync bytes (0xA5) continuously. The ROM sees bytes waiting in its UART FIFO
     after the banner and enters SERIAL BOOT (holding S2 during reset forces it as well, and
     a board without a valid flash image always ends up there).
  3. On "SERIAL BOOT ready" the script sends the MS32X container (24-byte header + payload).
  4. The ROM checks the header bounds, streams the payload into TCM, verifies CRC-32 and
     answers "OK <crc>" (then jumps) or "ERR 01" (bad header) / "ERR 02" (CRC mismatch) /
     "ERR 03" (secure boot is on and the signature or security version was rejected).
  5. The script then acts as a serial console until Ctrl-C.

A ROM with a key in its key slot accepts only images signed by scripts/nucleus_sign.py. The same
signed file also loads on a board without a key: the signature is then left out.

On the Tang Primer 25K Dock the BL616 bridge exposes two ports; the UART is usually the second
one (e.g. /dev/ttyUSB1). The virtual board (`make vboard`) works the same way. pyserial is used
if installed; Linux and macOS do not need it.
"""

from __future__ import annotations

import argparse
import os
import struct
import subprocess
import sys
import tempfile
import time
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from nucleus_serial import drain, open_port  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_MANUSCRIPT = Path(os.environ.get("MANUSCRIPT_DIR", ROOT.parent / "manuscript"))
TCM_BASE = 0x1000_0000
SYNC = b"\xA5"


def build_image(src: Path, manuscript_dir: Path) -> bytes:
    """Return an MS32X container for src (.ms32x as-is, .s/.asm assembled at TCM_BASE)."""
    if src.suffix == ".ms32x":
        return src.read_bytes()
    if src.suffix not in (".s", ".asm"):
        raise SystemExit(f"unsupported input {src} (expected .s, .asm or .ms32x)")
    with tempfile.TemporaryDirectory() as tmp:
        stem = Path(tmp) / src.stem
        env = dict(os.environ, PYTHONPATH=str(manuscript_dir))
        out = Path(f"{stem}.ms32x")      # with one --format, -o is the exact output file
        subprocess.run([sys.executable, "-m", "manuscript", "asm", str(src), "-o", str(out),
                        "--base", hex(TCM_BASE), "--format", "ms32x"], env=env, check=True)
        return out.read_bytes()


def describe(image: bytes) -> str:
    magic, ver, entry, load, size, crc = struct.unpack_from("<4sIIIII", image)
    if magic != b"MS32":
        raise SystemExit("not an MS32X image (bad magic)")
    payload = image[24:24 + size]
    if zlib.crc32(payload) & 0xFFFFFFFF != crc:
        raise SystemExit("MS32X image is corrupt: CRC-32 does not match its header")
    return f"MS32X v{ver}: load=0x{load:08X} entry=0x{entry:08X} size={size} B crc=0x{crc:08X}"


def is_signed(image: bytes) -> bool:
    size = struct.unpack_from("<I", image, 16)[0]
    return image[24 + (size + 3 & ~3):][:4] == b"MSIG"


def auto_reset(port) -> tuple[bool, bytes]:
    """Reset the board through the debug module, then hand the line back to the boot ROM.
    Returns whether that worked and the console output received meanwhile."""
    from nucleus_dbg import DETACH, RESET, DebugError, Target
    console = bytearray()
    target = Target(port, console.extend, timeout=0.5)
    try:
        target.attach()
        target.command(RESET, 0, check=False)
        target.command(DETACH, check=False)
        done = True
    except DebugError:
        done = False
    return done, bytes(console) + target.rx


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("port", help="serial port of the board UART (e.g. /dev/ttyUSB1, COM5)")
    ap.add_argument("program", type=Path, help=".s/.asm source or .ms32x image")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--timeout", type=float, default=30.0, help="seconds to wait for the ROM")
    ap.add_argument("--no-auto-reset", action="store_true", help="wait for a manual reset (button S1)")
    ap.add_argument("--no-console", action="store_true", help="exit after the ROM accepts the image")
    ap.add_argument("--manuscript-dir", type=Path, default=DEFAULT_MANUSCRIPT)
    args = ap.parse_args()

    image = build_image(args.program, args.manuscript_dir)
    print(f"[load] {describe(image)}")

    port = open_port(args.port, args.baud)
    try:
        done, seen = (False, b"") if args.no_auto_reset else auto_reset(port)
        sys.stdout.write(seen.decode("latin-1"))
        if not done:
            print("[load] waiting for the Boot ROM: press S1 (reset) on the Dock now ...")
        deadline = time.monotonic() + args.timeout
        while b"SERIAL BOOT ready" not in seen:
            if time.monotonic() > deadline:
                print("\n[load] timeout: no 'SERIAL BOOT ready' from the board", file=sys.stderr)
                return 1
            port.write(SYNC)
            chunk = port.read(0.01)
            sys.stdout.write(chunk.decode("latin-1"))
            sys.stdout.flush()
            seen = (seen + chunk)[-256:]
        if b"signed images only" not in seen:
            image = image[:24 + struct.unpack_from("<I", image, 16)[0]]
        elif not is_signed(image):
            print("\n[load] this board accepts signed images only: use scripts/nucleus_sign.py sign", file=sys.stderr)
            return 1
        drain(port)
        t0 = time.monotonic()
        port.write(image)
        reply = b""
        deadline = time.monotonic() + 10 + len(image) * 12 / args.baud
        while b"\n" not in reply and time.monotonic() < deadline:
            reply += port.read(0.1)
        line, _, rest = reply.partition(b"\n")
        text = line.decode("latin-1").strip()
        if not text.startswith("OK"):
            print(f"[load] board rejected the image: {text or 'no reply'}", file=sys.stderr)
            return 1
        rate = len(image) / max(time.monotonic() - t0, 1e-6) / 1024
        print(f"[load] {text}  ({len(image)} bytes, {rate:.1f} KiB/s) - running")
        sys.stdout.write(rest.decode("latin-1"))
        sys.stdout.flush()
        if args.no_console:
            return 0
        print("[load] console attached (Ctrl-C to exit)")
        try:
            while True:
                sys.stdout.write(port.read(0.2).decode("latin-1"))
                sys.stdout.flush()
        except KeyboardInterrupt:
            print()
    finally:
        port.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
