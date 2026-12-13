"""Optional live RTL simulation & formal verification tests when EDA tools exist."""

from __future__ import annotations

import shutil
import subprocess
import sys
from pathlib import Path
import pytest


NUCLEUS_ROOT = Path(__file__).resolve().parent.parent


def test_rtl_cosim_when_simulator_installed() -> None:
    has_verilator = shutil.which("verilator") is not None
    has_iverilog = shutil.which("iverilog") is not None and shutil.which("vvp") is not None
    if not (has_verilator or has_iverilog):
        pytest.skip("Neither verilator nor iverilog/vvp is installed in PATH")

    subprocess.run(
        [sys.executable, str(NUCLEUS_ROOT / "scripts" / "run_cosim.py"), "--seeds", "2", "--count", "200"],
        cwd=NUCLEUS_ROOT,
        check=True,
    )


def test_formal_decoder_and_mpu_when_sby_installed() -> None:
    if shutil.which("sby") is None:
        pytest.skip("SymbiYosys (sby) is not installed in PATH")

    subprocess.run(
        ["sby", "-f", str(NUCLEUS_ROOT / "formal" / "nucleus_decoder.sby")],
        cwd=NUCLEUS_ROOT,
        check=True,
    )
