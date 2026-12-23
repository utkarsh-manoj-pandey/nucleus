"""Live RTL verification, run when the EDA tools are installed (skipped otherwise).

* Lockstep co-simulation of the Verilator SoC model against the Manuscript golden ISS
  (directed ISA/privilege tests, reference demos and constrained-random programs).
* SymbiYosys formal proofs of the decoder contract and the CLIC/interconnect harness.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

NUCLEUS_ROOT = Path(__file__).resolve().parent.parent
MANUSCRIPT_DIR = Path(os.environ.get("MANUSCRIPT_DIR", NUCLEUS_ROOT.parent / "manuscript"))


def test_rtl_lockstep_regression_when_verilator_installed() -> None:
    if shutil.which("verilator") is None:
        pytest.skip("verilator is not installed in PATH")
    if not (MANUSCRIPT_DIR / "manuscript" / "simulator.py").is_file():
        pytest.skip(f"Manuscript checkout not found at {MANUSCRIPT_DIR}")
    subprocess.run(
        [sys.executable, str(NUCLEUS_ROOT / "scripts" / "run_regression.py"),
         "--manuscript-dir", str(MANUSCRIPT_DIR), "--fuzz-seeds", "8"],
        cwd=NUCLEUS_ROOT,
        check=True,
    )


@pytest.mark.parametrize("deck", ["nucleus_decoder", "nucleus_clic", "nucleus_interconnect"])
@pytest.mark.parametrize("task", ["bmc", "prove"])
def test_formal_when_sby_installed(deck: str, task: str) -> None:
    if shutil.which("sby") is None:
        pytest.skip("SymbiYosys (sby) is not installed in PATH")
    work = NUCLEUS_ROOT / "build" / "formal" / f"pytest_{deck}_{task}"
    work.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(["sby", "-f", "-d", str(work), str(NUCLEUS_ROOT / "formal" / f"{deck}.sby"), task],
                   cwd=NUCLEUS_ROOT, check=True)
