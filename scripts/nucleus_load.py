#!/usr/bin/env python3
"""Load and run a program on a Nucleus board over the USB-UART: no flash writes needed.

    python3 scripts/nucleus_load.py /dev/ttyUSB1 app.s          # assemble for TCM, load, run
    python3 scripts/nucleus_load.py /dev/ttyUSB1 app.ms32x      # send a prebuilt MS32X image
    python3 scripts/nucleus_load.py /dev/ttyUSB1 app.s --no-console

How it works (Stage-0 Boot ROM v2.0 serial boot):
  1. This script sends sync bytes (0xA5) continuously.
  2. Press S1 (reset) on the Dock. The ROM sees bytes waiting in its UART FIFO after the
     banner and enters SERIAL BOOT (holding S2 during reset forces it as well, and a board
     without a valid flash image always ends up there).
  3. On "SERIAL BOOT ready" the script sends the MS32X container (24-byte header + payload).
  4. The ROM checks the header bounds, streams the payload into TCM, verifies CRC-32 and
     answers "OK <crc>" (then jumps) or "ERR 01" (bad header) / "ERR 02" (CRC mismatch).
  5. The script then acts as a serial console until Ctrl-C.

Requires pyserial (`pip install pyserial`). On the Tang Primer 25K Dock the BL616 bridge
exposes two ports; the UART is usually the second one (e.g. /dev/ttyUSB1).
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


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("port", help="serial port of the board UART (e.g. /dev/ttyUSB1, COM5)")
    ap.add_argument("program", type=Path, help=".s/.asm source or .ms32x image")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--timeout", type=float, default=30.0, help="seconds to wait for the ROM")
    ap.add_argument("--no-console", action="store_true", help="exit after the ROM accepts the image")
    ap.add_argument("--manuscript-dir", type=Path, default=DEFAULT_MANUSCRIPT)
    args = ap.parse_args()

    try:
        import serial  # type: ignore[import-not-found]
    except ImportError:
        print("error: pyserial is required: pip install pyserial", file=sys.stderr)
        return 2

    image = build_image(args.program, args.manuscript_dir)
    print(f"[load] {describe(image)}")

    with serial.Serial(args.port, args.baud, timeout=0.01) as ser:
        print("[load] waiting for the Boot ROM: press S1 (reset) on the Dock now ...")
        seen = b""
        deadline = time.time() + args.timeout
        while b"SERIAL BOOT ready" not in seen:
            if time.time() > deadline:
                print("\n[load] timeout: no 'SERIAL BOOT ready' from the board", file=sys.stderr)
                return 1
            ser.write(SYNC)
            chunk = ser.read(256)
            if chunk:
                sys.stdout.write(chunk.decode("latin-1"))
                sys.stdout.flush()
                seen = (seen + chunk)[-256:]
        time.sleep(0.05)
        ser.reset_input_buffer()
        t0 = time.time()
        ser.write(image)
        ser.flush()
        reply = b""
        deadline = time.time() + 5 + len(image) * 12 / args.baud
        while b"\n" not in reply and time.time() < deadline:
            reply += ser.read(64)
        line = reply.split(b"\n", 1)[0].decode("latin-1").strip()
        rate = len(image) / max(time.time() - t0, 1e-6) / 1024
        if not line.startswith("OK"):
            print(f"[load] board rejected the image: {line or 'no reply'}", file=sys.stderr)
            return 1
        print(f"[load] {line}  ({len(image)} bytes, {rate:.1f} KiB/s) - running")
        sys.stdout.write(reply.split(b"\n", 1)[1].decode("latin-1") if b"\n" in reply else "")
        if args.no_console:
            return 0
        print("[load] console attached (Ctrl-C to exit)")
        try:
            while True:
                data = ser.read(256)
                if data:
                    sys.stdout.write(data.decode("latin-1"))
                    sys.stdout.flush()
        except KeyboardInterrupt:
            print()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
