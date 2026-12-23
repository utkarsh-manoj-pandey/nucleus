"""End-to-end tests on the virtual board: the real SoC RTL and boot ROM behind a pseudo-terminal,
driven by the same host tools a user runs against the FPGA (skipped without Verilator).
"""

from __future__ import annotations

import os
import random
import re
import shutil
import struct
import subprocess
import sys
import time
from pathlib import Path

import pytest
from conftest import die_with_parent

ROOT = Path(__file__).resolve().parent.parent
MANUSCRIPT_DIR = Path(os.environ.get("MANUSCRIPT_DIR", ROOT.parent / "manuscript"))
sys.path.insert(0, str(ROOT / "scripts"))

import nucleus_dbg as dbg  # noqa: E402
from nucleus_serial import open_port  # noqa: E402

pytestmark = pytest.mark.skipif(not (MANUSCRIPT_DIR / "manuscript" / "assembler.py").is_file(),
                                reason="Manuscript-32 checkout not found")
TCM = 0x1000_0000


def assemble(tmp: Path, text: str, base: int = TCM) -> bytes:
    src, out = tmp / "prog.s", tmp / "prog.bin"
    src.write_text(".text\n.global _start\n_start:\n" + text)
    subprocess.run([sys.executable, "-m", "manuscript", "asm", str(src), "-o", str(out), "--base", hex(base),
                    "--format", "bin"], env=dict(os.environ, PYTHONPATH=str(MANUSCRIPT_DIR)), check=True,
                   capture_output=True)
    return out.read_bytes()


def test_injected_encodings_match_the_assembler(tmp_path: Path) -> None:
    text = """
        csrrw zero, dscratch, t0
        csrrs t0, dscratch, zero
        csrrs t0, dcsr, zero
        lw    t0, 0(t1)
        lbu   t0, 0(t1)
        sw    t0, 0(t1)
        sb    t0, 0(t1)
        break 0
        fence.i
        addi  t1, t1, 4
    """
    words = [w for (w,) in struct.iter_unpack("<I", assemble(tmp_path, text))]
    assert words[:9] == [
        dbg.i_csrw(dbg.CSR_DSCRATCH, dbg.T0), dbg.i_csrr(dbg.T0, dbg.CSR_DSCRATCH), dbg.i_csrr(dbg.T0, dbg.CSR_DCSR),
        dbg.i_load(dbg.OP_LW, 5, 6), dbg.i_load(dbg.OP_LBU, 5, 6), dbg.i_store(dbg.OP_SW, 5, 6),
        dbg.i_store(dbg.OP_SB, 5, 6), dbg.BREAK_WORD, dbg.FENCE_I]
    rtl = (ROOT / "rtl" / "debug" / "nucleus_debug.sv").read_text()
    const = {m[1]: int(m[2].replace("_", ""), 16)
             for m in re.finditer(r"\b(I_\w+)\s*=\s*32'h([0-9A-F_]+)", rtl)}
    assert const == {"I_LW_T0_T1": words[3], "I_WR_DSCR_T0": words[0], "I_INC_T1": words[9],
                     "I_RD_T0_DSCR": words[1], "I_SW_T0_T1": words[5]}


class Board:
    def __init__(self, tmp: Path, *args: str) -> None:
        self.link = tmp / "uart"
        self.proc = subprocess.Popen(
            [str(ROOT / "build/vboard/vboard"), f"+BOOT_HEX={ROOT}/build/fw/bootrom.word.hex",
             "--link", str(self.link), *args], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
            preexec_fn=die_with_parent)
        assert self.proc.stdout is not None
        assert "serial console" in self.proc.stdout.readline()
        self.out = b""
        self.target = dbg.Target(open_port(str(self.link)), self.collect)

    def collect(self, data: bytes) -> None:
        self.out += data

    def close(self) -> None:
        self.target.port.close()
        self.proc.terminate()
        self.proc.wait(10)


@pytest.fixture(scope="module", autouse=True)
def vboard_model():
    if shutil.which("verilator") is None:
        pytest.skip("verilator is not installed in PATH")
    subprocess.run(["make", "-s", "vboard_build", f"MANUSCRIPT_DIR={MANUSCRIPT_DIR}"], cwd=ROOT, check=True)


