#!/usr/bin/env python3
"""Synchronize ISA hardware/software contract headers and reference Boot ROM images from Manuscript."""

from __future__ import annotations

import argparse
import json
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


NUCLEUS_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_MANUSCRIPT_DIR = NUCLEUS_ROOT.parent / "manuscript"
REGISTER_REFERENCE = NUCLEUS_ROOT / "docs" / "REGISTER_REFERENCE.md"
GEN_BEGIN = "<!-- BEGIN GENERATED: make sync, from manuscript/spec/ms32_isa.json. Do not edit by hand. -->"
GEN_END = "<!-- END GENERATED -->"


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


# What Nucleus puts where the ISA leaves the value to the implementation
IMPLEMENTATION_VALUES = {
    "ext_mask": "`0x0000003F` (`0x0000007F` with `ENABLE_FPU=1`)",
    "impl_id": "`0x4E550100`",
    "hart_id": "board ID (`board_id_i`)",
    "psw": "`0x00000011` (`0x00000015` with `ENABLE_FPU=1`)",
}
CSR_GROUPS = (
    ("Identification", 0x000, 0x00F),
    ("Status, traps and stack pointers", 0x010, 0x02F),
    ("Interrupts", 0x030, 0x04F),
    ("Counters and timer", 0x050, 0x07F),
    ("Memory protection unit", 0x080, 0x09F),
    ("DSP accumulator and FPU status", 0x0A0, 0x0FF),
    ("Triggers and debug", 0x7A0, 0x7FF),
)
FIELD_TITLES = {"psw": "psw` and `epsw", "mpu_base_bits": "mpu_base0..7", "mpu_limit_bits": "mpu_limit0..7"}
EXCEPTION_VALUES = {                    # code: (EPC, ETVAL)
    0: ("The unaligned PC (only `eret` can lead to one)", "The unaligned PC"),
    1: ("Address of the failed fetch", "Address of the failed fetch"),
    2: ("The illegal instruction", "Instruction word"),
    3: ("The `break`, or the instruction that hit the trigger", "`break` imm16, or the trigger address"),
    4: ("The load", "Misaligned address"),
    5: ("The load", "Address"),
    6: ("The store", "Misaligned address"),
    7: ("The store", "Address"),
    8: ("The `syscall`", "`syscall` imm16"),
    9: ("The privileged instruction", "Instruction word"),
    10: ("The instruction whose fetch or access was denied", "Address (`mpu_cfg` has the kind and region)"),
    11: ("The instruction whose access timed out", "Address"),
}


def render_register_chapters(spec: dict) -> str:
    """Chapters 2 and 3 of docs/REGISTER_REFERENCE.md: exceptions, CSRs and CSR fields."""
    def cell(text: str) -> str:
        return text.replace("|", "\\|")

    out = ["## 2. Synchronous exceptions (`ecause[31] = 0`)", "",
           "| Code | Name | Raised by | `epc` | `etval` |", "| ---: | :--- | :--- | :--- | :--- |"]
    for exc in spec["exceptions"]:
        epc, etval = EXCEPTION_VALUES[exc["code"]]
        out.append(f"| {exc['code']} | `{exc['name']}` | {cell(exc['description'])} | {epc} | {etval} |")

    reset = {r["csr"]: f"`{r['value']}`" for r in spec["reset_state"]}
    reset.update(IMPLEMENTATION_VALUES)
    csrs = sorted(spec["csrs"], key=lambda c: int(c["addr"], 16))
    out += ["", f"## 3. Control and status registers ({len(csrs)})", "",
            "Privilege `K` registers trap with `EXC_PRIV_VIOLATION` when User code touches them."]
    listed = 0
    for number, (title, first, last) in enumerate(CSR_GROUPS, 1):
        group = [c for c in csrs if first <= int(c["addr"], 16) <= last]
        listed += len(group)
        out += ["", f"### 3.{number} {title}", "",
                "| Address | Name | Privilege | Access | Reset | Meaning |", "| :--- | :--- | :---: | :---: | :--- | :--- |"]
        for c in group:
            out.append(f"| `{c['addr']}` | `{c['name']}` | {c['privilege']} | {c['access']} | {reset[c['name']]} | "
                       f"{cell(c['description'])} |")
    if listed != len(csrs):
        raise ValueError("a CSR of the specification is outside every group in CSR_GROUPS")

    out += ["", f"### 3.{len(CSR_GROUPS) + 1} Fields", "",
            "Reserved fields (`WPRI`) read as zero and ignore writes (MS32 clause C-03). Write zero to them."]
    for name, fields in spec["csr_fields"].items():
        out += ["", f"**`{FIELD_TITLES.get(name, name)}`**", "",
                "| Bits | Field | Access | Reset | Meaning |", "| :--- | :--- | :---: | :--- | :--- |"]
        for f in fields:
            out.append(f"| `[{f['bits']}]` | {f['name']} | {f['rw']} | {f['reset']} | {cell(f['description'])} |")
    return "\n".join(out)


def sync_register_reference(manuscript_dir: Path) -> None:
    spec = json.loads((manuscript_dir / "spec" / "ms32_isa.json").read_text(encoding="utf-8"))
    text = REGISTER_REFERENCE.read_text(encoding="utf-8")
    head, rest = text.split(GEN_BEGIN)
    tail = rest.split(GEN_END)[1]
    REGISTER_REFERENCE.write_text(f"{head}{GEN_BEGIN}\n\n{render_register_chapters(spec)}\n\n{GEN_END}{tail}",
                                  encoding="utf-8")
    print(f"Synced register tables -> {REGISTER_REFERENCE}")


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
    sync_register_reference(args.manuscript_dir)
    if args.with_firmware:
        build_firmware_images(args.manuscript_dir)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
