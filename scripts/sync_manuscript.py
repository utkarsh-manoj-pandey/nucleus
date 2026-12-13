#!/usr/bin/env python3
"""Synchronize ISA hardware/software contract headers and reference Boot ROM images from Manuscript."""

from __future__ import annotations

import argparse
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


NUCLEUS_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_MANUSCRIPT_DIR = Path("/home/utkarsh/manuscript")


def _sanitize_sv_pkg(text: str) -> str:
    """Fix upstream Manuscript codegen whitespace bug in MMIO_*_BASE localparams."""
    return re.sub(r"\b(MMIO_[A-Z0-9_]+?)\s+(_BASE)\b", r"\1\2", text)


def sync_headers(manuscript_dir: Path) -> None:
    if not (manuscript_dir / "spec" / "ms32_isa.json").is_file():
        raise FileNotFoundError(f"Manuscript ISA repo not found at {manuscript_dir}")

    rtl_inc = NUCLEUS_ROOT / "rtl" / "include"
    sw_inc = NUCLEUS_ROOT / "sw" / "include"
    rtl_inc.mkdir(parents=True, exist_ok=True)
    sw_inc.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory() as tmp:
        tmp_dir = Path(tmp)
        env = {"PYTHONPATH": str(manuscript_dir), "PATH": "/usr/bin:/bin:/usr/local/bin"}
        subprocess.run(
            [sys.executable, "-m", "manuscript", "gen-headers", "--out", str(tmp_dir)],
            check=True,
            env=env,
        )

        pkg_txt = _sanitize_sv_pkg((tmp_dir / "ms32_isa_pkg.sv").read_text(encoding="utf-8"))
        (rtl_inc / "ms32_isa_pkg.sv").write_text(pkg_txt, encoding="utf-8")
        shutil.copy2(tmp_dir / "ms32_decoder_ref.sv", rtl_inc / "ms32_decoder_ref.sv")
        shutil.copy2(tmp_dir / "ms32_decoder_sva.svh", rtl_inc / "ms32_decoder_sva.svh")

        for cname in ("ms32_csr.h", "ms32_abi.h", "ms32_intrinsics.h", "nucleus_tang_primer_25k.ld"):
            shutil.copy2(tmp_dir / cname, sw_inc / cname)

    print(f"Synced SV headers -> {rtl_inc}")
    print(f"Synced C/LD headers -> {sw_inc}")


def build_firmware_images(manuscript_dir: Path) -> None:
    build_fw = NUCLEUS_ROOT / "build" / "fw"
    build_fw.mkdir(parents=True, exist_ok=True)
    env = {"PYTHONPATH": str(manuscript_dir), "PATH": "/usr/bin:/bin:/usr/local/bin"}

    bootrom_src = NUCLEUS_ROOT / "sw" / "bootrom" / "boot_rom_stage0.s"
    if bootrom_src.is_file():
        subprocess.run(
            [
                sys.executable,
                "-m",
                "manuscript",
                "asm",
                str(bootrom_src),
                "-o",
                str(build_fw / "bootrom"),
                "--base",
                "0x00000000",
                "--format",
                "all",
            ],
            check=True,
            env=env,
        )

    demos = [
        ("hello_uart", manuscript_dir / "examples" / "hello_uart.s"),
        ("rtos_preempt_demo", manuscript_dir / "examples" / "rtos_preempt_demo.s"),
        ("dsp_fir_demo", manuscript_dir / "examples" / "dsp_fir_demo.s"),
        ("boot_rom_xip", manuscript_dir / "examples" / "boot_rom_xip.s"),
        ("dual_board_hil_pingpong", manuscript_dir / "examples" / "dual_board_hil_pingpong.s"),
    ]
    for name, src_path in demos:
        if src_path.is_file():
            subprocess.run(
                [
                    sys.executable,
                    "-m",
                    "manuscript",
                    "asm",
                    str(src_path),
                    "-o",
                    str(build_fw / name),
                    "--base",
                    "0x00000000",
                    "--format",
                    "all",
                ],
                check=True,
                env=env,
            )

    rtos_dir = manuscript_dir / "examples" / "rtos_kernel_stack"
    if rtos_dir.is_dir():
        mods = [
            str(rtos_dir / "crt0.s"),
            str(rtos_dir / "uart_drv.s"),
            str(rtos_dir / "sched.s"),
            str(rtos_dir / "kernel_main.s"),
        ]
        subprocess.run(
            [
                sys.executable,
                "-m",
                "manuscript",
                "link",
                *mods,
                "-o",
                str(build_fw / "rtos_kernel_stack"),
                "--base",
                "0x00000000",
                "--ram-base",
                "0x10000000",
                "--format",
                "all",
            ],
            check=True,
            env=env,
        )

    print(f"Built reference MS32 firmware artifacts -> {build_fw}")


def main() -> int:
    parser = argparse.ArgumentParser(description="Sync Manuscript-32 contracts & build reference firmware")
    parser.add_argument("--manuscript-dir", type=Path, default=DEFAULT_MANUSCRIPT_DIR)
    parser.add_argument("--with-firmware", action="store_true", help="Assemble Boot ROM and demo images into build/fw")
    args = parser.parse_args()

    sync_headers(args.manuscript_dir)
    if args.with_firmware:
        build_firmware_images(args.manuscript_dir)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