@pytest.fixture
def board(tmp_path: Path):
    b = Board(tmp_path)
    yield b
    b.close()


def load(t: dbg.Target, code: bytes) -> None:
    t.reset()
    t.write_mem(TCM, code)
    assert t.read_mem(TCM, len(code)) == code
    t.pc = TCM


def test_registers_memory_and_faults(board: Board, tmp_path: Path) -> None:
    t = board.target
    t.attach()
    t.reset()
    assert t.pc == 0 and t.stop_reason() == "halt request"
    for r in range(1, 32):
        t.write_reg(r, 0x01010101 * r)
    assert [t.read_reg(r) for r in range(32)] == [0x01010101 * r for r in range(32)]
    blob = bytes(range(1, 252))
    t.write_mem(TCM + 0x101, blob)                        # unaligned start and length
    assert t.read_mem(TCM + 0x101, len(blob)) == blob
    with pytest.raises(dbg.DebugError):                   # an injected fault is reported ...
        t.read_word(0x2000_0000)
    assert t.read_csr(0x012) == 0 and t.pc == 0           # ... and leaves EPC and DPC alone
    assert t.read_word(0xF000_F000) == 0x56               # peripherals are reachable
    assert t.read_word(0xF000_F01C) & 7 == 0b110          # DEBUG_CTRL: present, session open, unlocked


def test_breakpoints_watchpoints_and_stepping(board: Board, tmp_path: Path) -> None:
    t = board.target
    t.attach()
    load(t, assemble(tmp_path, """
        li    s0, 0x10004000        ; +0, +4
        li    a0, 0
    loop:
        addi  a0, a0, 1             ; +8 or +12, found below
        sw    a0, 0(s0)
        li    t0, 10
        bne   a0, t0, loop
        halt
    """))
    code = t.read_mem(TCM, 40)
    words = [w for (w,) in struct.iter_unpack("<I", code)]
    loop = TCM + 4 * next(i for i, w in enumerate(words) if w == (0x08 << 26) | (10 << 21) | (10 << 16) | 1)
    # Software breakpoint, hit repeatedly and stepped over each time
    t.set_sw_break(loop)
    for i in range(3):
        t.cont()
        assert t.wait_halt() and t.pc == loop and t.read_reg(10) == i
        assert t.stop_reason() == "break instruction"
    t.clear_sw_break(loop)
    # Single step executes exactly one instruction
    t.step()
    assert t.pc == loop + 4 and t.read_reg(10) == 3 and t.stop_reason() == "single step"
    # Hardware breakpoint and write watchpoint stop before the instruction executes
    n = t.set_hw_break(loop)
    t.cont()
    assert t.wait_halt() and t.pc == loop and t.read_reg(10) == 3
    t.clear_hw_break(n)
    n = t.set_hw_break(0x1000_4000, "w")
    t.cont()
    assert t.wait_halt() and t.pc == loop + 4 and t.stop_reason() == "breakpoint/watchpoint"
    assert t.read_word(0x1000_4000) == 3 and t.read_reg(10) == 4
    t.clear_hw_break(n)
    t.cont()
    deadline = time.monotonic() + 3
    while not (t.halted() or t.program_ended) and time.monotonic() < deadline:
        pass
    assert t.program_ended
    t.halt()                                              # state is still inspectable after HALT
    assert t.read_reg(10) == 10 and t.read_word(0x1000_4000) == 10


def test_console_flows_during_a_debug_session(board: Board, tmp_path: Path) -> None:
    t = board.target
    t.attach()
    load(t, assemble(tmp_path, """
        li    s0, 0xF0000000
        li    s1, 'A'
    next:
        lw    t0, 8(s0)             ; TX not full?
        andi  t0, t0, 1
        beqz  t0, next
        sw    s1, 0(s0)
        addi  s1, s1, 1
        li    t0, 'Z' + 1
        bne   s1, t0, next
    echo:
        lw    t0, 8(s0)             ; echo what the debugger types
        andi  t0, t0, 2
        beqz  t0, echo
        lw    t0, 4(s0)
        sw    t0, 0(s0)
        j     echo
    """))
    board.out = b""
    t.cont()
    for _ in range(40):                                   # status traffic interleaves with the text
        assert not t.halted()
    for c in b"hello":
        t.command(dbg.PUTC, c, check=False)
    for _ in range(10):
        t.halted()
    assert board.out == b"ABCDEFGHIJKLMNOPQRSTUVWXYZhello"


