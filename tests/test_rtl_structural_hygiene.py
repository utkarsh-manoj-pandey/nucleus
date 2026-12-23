"""Static SystemVerilog hygiene, hierarchy completeness, C HAL compile check, and FPGA constraint tests."""

from __future__ import annotations

import re
import shutil
import subprocess
import sys
from pathlib import Path
import pytest


NUCLEUS_ROOT = Path(__file__).resolve().parent.parent


def _sv_files() -> list[Path]:
    dirs = [
        NUCLEUS_ROOT / "rtl",
        NUCLEUS_ROOT / "fpga",
        NUCLEUS_ROOT / "tb",
        NUCLEUS_ROOT / "formal",
    ]
    files: list[Path] = []
    for d in dirs:
        files.extend(sorted(d.rglob("*.sv")))
    return files


def _strip_sv_comments(text: str) -> str:
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.DOTALL)
    text = re.sub(r"//.*", "", text)
    return text


def test_all_rtl_modules_exist_and_balance_blocks() -> None:
    files = _sv_files()
    assert len(files) >= 30

    defined_modules: set[str] = set()
    for path in files:
        raw = path.read_text(encoding="utf-8")
        clean = _strip_sv_comments(raw)

        mods = re.findall(r"\bmodule\s+([a-zA-Z_][a-zA-Z0-9_]*)\b", clean)
        endmods = re.findall(r"\bendmodule\b", clean)
        assert len(mods) == len(endmods), f"Unbalanced module/endmodule in {path}"
        defined_modules.update(mods)

        gens = re.findall(r"\bgenerate\b", clean)
        endgens = re.findall(r"\bendgenerate\b", clean)
        assert len(gens) == len(endgens), f"Unbalanced generate/endgenerate in {path}"

        cases = re.findall(r"\bcase\s*\(", clean)
        endcases = re.findall(r"\bendcase\b", clean)
        assert len(cases) == len(endcases), f"Unbalanced case/endcase in {path}"

        assert not re.search(r"MMIO_[A-Z0-9_]+\s+_BASE", clean), f"Malformed MMIO identifier in {path}"

    expected = {
        "ms32_decoder_ref",
        "ms32_regfile",
        "ms32_alu_shift",
        "ms32_mul_dsp",
        "ms32_divider",
        "ms32_fpu",
        "ms32_mpu",
        "ms32_clic",
        "ms32_triggers",
        "ms32_core",
        "nucleus_boot_rom",
        "nucleus_tcm_ram",
        "nucleus_icache",
        "nucleus_wb_bridge",
        "nucleus_axi4lite_bridge",
        "nucleus_interconnect",
        "periph_uart",
        "periph_gpio",
        "periph_spi_xip",
        "periph_i2c",
        "periph_dma",
        "periph_wdt",
        "periph_timer_pwm",
        "periph_crc_trng",
        "periph_hil_link",
        "periph_sysctrl",
        "periph_sdram_ctrl",
        "nucleus_debug",
        "nucleus_soc_top",
        "rst_sync",
        "top_tang_primer_25k",
        "top_generic_wb",
        "top_generic_axi",
        "tb_nucleus_soc",
        "tb_dual_board_hil",
        "tb_periph_suite",
        "ms32_formal_top",
        "nucleus_clic_formal",
        "nucleus_interconnect_formal",
    }
    missing = expected - defined_modules
    assert not missing, f"Missing expected modules: {sorted(missing)}"


def test_all_58_csrs_implemented_across_core_rtl() -> None:
    pkg_text = _strip_sv_comments((NUCLEUS_ROOT / "rtl" / "include" / "ms32_isa_pkg.sv").read_text(encoding="utf-8"))
    csr_names = re.findall(r"localparam\s+logic\s+\[11:0\]\s+(CSR_[A-Z0-9_]+)\s*=", pkg_text)
    assert len(csr_names) == 58

    core_rtl = "\n".join(
        _strip_sv_comments((NUCLEUS_ROOT / "rtl" / "core" / name).read_text(encoding="utf-8"))
        for name in ("ms32_core.sv", "ms32_mpu.sv", "ms32_clic.sv", "ms32_triggers.sv")
    )
    unimplemented = [c for c in csr_names if c not in core_rtl]
    assert not unimplemented, f"CSRs missing from core RTL: {unimplemented}"


