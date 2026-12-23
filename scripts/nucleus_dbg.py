#!/usr/bin/env python3
"""Debugger for a Nucleus SoC over its console UART: one USB cable, no debug probe.

    python3 scripts/nucleus_dbg.py /dev/ttyUSB1                 # interactive
    python3 scripts/nucleus_dbg.py /dev/ttyUSB1 -c "halt; regs; dis; cont"
    python3 scripts/nucleus_dbg.py /dev/ttyUSB1 --load app.s    # reset, load into TCM, run

The same tool drives the board and the virtual board (`make vboard`). It speaks the Nucleus
Debug Link protocol of rtl/debug/nucleus_debug.sv. The target program is not modified and its
console output keeps flowing; software breakpoints are written only when you ask for one in RAM.

If firmware has locked the port (SYSCTRL.DEBUG_CTRL = 1) attach fails until the next
power-on reset. Register names and disassembly come from the Manuscript-32 checkout.
"""

from __future__ import annotations

import argparse
import os
import shlex
import struct
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from nucleus_serial import open_port  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_MANUSCRIPT = Path(os.environ.get("MANUSCRIPT_DIR", ROOT.parent / "manuscript"))

KEY = b"\x1eNUCDBG\x1e"
STATUS, HALT, RESUME, RESET, WRITE, EXEC, READ_NEXT, WRITE_NEXT, PUTC, DETACH = 1, 2, 3, 4, 5, 6, 7, 8, 9, 15
CAUSES = {0: "none", 1: "break instruction", 2: "breakpoint/watchpoint", 3: "halt request", 4: "single step"}

# MS32 encodings used for injection (checked against the assembler in tests/test_debug_link.py)
T0, T1 = 5, 6
CSR_DCSR, CSR_DPC, CSR_DSCRATCH = 0x7B0, 0x7B1, 0x7B2
CSR_TSELECT, CSR_TDATA1, CSR_TDATA2 = 0x7A0, 0x7A1, 0x7A2
OP_LBU, OP_LHU, OP_LW, OP_SB, OP_SH, OP_SW = 0x11, 0x13, 0x14, 0x18, 0x19, 0x1A
BREAK_WORD = 0x2F << 26
FENCE_I = (0x2D << 26) | (3 << 12)


def i_csrw(csr: int, rs: int) -> int:
    return (0x2C << 26) | (rs << 16) | csr


def i_csrr(rd: int, csr: int) -> int:
    return (0x2C << 26) | (rd << 21) | (1 << 12) | csr


def i_load(op: int, rd: int, rs1: int) -> int:
    return (op << 26) | (rd << 21) | (rs1 << 16)


def i_store(op: int, rs2: int, rs1: int) -> int:
    return (op << 26) | (rs1 << 16) | (rs2 << 11)


class DebugError(RuntimeError):
    pass