def test_lock_closes_the_port_until_power_on_reset(board: Board, tmp_path: Path) -> None:
    t = board.target
    t.attach()
    t.reset()
    t.write_word(0xF000_F018, 0xCAFE)                     # retention SCRATCH survives a soft reset
    with pytest.raises(dbg.DebugError):                   # locking kills this session in mid-command
        t.timeout = 0.5
        t.write_word(0xF000_F01C, 1)
        t.halted()
    with pytest.raises(dbg.DebugError, match="cannot attach"):
        t.attach()
    board.proc.send_signal(10)                            # SIGUSR1: reset button = power-on reset
    time.sleep(0.3)
    t.rx = b""
    t.attach()
    t.reset()
    assert t.read_word(0xF000_F018) == 0


def test_bus_errors_and_timeouts_trap_and_never_hang(board: Board, tmp_path: Path) -> None:
    """On the virtual board 0x2000_0000 answers with a bus error and 0xE000_0000 never answers."""
    code = assemble(tmp_path, """
        la    t0, handler
        csrw  vtbase, t0
        la    s0, log
        li    t1, 0x20000000
        li    t2, 0xE0000000
        la    s1, 1f
        lw    t3, 0(t1)             ; bus error: load, store, fetch
    1:  la    s1, 2f
        sw    t3, 0(t1)
    2:  la    s1, 3f
        jr    t1
    3:  la    s1, 4f
        lw    t3, 0(t2)             ; no answer: load twice, store, fetch
    4:  la    s1, 5f
        lw    t3, 4(t2)
    5:  la    s1, 6f
        sw    t3, 8(t2)
    6:  la    s1, 7f
        jr    t2
    7:  la    s1, 8f
        sw    zero, 0(zero)         ; store to ROM
    8:  la    s1, 9f
        lw    t3, 0(s2)             ; not mapped
    9:  halt
    .align 4
    handler:
        csrr  t4, ecause
        csrr  t5, etval
        sw    t4, 0(s0)
        sw    t5, 4(s0)
        addi  s0, s0, 8
        csrw  epc, s1
        eret
    .align 4
    log: .space 80
    """)
    t = board.target
    t.attach()
    load(t, code)
    t.write_reg(16, 0x4000_0000)                          # s2
    t.cont()
    deadline = time.monotonic() + 20
    while not (t.halted() or t.program_ended) and time.monotonic() < deadline:
        time.sleep(0.02)
    assert t.program_ended
    t.halt()
    log = struct.unpack("<18I", t.read_mem(TCM + len(code) - 80, 72))
    assert [(log[i], log[i + 1]) for i in range(0, 18, 2)] == [
        (5, 0x2000_0000), (7, 0x2000_0000), (1, 0x2000_0000),
        (11, 0xE000_0000), (11, 0xE000_0004), (11, 0xE000_0008), (1, 0xE000_0000),
        (7, 0), (5, 0x4000_0000)]


