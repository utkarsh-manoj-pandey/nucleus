#!/usr/bin/env python3
"""Differential RTL Co-Simulation Runner: Manuscript Golden ISS vs Nucleus RTL."""

from __future__ import annotations

import argparse
import shutil
import subprocess
import sys
from pathlib import Path


NUCLEUS_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_MANUSCRIPT_DIR = Path("/home/utkarsh/manuscript")


def _find_sim_backend() -> str | None:
    if shutil.which("verilator"):
        return "verilator"
    if shutil.which("iverilog") and shutil.which("vvp"):
        return "iverilog"
    return None


def main() -> int:
    parser = argparse.ArgumentParser(description="Run differential cosim across directed demos & CRTG fuzzer seeds")
    parser.add_argument("--manuscript-dir", type=Path, default=DEFAULT_MANUSCRIPT_DIR)
    parser.add_argument("--seeds", type=int, default=5, help="Number of CRTG fuzzer seeds to run")
    parser.add_argument("--count", type=int, default=300, help="Instructions per CRTG seed")
    args = parser.parse_args()

    backend = _find_sim_backend()
    if backend is None:
        print(
            "error: Neither 'verilator' nor 'iverilog'+'vvp' found in PATH.\n"
            "Install Verilator or Icarus Verilog (e.g. `sudo pacman -S verilator` or `iverilog`) to run RTL cosim.",
            file=sys.stderr,
        )
        return 2

    cosim_dir = NUCLEUS_ROOT / "build" / "cosim"
    cosim_dir.mkdir(parents=True, exist_ok=True)

    # Compile RTL simulation binary
    sv_files = [
        "rtl/include/ms32_isa_pkg.sv",
        "rtl/include/ms32_decoder_ref.sv",
        "rtl/core/ms32_regfile.sv",
        "rtl/core/ms32_alu_shift.sv",
        "rtl/core/ms32_mul_dsp.sv",
        "rtl/core/ms32_divider.sv",
        "rtl/core/ms32_fpu.sv",
        "rtl/core/ms32_mpu.sv",
        "rtl/core/ms32_clic.sv",
        "rtl/core/ms32_triggers.sv",
        "rtl/core/ms32_core.sv",
        "rtl/mem/nucleus_boot_rom.sv",
        "rtl/mem/nucleus_tcm_ram.sv",
        "rtl/bus/nucleus_wb_bridge.sv",
        "rtl/bus/nucleus_axi4lite_bridge.sv",
        "rtl/bus/nucleus_interconnect.sv",
        "rtl/periph/periph_uart.sv",
        "rtl/periph/periph_gpio.sv",
        "rtl/periph/periph_spi_xip.sv",
        "rtl/periph/periph_i2c.sv",
        "rtl/periph/periph_dma.sv",
        "rtl/periph/periph_wdt.sv",
        "rtl/periph/periph_timer_pwm.sv",
        "rtl/periph/periph_crc_trng.sv",
        "rtl/periph/periph_hil_link.sv",
        "rtl/periph/periph_sysctrl.sv",
        "rtl/periph/periph_sdram_ctrl.sv",
        "rtl/soc/nucleus_soc_top.sv",
        "tb/tb_nucleus_soc.sv",
    ]

    if backend == "verilator":
        sim_bin = NUCLEUS_ROOT / "build" / "cosim" / "obj_dir" / "Vtb_nucleus_soc"
        subprocess.run(
            [
                "verilator",
                "--cc",
                "--exe",
                "--build",
                "--timing",
                "-Wall",
                "-Wno-DECLFILENAME",
                "-Irtl/include",
                "--Mdir",
                str(cosim_dir / "obj_dir"),
                "--top-module",
                "tb_nucleus_soc",
                *sv_files,
                "sim/verilator/sim_main.cpp",
            ],
            cwd=NUCLEUS_ROOT,
            check=True,
        )
    else:
        sim_bin = cosim_dir / "nucleus_sim.vvp"
        subprocess.run(
            ["iverilog", "-g2012", "-Irtl/include", "-s", "tb_nucleus_soc", "-o", str(sim_bin), *sv_files],
            cwd=NUCLEUS_ROOT,
            check=True,
        )

    env = {"PYTHONPATH": str(args.manuscript_dir), "PATH": "/usr/bin:/bin:/usr/local/bin"}

    programs: list[tuple[str, Path]] = [
        ("hello_uart", args.manuscript_dir / "examples" / "hello_uart.s"),
        ("rtos_preempt_demo", args.manuscript_dir / "examples" / "rtos_preempt_demo.s"),
        ("dsp_fir_demo", args.manuscript_dir / "examples" / "dsp_fir_demo.s"),
        ("boot_rom_xip", args.manuscript_dir / "examples" / "boot_rom_xip.s"),
    ]
    for idx in range(args.seeds):
        seed = 2026 + idx
        fuzz_s = cosim_dir / f"fuzz_{seed}.s"
        subprocess.run(
            [sys.executable, "-m", "manuscript", "fuzz", "--seed", str(seed), "--count", str(args.count), "--no-fpu", "--out", str(fuzz_s)],
            env=env,
            check=True,
        )
        programs.append((f"fuzz_{seed}", fuzz_s))

    for name, src_path in programs:
        stem = cosim_dir / name
        subprocess.run(
            [sys.executable, "-m", "manuscript", "asm", str(src_path), "-o", str(stem), "--base", "0x0", "--format", "all"],
            env=env,
            check=True,
        )
        golden_log = cosim_dir / f"{name}_golden.jsonl"
        rtl_log = cosim_dir / f"{name}_rtl.jsonl"
        subprocess.run(
            [sys.executable, "-m", "manuscript", "sim", str(src_path), "--no-fpu", "--commit-log", str(golden_log)],
            env=env,
            check=True,
        )
        sim_cmd = (
            [str(sim_bin), f"+BOOT_HEX={stem}.word.hex", f"+COSIM_LOG={rtl_log}"]
            if backend == "verilator"
            else ["vvp", str(sim_bin), f"+BOOT_HEX={stem}.word.hex", f"+COSIM_LOG={rtl_log}"]
        )
        subprocess.run(sim_cmd, cwd=NUCLEUS_ROOT, check=True)
        subprocess.run(
            [sys.executable, "-m", "manuscript", "cosim", str(golden_log), str(rtl_log)],
            env=env,
            check=True,
        )
        print(f"[COSIM OK] {name}")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