def test_tang_primer_25k_constraints_and_tcl_match_top_ports() -> None:
    top_txt = _strip_sv_comments((NUCLEUS_ROOT / "fpga" / "tang_primer_25k" / "top_tang_primer_25k.sv").read_text(encoding="utf-8"))
    cst_txt = _strip_sv_comments((NUCLEUS_ROOT / "fpga" / "tang_primer_25k" / "tang_primer_25k.cst").read_text(encoding="utf-8"))
    tcl_txt = (NUCLEUS_ROOT / "fpga" / "tang_primer_25k" / "build_gowin.tcl").read_text(encoding="utf-8")

    cst_ports = re.findall(r'IO_LOC\s+"([a-zA-Z_][a-zA-Z0-9_]*)(\[\d+\])?"', cst_txt)
    for port_name, _idx in cst_ports:
        assert re.search(rf"\b{re.escape(port_name)}\b", top_txt), f"CST port '{port_name}' missing from top_tang_primer_25k.sv"

    for rel in re.findall(r"add_file\s+(\S+)", tcl_txt):
        assert (NUCLEUS_ROOT / rel).is_file(), f"Missing file in build_gowin.tcl: {rel}"


def test_c99_hal_drivers_syntax_clean() -> None:
    cc = shutil.which("gcc") or shutil.which("clang")
    if cc is None:
        pytest.skip("Neither gcc nor clang is installed in PATH")

    drivers = sorted((NUCLEUS_ROOT / "sw" / "drivers").glob("*.c"))
    assert len(drivers) >= 6
    subprocess.run(
        [
            cc,
            "-std=c99",
            "-Wall",
            "-Wextra",
            "-Werror",
            f"-I{NUCLEUS_ROOT / 'sw' / 'include'}",
            f"-I{NUCLEUS_ROOT / 'sw' / 'bsp'}",
            f"-I{NUCLEUS_ROOT / 'sw' / 'drivers'}",
            "-fsyntax-only",
            *[str(p) for p in drivers],
        ],
        check=True,
    )


def test_repo_governance_docs_and_push_script() -> None:
    assert "Solderpad Hardware License" in (NUCLEUS_ROOT / "LICENSE").read_text(encoding="utf-8")
    assert "SHL-2.1" in (NUCLEUS_ROOT / "NOTICE").read_text(encoding="utf-8")
    gitignore = (NUCLEUS_ROOT / ".gitignore").read_text(encoding="utf-8")
    for pat in ("obj_dir/", "*.vvp", "*.fs", "impl/", "*.vcd", "__pycache__/", "*.elf", "*.mi"):
        assert pat in gitignore, f".gitignore missing '{pat}'"

    readme = (NUCLEUS_ROOT / "README.md").read_text(encoding="utf-8")
    assert "SHL-2.1" in readme and "Tang Primer 25K" in readme and "Manuscript" in readme
    assert "0xF000_5000" in readme and "0xF000_6000" in readme and "0xF000_7000" in readme

    progress = (NUCLEUS_ROOT / "PROGRESS.md").read_text(encoding="utf-8")
    assert "Remaining" in progress and "Plasma" in progress

    for doc in (
        "docs/ARCHITECTURE_TRM.md",
        "docs/REGISTER_REFERENCE.md",
        "docs/FPGA_BRINGUP_AND_HIL_GUIDE.md",
        "docs/VERIFICATION_AND_SIGNOFF.md",
        ".github/workflows/ci.yml",
        "sw/bsp/nucleus_mmap.h",
        "sw/bsp/crt0.s",
        "sw/bsp/trap_vector.s",
    ):
        assert (NUCLEUS_ROOT / doc).is_file(), f"Missing industrial deliverable: {doc}"

    push_script = NUCLEUS_ROOT / "push_to_github.py"
    assert push_script.is_file()
    res = subprocess.run(
        [sys.executable, str(push_script), "--skip-tests", "--dry-run"],
        cwd=NUCLEUS_ROOT,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "Dry run complete" in res.stdout
