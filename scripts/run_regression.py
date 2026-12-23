#!/usr/bin/env python3
"""Nucleus RTL regression: build the Verilator SoC model once, then run every program in
lockstep against the Manuscript golden ISS.

Programs:
  * directed ISA/privilege tests      sw/tests/isa/*.s
  * the SoC diagnostic                sw/tests/soc_isa_diag.s
  * Manuscript reference demos        <manuscript>/examples/*.s (single-file demos)
  * constrained-random fuzz programs  manuscript fuzz --seed N (--fuzz-seeds)
  * storms: random programs under interrupts, debug halts and bus wait states (--storm-seeds)
Hardware variants: --mul-fast, --axi (AXI4-Lite expansion port), --fpu (F extension),
--sdram (on-chip SDRAM controller with a timing-checking model of the memory chip)

Usage:
  python3 scripts/run_regression.py                    # directed + demos + 20 fuzz seeds
  python3 scripts/run_regression.py --fuzz-seeds 200 -j 12
  python3 scripts/run_regression.py --only trap_csr_priv
Exit status is non-zero if any program fails to build, times out, or mismatches.
"""

from __future__ import annotations

import argparse
import concurrent.futures as cf
import os
import shutil
import subprocess
import sys
import time
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
from fp_fuzz import fp_program  # noqa: E402
from lockstep_cosim import run_lockstep  # noqa: E402
DEFAULT_MANUSCRIPT = Path(os.environ.get("MANUSCRIPT_DIR", ROOT.parent / "manuscript"))
OUT = ROOT / "build" / "regress"

RTL_FILES = [
    "rtl/include/ms32_isa_pkg.sv", "rtl/include/ms32_decoder_ref.sv",
    "rtl/core/ms32_regfile.sv", "rtl/core/ms32_alu_shift.sv", "rtl/core/ms32_mul_dsp.sv",
    "rtl/core/ms32_divider.sv", "rtl/core/ms32_fpu.sv", "rtl/core/ms32_mpu.sv",
    "rtl/core/ms32_clic.sv", "rtl/core/ms32_triggers.sv", "rtl/core/ms32_core.sv",
    "rtl/mem/nucleus_boot_rom.sv", "rtl/mem/nucleus_tcm_ram.sv", "rtl/mem/nucleus_icache.sv",
    "rtl/bus/nucleus_wb_bridge.sv", "rtl/bus/nucleus_axi4lite_bridge.sv", "rtl/bus/nucleus_interconnect.sv",
    "rtl/periph/periph_uart.sv", "rtl/periph/periph_gpio.sv", "rtl/periph/periph_spi_xip.sv",
    "rtl/periph/periph_i2c.sv", "rtl/periph/periph_dma.sv", "rtl/periph/periph_wdt.sv",
    "rtl/periph/periph_timer_pwm.sv", "rtl/periph/periph_crc_trng.sv", "rtl/periph/periph_hil_link.sv",
    "rtl/periph/periph_sysctrl.sv", "rtl/periph/periph_sdram_ctrl.sv", "rtl/debug/nucleus_debug.sv", "rtl/soc/nucleus_soc_top.sv",
    "tb/sdram_model.sv", "tb/tb_nucleus_soc.sv",
]

# Demos that need a second board or real peripherals are run elsewhere (sim_hil, FPGA).
SKIP_DEMOS = {"dual_board_hil_pingpong"}


def build_model(jobs: int, mul_fast: bool = False, axi: bool = False, fpu: bool = False,
                sdram: bool = False) -> Path:
    # Verilator's makefiles contain the path of its installation, so each installation gets its own folder
    tool = zlib.crc32(os.path.realpath(shutil.which("verilator") or "").encode())
    obj = OUT / f"model-{tool:08x}" / ("obj" + "_mulfast" * mul_fast + "_axi" * axi + "_sdram" * sdram + "_fpu" * fpu)
    obj.mkdir(parents=True, exist_ok=True)
    cmd = [
        "verilator", "--binary", "--timing", "-j", str(jobs), "-Wno-fatal", "-Wno-lint", "-Wno-style",
        "-Irtl/include", "--top-module", "tb_nucleus_soc", "--Mdir", str(obj), "-o", "Vtb",
        f"-GMUL_FAST={int(mul_fast)}", f"-GEXT_AXI={int(axi)}", f"-GENABLE_FPU={int(fpu)}",
        f"-GENABLE_SDRAM={int(sdram)}",
        *RTL_FILES,
    ]
    print("[build] verilator SoC model ...", flush=True)
    t0 = time.time()
    res = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True)
    if res.returncode != 0:
        sys.stderr.write(res.stdout + res.stderr)
        raise SystemExit("verilator build failed")
    print(f"[build] done in {time.time() - t0:.1f}s", flush=True)
    return obj / "Vtb"