def test_serial_loader_and_flash_boot(tmp_path: Path) -> None:
    src = tmp_path / "app.s"
    src.write_text(""".text
_start:
    la    a0, msg
1:  lbu   t1, 0(a0)
    beqz  t1, 3f
    li    t0, 0xF0000000
2:  lw    t2, 8(t0)
    andi  t2, t2, 1
    beqz  t2, 2b
    sw    t1, 0(t0)
    addi  a0, a0, 1
    j     1b
3:  li    a0, 0
    halt
msg: .asciz "app is running\\n"
""")
    env = dict(os.environ, PYTHONPATH=str(MANUSCRIPT_DIR))
    b = Board(tmp_path)
    try:
        res = subprocess.run([sys.executable, str(ROOT / "scripts/nucleus_load.py"), str(b.link), str(src),
                              "--no-console", "--timeout", "10"], capture_output=True, text=True, env=env, timeout=30)
        assert res.returncode == 0, res.stdout + res.stderr
        assert "OK " in res.stdout and "press S1" not in res.stdout      # reset over the debug link
        assert "[NUCLEUS] MS32 v1.0.1 SoC Stage-0 Boot ROM v3.0 Board=0x56" in res.stdout   # nothing lost
    finally:
        b.close()
    image = tmp_path / "app.ms32x"
    subprocess.run([sys.executable, "-m", "manuscript", "asm", str(src), "-o", str(image), "--base", hex(TCM),
                    "--format", "ms32x"], env=env, check=True, capture_output=True)
    b = Board(tmp_path, "--flash", f"{image}@0x200000")
    try:
        out, deadline = b"", time.monotonic() + 10
        while b"app is running" not in out and time.monotonic() < deadline:
            out += b.target.port.read(0.2)
        assert b"app is running" in out and b"invalid" not in out
    finally:
        b.close()


def test_flash_streaming_and_manual_spi_commands(tmp_path: Path) -> None:
    """XIP reads in any order return the flash contents, also when firmware-style SPI commands
    (JEDEC ID with manual chip select) interrupt an open read stream."""
    rng = random.Random(25)
    blob = rng.randbytes(65536)
    (tmp_path / "flash.bin").write_bytes(blob)
    b = Board(tmp_path, "--flash", f"{tmp_path / 'flash.bin'}@0")
    t = b.target
    spi = 0xF000_2000

    def jedec_id() -> list[int]:
        t.write_word(spi + 0x14, 0)                       # no chip select
        t.write_word(spi + 0x00, 0x101)                   # manual CS, XIP still enabled
        t.write_word(spi + 0x14, 1)
        out = []
        for byte in (0x9F, 0, 0, 0):
            t.write_word(spi + 0x08, byte)
            while not t.read_word(spi + 0x04) & 2:
                pass
            out.append(t.read_word(spi + 0x0C))
        t.write_word(spi + 0x14, 0)
        t.write_word(spi + 0x00, 0x109)                   # automatic CS again
        t.write_word(spi + 0x14, 1)
        return out[1:]

    try:
        t.attach()
        t.reset()
        for i in range(24):
            off = rng.randrange(len(blob) - 256)
            n = rng.randrange(1, 200)
            assert t.read_mem(0x3000_0000 + off, n) == blob[off:off + n]
            if i % 4 == 0:
                assert jedec_id() == [0xEF, 0x40, 0x17]
    finally:
        b.close()


def test_program_runs_from_flash_through_the_cache(tmp_path: Path) -> None:
    body = "\n".join(f"    xor a0, a0, t1\n    addi a0, a0, {i}" for i in range(40))
    code = assemble(tmp_path, f"""
        li    a0, 0
        li    t1, 0x5A5A
        li    s0, 200
        csrr  s1, cycle
    1:
{body}
        addi  s0, s0, -1
        bnez  s0, 1b
        csrr  s2, cycle
        sub   s2, s2, s1
        halt
    """, base=0x3000_0000)
    (tmp_path / "flash.bin").write_bytes(code)
    b = Board(tmp_path, "--flash", f"{tmp_path / 'flash.bin'}@0")
    t = b.target
    try:
        t.attach()
        t.reset()
        t.pc = 0x3000_0000
        t.cont()
        deadline = time.monotonic() + 20
        while not (t.halted() or t.program_ended) and time.monotonic() < deadline:
            time.sleep(0.02)
        assert t.program_ended
        t.halt()
        exp = 0
        for _ in range(200):
            for i in range(40):
                exp = ((exp ^ 0x5A5A) + i) & 0xFFFFFFFF
        assert t.read_reg(10) == exp
        cycles, instrs = t.read_reg(16), 200 * 82           # s2 = r16
        print(f"flash execution: {cycles / instrs:.2f} cycles per instruction")
        assert instrs < cycles < 3.5 * instrs                      # uncached it is above 250
    finally:
        b.close()
