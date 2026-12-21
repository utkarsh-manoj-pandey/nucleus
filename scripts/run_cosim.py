#!/usr/bin/env python3
"""Compatibility entry point: differential co-simulation now runs in lockstep.

Kept so existing commands (`make cosim`, older docs) keep working. It forwards to
scripts/run_regression.py, which builds the Verilator SoC model and replays every
directed test, demo and fuzz program against the Manuscript golden ISS in lockstep
(see scripts/lockstep_cosim.py for why lockstep is required).
"""

from __future__ import annotations

import argparse
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--manuscript-dir", type=Path, default=None)
    ap.add_argument("--seeds", type=int, default=5, help="number of fuzz seeds")
    ap.add_argument("--count", type=int, default=1500, help="instructions per fuzz program")
    args = ap.parse_args()
    cmd = [sys.executable, str(ROOT / "scripts" / "run_regression.py"),
           "--fuzz-seeds", str(args.seeds), "--fuzz-count", str(args.count)]
    if args.manuscript_dir is not None:
        cmd += ["--manuscript-dir", str(args.manuscript_dir)]
    return subprocess.run(cmd, cwd=ROOT).returncode


if __name__ == "__main__":
    raise SystemExit(main())