def work_dir(model: Path, name: str) -> Path:
    return OUT / (model.parent.name.removeprefix("obj").strip("_") or "base") / name


def manuscript(args: list[str], mdir: Path) -> subprocess.CompletedProcess:
    env = dict(os.environ, PYTHONPATH=str(mdir))
    return subprocess.run([sys.executable, "-m", "manuscript", *args], env=env, capture_output=True, text=True)


def has_fpu(model: Path) -> bool:
    return model.parent.name.endswith("_fpu")


def write_random_program(src: Path, seed: int, count: int, model: Path, mdir: Path) -> bool:
    if has_fpu(model):
        src.write_text(fp_program(seed, count // 3))      # every step is several instructions
        return True
    return manuscript(["fuzz", "--seed", str(seed), "--count", str(count), "--no-fpu", "--out", str(src)],
                      mdir).returncode == 0


def run_one(name: str, src: Path | None, fuzz_seed: int | None, model: Path, mdir: Path,
            max_cycles: int, fuzz_count: int) -> tuple[str, bool, str]:
    work = work_dir(model, name)
    work.mkdir(parents=True, exist_ok=True)
    if fuzz_seed is not None:
        src = work / f"{name}.s"
        if not write_random_program(src, fuzz_seed, fuzz_count, model, mdir):
            # The generator self-checks on the golden ISS; a seed whose program does not
            # terminate there is a generator artefact, not an RTL result.
            return name, True, "SKIP (generator: program did not terminate on the golden ISS)"
    assert src is not None
    stem = work / name
    asm = manuscript(["asm", str(src), "-o", str(stem), "--base", "0x0", "--format", "all"], mdir)
    if asm.returncode != 0:
        return name, False, "ASSEMBLY FAILED\n" + asm.stderr[-2000:]
    trace = work / "rtl.jsonl"
    try:
        sim = subprocess.run([str(model), f"+BOOT_HEX={stem}.word.hex", f"+COSIM_LOG={trace}",
                              f"+MAX_CYCLES={max_cycles}"], capture_output=True, text=True, timeout=600)
    except subprocess.TimeoutExpired:
        return name, False, "SIMULATOR WALL-CLOCK TIMEOUT"
    (work / "sim.log").write_text(sim.stdout + sim.stderr)
    res = run_lockstep(Path(f"{stem}.bin"), trace, manuscript_dir=mdir, enable_fpu=has_fpu(model))
    if not res.ok:
        return name, False, res.message
    if sim.returncode != 0:
        tail = "\n".join((sim.stdout + sim.stderr).strip().splitlines()[-3:])
        return name, False, f"RTL run failed (exit {sim.returncode}) after matching trace:\n{tail}"
    return name, True, res.message


STORM_PROLOGUE = """
    la      r1, storm_irq
    csrw    vtbase, r1
    li      r1, 0x{seed:x}
    csrw    kscratch2, r1
    li      r1, 200
    csrw    timecmp, r1
    csrw    timecmph, zero
    li      r1, 1
    csrw    irq_en, r1
    csrsi   psw, 2              ; PSW.IE = 1
"""

# Re-arms the timer 40..103 cycles ahead (xorshift32), touching nothing the program can see
STORM_HANDLER = """
.balign 256
storm_irq:
    csrw    kscratch0, r1
    csrw    kscratch1, r2
    csrr    r1, kscratch2
    slli    r2, r1, 13
    xor     r1, r1, r2
    srli    r2, r1, 17
    xor     r1, r1, r2
    slli    r2, r1, 5
    xor     r1, r1, r2
    csrw    kscratch2, r1
    andi    r1, r1, 63
    addi    r1, r1, 40
    csrr    r2, time
    add     r1, r1, r2
    csrw    timecmp, r1
    csrr    r1, kscratch0
    csrr    r2, kscratch1
    eret
"""


def run_storm(seed: int, model: Path, mdir: Path, max_cycles: int, fuzz_count: int) -> tuple[str, bool, str]:
    """A random program while timer interrupts and debug halts strike at random moments. Odd
    seeds execute from the expansion bus (0x2000_0000) with random wait states."""
    slow = bool(seed & 1)
    name = f"storm_{seed}{'_slowmem' if slow else ''}"
    work = work_dir(model, name)
    work.mkdir(parents=True, exist_ok=True)
    src = work / f"{name}.s"
    if not write_random_program(src, seed, fuzz_count, model, mdir):
        return name, True, "SKIP (generator: program did not terminate on the golden ISS)"
    text = src.read_text()
    if text.count("_start:\n") != 1 or "0x10002000" not in text:
        return name, False, "unexpected fuzz program layout"
    text = text.replace("_start:\n", "_start:\n" + STORM_PROLOGUE.format(seed=seed | 1)) + STORM_HANDLER
    base = 0x2000_0000 if slow else 0
    if slow:
        text = text.replace("0x10002000", "0x20008000")
    src.write_text(text)
    boot = work / "boot.s"
    boot.write_text(".text\n_start:\n    li r1, 0x20000000\n    jr r1\n")
    for s, stem, b in ((src, work / name, base), (boot, work / "boot", 0)):
        asm = manuscript(["asm", str(s), "-o", str(stem), "--base", hex(b), "--format", "all"], mdir)
        if asm.returncode != 0:
            return name, False, "ASSEMBLY FAILED\n" + asm.stderr[-2000:]
    trace = work / "rtl.jsonl"
    rom = work / ("boot" if slow else name)
    args = [str(model), f"+BOOT_HEX={rom}.word.hex", f"+COSIM_LOG={trace}", f"+MAX_CYCLES={max_cycles}",
            "+DBG_STORM", f"+verilator+seed+{seed}"]
    if slow:
        # word.hex carries absolute word addresses; the bench array starts at 0
        words = [w for w in Path(f"{work / name}.word.hex").read_text().splitlines() if not w.startswith("@")]
        (work / "sdram.hex").write_text("\n".join(words) + "\n")
        args += [f"+SDRAM_HEX={work / 'sdram.hex'}", "+WB_JITTER"]
    try:
        sim = subprocess.run(args, capture_output=True, text=True, timeout=600)
    except subprocess.TimeoutExpired:
        return name, False, "SIMULATOR WALL-CLOCK TIMEOUT"
    (work / "sim.log").write_text(sim.stdout + sim.stderr)
    extra = [(base, Path(f"{work / name}.bin").read_bytes())] if slow else None
    res = run_lockstep(Path(f"{rom}.bin"), trace, manuscript_dir=mdir, extra_loads=extra,
                       enable_fpu=has_fpu(model))
    if not res.ok:
        return name, False, res.message
    if sim.returncode != 0:
        return name, False, f"RTL run failed (exit {sim.returncode}) after matching trace:\n{sim.stdout[-500:]}"
    halts = int(sim.stdout.rsplit("debug_halts=", 1)[1].split()[0])
    if halts < 5 or res.irqs_injected < 5:
        return name, False, f"stress too weak: {halts} debug halts, {res.irqs_injected} interrupts"
    return name, True, f"{res.message} [{halts} debug halts]"


def run_bootrom_flash(model: Path, mdir: Path, max_cycles: int) -> tuple[str, bool, str]:
    """Boot the real Stage-0 ROM on the RTL: it reads an MS32X image over XIP from the
    testbench flash, checks bounds and CRC-32, copies it to TCM and runs it - in lockstep."""
    name = "bootrom_flash_boot"
    work = work_dir(model, name)
    work.mkdir(parents=True, exist_ok=True)
    rom = work / "rom"
    app_src = work / "app.s"
    app_src.write_text(
        ".text\n.global _start\n_start:\n    li s6, 0x321\n    li t0, 0x10000100\n"
        "    sw s6, 0(t0)\n    lw s7, 0(t0)\n    li a0, 0\n    halt\n")
    app = work / "app.ms32x"
    for args in (["asm", str(ROOT / "sw" / "bootrom" / "boot_rom_stage0.s"), "-o", str(rom), "--base", "0x0",
                  "--format", "all"],
                 ["asm", str(app_src), "-o", str(app), "--base", "0x10000000", "--format", "ms32x"]):
        res = manuscript(args, mdir)
        if res.returncode != 0:
            return name, False, "ASSEMBLY FAILED\n" + res.stderr[-2000:]
    blob = app.read_bytes()
    padded = blob + b"\x00" * (-len(blob) % 4)
    flash_hex = work / "flash.word.hex"
    flash_hex.write_text("".join(f"{int.from_bytes(padded[i:i + 4], 'little'):08x}\n"
                                 for i in range(0, len(padded), 4)))
    trace = work / "rtl.jsonl"
    sim = subprocess.run([str(model), f"+BOOT_HEX={rom}.word.hex", f"+FLASH_HEX={flash_hex}",
                          f"+COSIM_LOG={trace}", f"+MAX_CYCLES={max_cycles}"],
                         capture_output=True, text=True, timeout=600)
    (work / "sim.log").write_text(sim.stdout + sim.stderr)
    res = run_lockstep(Path(f"{rom}.bin"), trace, manuscript_dir=mdir,
                       extra_loads=[(0x3020_0000, blob), (0x3030_0000, blob)])
    if not res.ok:
        return name, False, res.message
    if sim.returncode != 0 or "Verified flash image" not in res.uart:
        return name, False, f"boot did not complete (exit {sim.returncode}); UART: {res.uart!r}"
    return name, True, res.message + " [ROM verified CRC-32 over XIP and ran the image]"


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--manuscript-dir", type=Path, default=DEFAULT_MANUSCRIPT)
    ap.add_argument("--fuzz-seeds", type=int, default=20)
    ap.add_argument("--fuzz-count", type=int, default=1500, help="instructions per fuzz program")
    ap.add_argument("--fuzz-base", type=int, default=1000, help="first fuzz seed")
    ap.add_argument("--storm-seeds", type=int, default=12,
                    help="random programs run under interrupts, debug halts and bus wait states")
    ap.add_argument("--max-cycles", type=int, default=2_000_000)
    ap.add_argument("-j", "--jobs", type=int, default=os.cpu_count() or 4)
    ap.add_argument("--only", help="run only programs whose name contains this text")
    ap.add_argument("--mul-fast", action="store_true", help="verify the 2-cycle MUL_FAST=1 multiplier instead")
    ap.add_argument("--axi", action="store_true",
                    help="connect the external memories over AXI4-Lite (random delays) instead of Wishbone")
    ap.add_argument("--sdram", action="store_true",
                    help="run external memory on the SDRAM controller and a model of the memory chip")
    ap.add_argument("--fpu", action="store_true",
                    help="build with ENABLE_FPU=1 and run random floating-point programs, checked against exact "
                         "IEEE-754 arithmetic (the directed tests assume a core without F and are left out)")
    args = ap.parse_args()

    if shutil.which("verilator") is None:
        print("error: verilator not found in PATH (install OSS CAD Suite or `verilator`)", file=sys.stderr)
        return 2
    mdir = args.manuscript_dir.resolve()
    if not (mdir / "manuscript" / "simulator.py").is_file():
        print(f"error: Manuscript ISA repo not found at {mdir} (set --manuscript-dir or MANUSCRIPT_DIR)",
              file=sys.stderr)
        return 2

    OUT.mkdir(parents=True, exist_ok=True)
    model = build_model(args.jobs, args.mul_fast, args.axi, args.fpu, args.sdram)

    jobs: list[tuple[str, Path | None, int | None]] = []
    if not args.fpu:
        for s in sorted((ROOT / "sw" / "tests" / "isa").glob("*.s")):
            jobs.append((s.stem, s, None))
        jobs.append(("soc_isa_diag", ROOT / "sw" / "tests" / "soc_isa_diag.s", None))
        for s in sorted((mdir / "examples").glob("*.s")):
            if s.stem not in SKIP_DEMOS:
                jobs.append((f"demo_{s.stem}", s, None))
    for i in range(args.fuzz_seeds):
        seed = args.fuzz_base + i
        jobs.append((f"fuzz_{seed}", None, seed))
    if args.only:
        jobs = [j for j in jobs if args.only in j[0]]

    passed = failed = skipped = 0
    with cf.ThreadPoolExecutor(max_workers=args.jobs) as ex:
        futs = [ex.submit(run_one, n, s, f, model, mdir, args.max_cycles, args.fuzz_count) for n, s, f in jobs]
        if not args.fpu and (not args.only or args.only in "bootrom_flash_boot"):
            futs.append(ex.submit(run_bootrom_flash, model, mdir, args.max_cycles))
        for i in range(args.storm_seeds):
            seed = args.fuzz_base + i
            if not args.only or args.only in f"storm_{seed}":
                futs.append(ex.submit(run_storm, seed, model, mdir, args.max_cycles, args.fuzz_count))
        for fut in cf.as_completed(futs):
            name, ok, msg = fut.result()
            if msg.startswith("SKIP"):
                skipped += 1
                print(f"[SKIP] {name}: {msg}")
            elif ok:
                passed += 1
                print(f"[PASS] {name}: {msg.splitlines()[0]}")
            else:
                failed += 1
                print(f"[FAIL] {name}:\n{msg}")
    print(f"\nregression: {passed} passed, {failed} failed, {skipped} skipped (of {passed + failed + skipped})")
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