class Target:
    """A halted-core view of the SoC. t0/t1 are borrowed while halted and restored on resume."""

    def __init__(self, port, console=None, timeout: float = 2.0) -> None:
        self.port = port
        self.timeout = timeout
        self.console = console or (lambda data: None)
        self.rx = b""
        self.last_status = 0
        self.saved: dict[int, int] | None = None       # t0/t1 of the program while halted
        self.hw: list[tuple[int, int] | None] = [None] * 4   # (address, match bits)
        self.sw: dict[int, int] = {}                   # address -> original instruction

    # ---- Link layer ---------------------------------------------------------------------
    @staticmethod
    def frame(cmd: int, arg: int = 0) -> bytes:
        body = bytes([cmd]) + struct.pack("<I", arg & 0xFFFFFFFF)
        chk = 0x5A
        for b in body:
            chk ^= b
        return body + bytes([chk])

    def _reply(self, timeout: float) -> tuple[int, int] | None:
        """Next reply frame as (status, data); console bytes in between go to self.console."""
        deadline = time.monotonic() + timeout
        while True:
            for i in range(len(self.rx)):
                if self.rx[i] & 0xF0 != 0xA0:
                    continue
                if len(self.rx) - i < 6:
                    break                                    # maybe a frame: wait for the rest
                chk = 0x5A
                for b in self.rx[i:i + 5]:
                    chk ^= b
                if chk == self.rx[i + 5]:
                    if i:
                        self.console(self.rx[:i])
                    st, data = struct.unpack("<BI", self.rx[i:i + 5])
                    self.rx = self.rx[i + 6:]
                    self.last_status = st
                    return st, data
            left = deadline - time.monotonic()
            if left <= 0:
                return None
            self.rx += self.port.read(min(left, 0.25))

    def command(self, cmd: int, arg: int = 0, check: bool = True) -> int:
        self.port.write(self.frame(cmd, arg))
        rep = self._reply(self.timeout)
        if rep is None:
            raise DebugError("no answer from the target (wrong port, not powered, or debug port locked?)")
        st, data = rep
        if st & 8:
            raise DebugError(f"target rejected command {cmd:#04x}")
        if check and st & 2:
            raise DebugError("the injected instruction trapped" if st & 1 else "the core is not halted")
        return data

    def stream(self, cmd: int, args: list[int]) -> list[int]:
        """Same command many times, two frames in flight, so the serial line stays busy."""
        out: list[int] = []
        sent = 0
        while len(out) < len(args):
            while sent < len(args) and sent - len(out) < 2:
                self.port.write(self.frame(cmd, args[sent]))
                sent += 1
            rep = self._reply(self.timeout)
            if rep is None:
                raise DebugError("no answer from the target")
            if rep[0] & 0xA:
                while sent > len(out) + 1 and self._reply(0.2) is not None:
                    sent -= 1
                raise DebugError(f"memory access fault at element {len(out)}")
            out.append(rep[1])
        return out

    # ---- Session and run control ----------------------------------------------------------
    def attach(self) -> None:
        for _ in range(3):
            self.port.write(KEY)
            rep = self._reply(0.5)
            if rep is not None and not rep[0] & 8:
                return
            time.sleep(0.05)                         # already open: let the frame timer resynchronise
            if rep is not None:
                self.port.write(self.frame(STATUS))
                rep = self._reply(0.5)
                if rep is not None and not rep[0] & 8:
                    return
        raise DebugError("cannot attach: no Nucleus debug module answered on this port "
                         "(old bitstream, wrong port, or the firmware locked the debug port)")

    def detach(self) -> None:
        if self.halted():
            self._prepare_resume()
        self.command(DETACH, check=False)
        self.console(self.rx)                        # console output that came with the last reply
        self.rx = b""

    def halted(self) -> bool:
        try:
            self.command(STATUS, check=False)
        except DebugError:                           # a watchdog reset may garble one reply
            self.command(STATUS, check=False)
        return bool(self.last_status & 1)

    @property
    def program_ended(self) -> bool:
        return bool(self.last_status & 4)

    def _on_halt(self) -> None:
        if self.saved is None:
            t0 = self._exec_read(T0)
            self.saved = {T0: t0, T1: self._exec_read(T1)}

    def wait_halt(self, timeout: float = 2.0) -> bool:
        deadline = time.monotonic() + timeout
        while not self.halted():
            if time.monotonic() > deadline:
                return False
        self._on_halt()
        return True

    def halt(self) -> None:
        self.command(HALT, check=False)
        if not self.wait_halt():
            raise DebugError("the core did not halt")

    def reset(self, halt: bool = True) -> None:
        self.saved = None
        self.hw = [None] * 4
        self.sw = {}
        self.command(RESET, int(halt), check=False)
        if halt and not self.wait_halt():
            raise DebugError("the core did not halt after reset")

    def _prepare_resume(self) -> None:
        self._on_halt()
        assert self.saved is not None
        self.execute(FENCE_I)
        for reg, val in self.saved.items():
            self._exec_write(reg, val)
        self.saved = None

    def _run(self) -> None:
        self._prepare_resume()
        self.command(RESUME, check=False)

    def step(self) -> None:
        """Execute exactly one instruction (interrupts are held off while stepping)."""
        pc = self.pc
        lifted = {a: w for a, w in self.sw.items() if a == pc}
        for a, w in lifted.items():
            self.write_mem(a, struct.pack("<I", w))
        trig = [i for i, t in enumerate(self.hw) if t and t[0] == pc and t[1] & 4]
        for i in trig:
            self._write_trigger(i, None)
        dcsr = self.read_csr(CSR_DCSR)
        self.write_csr(CSR_DCSR, dcsr | 4)
        self._run()
        if not self.wait_halt():
            self.halt()                              # e.g. a WFI with nothing pending
        self.write_csr(CSR_DCSR, dcsr & ~4)
        for a in lifted:
            self.write_mem(a, struct.pack("<I", BREAK_WORD))
        for i in trig:
            self._write_trigger(i, self.hw[i])

    def cont(self) -> None:
        """Resume; steps over a breakpoint placed on the current instruction first."""
        pc = self.pc
        if pc in self.sw or any(t and t[0] == pc and t[1] & 4 for t in self.hw):
            self.step()
        self._run()

    def stop_reason(self) -> str:
        return CAUSES.get((self.read_csr(CSR_DCSR) >> 6) & 7, "unknown")

    # ---- Injected instructions ----------------------------------------------------------------
    def execute(self, instr: int) -> int:
        """Run one instruction on the halted core; returns DSCRATCH afterwards."""
        return self.command(EXEC, instr)

    def _exec_read(self, reg: int) -> int:
        return self.execute(i_csrw(CSR_DSCRATCH, reg))

    def _exec_write(self, reg: int, val: int) -> None:
        self.command(WRITE, val)
        self.execute(i_csrr(reg, CSR_DSCRATCH))

    # ---- Architectural state --------------------------------------------------------------------
    def read_reg(self, n: int) -> int:
        self._on_halt()
        assert self.saved is not None
        return 0 if n == 0 else self.saved[n] if n in self.saved else self._exec_read(n)

    def write_reg(self, n: int, val: int) -> None:
        self._on_halt()
        assert self.saved is not None
        if n in self.saved:
            self.saved[n] = val & 0xFFFFFFFF
        elif n:
            self._exec_write(n, val)

    def read_csr(self, csr: int) -> int:
        self._on_halt()
        self.execute(i_csrr(T0, csr))
        return self._exec_read(T0)

    def write_csr(self, csr: int, val: int) -> None:
        self._on_halt()
        self._exec_write(T0, val)
        self.execute(i_csrw(csr, T0))

    @property
    def pc(self) -> int:
        return self.read_csr(CSR_DPC)

    @pc.setter
    def pc(self, val: int) -> None:
        self.write_csr(CSR_DPC, val)

    # ---- Memory ------------------------------------------------------------------------------------
    def read_word(self, addr: int, op: int = OP_LW) -> int:
        self._on_halt()
        self._exec_write(T1, addr)
        self.execute(i_load(op, T0, T1))
        return self._exec_read(T0)

    def write_word(self, addr: int, val: int, op: int = OP_SW) -> None:
        self._on_halt()
        self._exec_write(T1, addr)
        self._exec_write(T0, val)
        self.execute(i_store(op, T0, T1))

    def read_mem(self, addr: int, length: int) -> bytes:
        self._on_halt()
        start = addr & ~3
        words = (addr + length + 3 - start) // 4
        self._exec_write(T1, start)
        data = struct.pack(f"<{words}I", *self.stream(READ_NEXT, [0] * words))
        return data[addr - start:addr - start + length]

    def write_mem(self, addr: int, data: bytes) -> None:
        self._on_halt()
        while data and addr & 3:                         # leading bytes
            self.write_word(addr, data[0], OP_SB)
            addr, data = addr + 1, data[1:]
        words = len(data) // 4
        if words:
            self._exec_write(T1, addr)
            self.stream(WRITE_NEXT, list(struct.unpack_from(f"<{words}I", data)))
        for i in range(words * 4, len(data)):            # trailing bytes
            self.write_word(addr + i, data[i], OP_SB)

    # ---- Breakpoints ---------------------------------------------------------------------------------
    def _write_trigger(self, i: int, trig: tuple[int, int] | None) -> None:
        self.write_csr(CSR_TSELECT, i)
        self.write_csr(CSR_TDATA1, 0x2000_0000)
        if trig:
            self.write_csr(CSR_TDATA2, trig[0])
            self.write_csr(CSR_TDATA1, 0x2000_1000 | trig[1])      # action 1: enter debug mode

    def set_hw_break(self, addr: int, kind: str = "x") -> int:
        """Hardware breakpoint ("x") or watchpoint ("r", "w", "rw"); 4 are available."""
        bits = {"x": 4, "w": 2, "r": 1, "rw": 3}[kind]
        if None not in self.hw:
            raise DebugError("all 4 hardware triggers are in use")
        i = self.hw.index(None)
        self._write_trigger(i, (addr, bits))
        self.hw[i] = (addr, bits)
        return i

    def clear_hw_break(self, i: int) -> None:
        self._write_trigger(i, None)
        self.hw[i] = None

    def set_sw_break(self, addr: int) -> None:
        """Software breakpoint in writable memory (any number of them)."""
        if addr in self.sw:
            return
        old = self.read_word(addr)
        self.write_word(addr, BREAK_WORD)
        if self.read_word(addr) != BREAK_WORD:
            raise DebugError(f"0x{addr:08X} is not writable: use a hardware breakpoint (hb)")
        self.write_csr(CSR_DCSR, self.read_csr(CSR_DCSR) | (1 << 15) | (1 << 12))   # EBREAKK, EBREAKU
        self.sw[addr] = old

    def clear_sw_break(self, addr: int) -> None:
        self.write_word(addr, self.sw.pop(addr))


# ---------------------------------------------------------------------------------------------------
# Command line
# ---------------------------------------------------------------------------------------------------
HELP = """\
  halt | cont | step [n] | reset | run       run control (reset stops before the first instruction)
  regs | reg NAME [VALUE] | csr NAME [VALUE]  registers (sp, a0, r7, pc; any CSR name)
  x ADDR [WORDS] | w ADDR VALUE...           memory (also peripherals)
  dis [ADDR] [N]                             disassemble (default: at PC)
  b ADDR | hb ADDR | watch ADDR [r|w|rw]     software / hardware breakpoint, watchpoint
  bl | del ID                                list / delete breakpoints
  load FILE                                  .s, .ms32x, or .bin (at TCM base); sets PC
  send TEXT                                  type TEXT + Enter on the program's console
  detach | quit                              let the program run on / leave it as it is"""


class Cli:
    def __init__(self, target: Target, manuscript_dir: Path) -> None:
        self.t = target
        self.mdir = manuscript_dir
        sys.path.insert(0, str(manuscript_dir))
        try:
            from manuscript.disassembler import Disassembler
            from manuscript.isa import load_isa_spec
        except ImportError:
            raise SystemExit(f"error: Manuscript-32 checkout not found at {manuscript_dir} "
                             "(set --manuscript-dir or MANUSCRIPT_DIR)") from None
        self.spec = load_isa_spec()
        self.dis = Disassembler(self.spec)

    def num(self, tok: str) -> int:
        try:
            return int(tok, 0) & 0xFFFFFFFF
        except ValueError:
            return self.t.pc if tok == "pc" else self.t.read_reg(self.spec.resolve_gpr(tok))

    def where(self) -> None:
        pc = self.t.pc
        try:
            text = self.dis.disassemble_word(self.t.read_word(pc), pc)
        except DebugError:
            text = "<not readable>"
        note = "  [program executed HALT]" if self.t.program_ended else ""
        print(f"halted ({self.t.stop_reason()}) at 0x{pc:08X}: {text}{note}")

    def wait(self) -> None:
        """Show console output until the core halts or Ctrl-C."""
        try:
            while not self.t.wait_halt(0.0):
                if self.t.program_ended:
                    self.t.halt()
                    break
                time.sleep(0.02)
        except KeyboardInterrupt:
            print()
            self.t.halt()
        self.where()

    def load(self, path: Path) -> None:
        from nucleus_load import build_image
        if path.suffix == ".bin":
            entry = base = 0x1000_0000
            payload = path.read_bytes()
        else:
            image = build_image(path, self.mdir)
            _m, _v, entry, base, size, _c = struct.unpack_from("<4sIIIII", image)
            payload = image[24:24 + size]
        t0 = time.monotonic()
        self.t.write_mem(base, payload)
        if self.t.read_mem(base, len(payload)) != payload:
            raise DebugError("verify failed: memory does not hold the image")
        self.t.pc = entry
        print(f"loaded and verified {len(payload)} bytes at 0x{base:08X} "
              f"in {time.monotonic() - t0:.1f} s, pc = 0x{entry:08X}")

    def run(self, line: str) -> bool:
        a = shlex.split(line)
        if not a:
            return True
        c, a, t = a[0], a[1:], self.t
        if c in ("quit", "q", "exit"):
            return False
        if c in ("help", "?"):
            print(HELP)
        elif c == "detach":
            t.detach()
            return False
        elif c == "halt":
            t.halt()
            self.where()
        elif c == "reset":
            t.reset()
            self.where()
        elif c in ("run", "cont", "c"):
            if c == "run":
                t.reset()
            t.cont()
            self.wait()
        elif c in ("step", "s"):
            for _ in range(int(a[0], 0) if a else 1):
                t.step()
            self.where()
        elif c == "regs":
            for i in range(32):
                name = self.spec.raw["registers"][i]["abi"]
                print(f"{name:>5}=0x{t.read_reg(i):08X}", end="\n" if i % 4 == 3 else " ")
            print(f"   pc=0x{t.pc:08X}   psw=0x{t.read_csr(self.spec.resolve_csr('psw')):08X}")
        elif c == "reg":
            if a[0] == "pc":
                if len(a) > 1:
                    t.pc = self.num(a[1])
                print(f"pc = 0x{t.pc:08X}")
            else:
                r = self.spec.resolve_gpr(a[0])
                if len(a) > 1:
                    t.write_reg(r, self.num(a[1]))
                print(f"{a[0]} = 0x{t.read_reg(r):08X}")
        elif c == "csr":
            n = self.spec.resolve_csr(a[0])
            if len(a) > 1:
                t.write_csr(n, self.num(a[1]))
            print(f"{a[0]} = 0x{t.read_csr(n):08X}")
        elif c == "x":
            addr = self.num(a[0])
            data = t.read_mem(addr, 4 * (int(a[1], 0) if len(a) > 1 else 4))
            for i in range(0, len(data), 16):
                row = data[i:i + 16]
                words = " ".join(f"{w:08X}" for (w,) in struct.iter_unpack("<I", row))
                print(f"0x{addr + i:08X}: {words:<35}  {''.join(chr(b) if 32 <= b < 127 else '.' for b in row)}")
        elif c == "w":
            t.write_mem(self.num(a[0]), b"".join(struct.pack("<I", self.num(v)) for v in a[1:]))
        elif c == "dis":
            addr = self.num(a[0]) if a else t.pc
            pc = t.pc
            code = t.read_mem(addr, 4 * (int(a[1], 0) if len(a) > 1 else 8))
            for i, (word,) in enumerate(struct.iter_unpack("<I", code)):
                pa = addr + 4 * i
                word = t.sw.get(pa, word)
                mark = "=>" if pa == pc else " *" if pa in t.sw else "  "
                print(f"{mark} 0x{pa:08X}: {word:08X}  {self.dis.disassemble_word(word, pa)}")
        elif c == "b":
            t.set_sw_break(self.num(a[0]))
        elif c == "hb":
            t.set_hw_break(self.num(a[0]))
        elif c == "watch":
            t.set_hw_break(self.num(a[0]), a[1] if len(a) > 1 else "w")
        elif c == "bl":
            for i, hw in enumerate(t.hw):
                if hw:
                    kind = {4: "break", 2: "watch w", 1: "watch r", 3: "watch rw"}[hw[1]]
                    print(f"  {i}: hardware {kind} 0x{hw[0]:08X}")
            for addr in t.sw:
                print(f"  0x{addr:08X}: software break")
        elif c == "del":
            n = self.num(a[0])
            if n in t.sw:
                t.clear_sw_break(n)
            elif n < 4 and t.hw[n]:
                t.clear_hw_break(n)
            else:
                raise DebugError("no such breakpoint (see bl)")
        elif c == "load":
            self.load(Path(a[0]))
        elif c == "send":
            for b in (" ".join(a) + "\r").encode():
                t.command(PUTC, b, check=False)
        else:
            raise DebugError(f"unknown command '{c}' (try help)")
        return True


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("port", help="serial port of the board, or the PTY printed by the virtual board")
    ap.add_argument("-c", "--commands", help="run these ';'-separated commands and exit")
    ap.add_argument("--load", type=Path, metavar="FILE", help="reset, load FILE into TCM and run it")
    ap.add_argument("--baud", type=int, default=115_200)
    ap.add_argument("--manuscript-dir", type=Path, default=DEFAULT_MANUSCRIPT)
    args = ap.parse_args()

    def console(data: bytes) -> None:
        sys.stdout.write(data.decode("latin-1"))
        sys.stdout.flush()

    target = Target(open_port(args.port, args.baud), console)
    try:
        target.attach()
        cli = Cli(target, args.manuscript_dir.resolve())
        script = [c for c in (args.commands or "").split(";") if c.strip()]
        if args.load:
            script = ["reset", f"load {shlex.quote(str(args.load))}", "cont", *script]
        if script:
            for line in script:
                if not cli.run(line):
                    break
            return 0
        print("Nucleus debugger: 'help' lists the commands, Ctrl-C stops a running program")
        cli.where() if target.halted() else print("the program is running")
        while True:
            try:
                if not cli.run(input("(nucleus) ")):
                    return 0
            except (DebugError, ValueError, KeyError, IndexError) as e:
                print(f"error: {e}")
            except EOFError:
                print()
                return 0
    except DebugError as e:
        print(f"error: {e}", file=sys.stderr)
        return 1
    finally:
        target.port.close()


if __name__ == "__main__":
    raise SystemExit(main())
