#!/usr/bin/env python3
"""Lockstep differential co-simulation: Nucleus RTL retirement trace vs Manuscript golden ISS.

Why lockstep instead of comparing two independent logs
------------------------------------------------------
The golden ISS advances TIME by one tick per instruction, while the RTL counts real
clock cycles and sees real peripheral timing. Two free-running logs therefore diverge
on the first timer interrupt or ``cycle`` read even when the RTL is correct.

This checker replays the RTL trace against the golden model one retirement at a time,
the way Ibex/Spike and CVA6/Spike co-simulation does:

* **Interrupts** are never self-delivered by the golden model. When the RTL takes an
  interrupt, the checker verifies that the golden model is at the same architectural
  boundary (EPC) and then injects the same interrupt into it.
* **Non-deterministic reads** (MMIO loads, ``cycle/time/irq_pend/irq_ack`` CSRs) are
  checked for *destination register and address* but the *value* is adopted from the
  RTL, because it depends on cycle timing that the ISA does not define.
* Everything else (PC, opcode, privilege, rd, rd value, memory op/address/data, trap
  cause and trap value) must match bit-for-bit.

Exit code 0 means every retirement matched; 1 means a mismatch (details on stderr).
"""

from __future__ import annotations

import argparse
import json
import sys
from dataclasses import dataclass
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import fp_reference  # noqa: E402

DEFAULT_MANUSCRIPT_DIR = Path(__file__).resolve().parents[2] / "manuscript"

# CSRs whose read value legitimately depends on cycle timing, not on the ISA.
# impl_id (0x002) is implementation-defined, so the RTL value is adopted as well.
TIMING_CSRS = {0x002, 0x031, 0x03A, 0x050, 0x051, 0x052, 0x053}
MMIO_BASE = 0xF000_0000


@dataclass
class RtlRecord:
    pc: int
    word: int
    priv: int
    rd: int
    rd_val: int
    mem_op: str
    mem_addr: int
    mem_val: int
    trap: bool
    trap_cause: int
    trap_tval: int
    cycle: int

    @staticmethod
    def from_json(obj: dict) -> "RtlRecord":
        return RtlRecord(
            pc=int(obj["pc"]) & 0xFFFFFFFF,
            word=int(obj["word"]) & 0xFFFFFFFF,
            priv=int(obj.get("priv", 1)),
            rd=int(obj.get("rd", 0)),
            rd_val=int(obj.get("rd_val", 0)) & 0xFFFFFFFF,
            mem_op=str(obj.get("mem_op", "")),
            mem_addr=int(obj.get("mem_addr", 0)) & 0xFFFFFFFF,
            mem_val=int(obj.get("mem_val", 0)) & 0xFFFFFFFF,
            trap=bool(obj.get("trap", False)),
            trap_cause=int(obj.get("trap_cause", 0)) & 0xFFFFFFFF,
            trap_tval=int(obj.get("trap_tval", 0)) & 0xFFFFFFFF,
            cycle=int(obj.get("cycle", 0)),
        )


@dataclass
class LockstepResult:
    ok: bool
    compared: int
    irqs_injected: int
    values_synced: int
    message: str
    uart: str


def _hex(v: int) -> str:
    return f"0x{v & 0xFFFFFFFF:08X}"


def _is_timing_csr_read(word: int) -> bool:
    return (word >> 26) == 0x2C and (word & 0xFFF) in TIMING_CSRS


def run_lockstep(
    image_path: Path,
    rtl_trace: Path,
    *,
    manuscript_dir: Path = DEFAULT_MANUSCRIPT_DIR,
    enable_fpu: bool = False,
    board_id: int = 0,
    load_base: int = 0x0,
    context: int = 6,
    extra_loads: list[tuple[int, bytes]] | None = None,
) -> LockstepResult:
    if str(manuscript_dir) not in sys.path:
        sys.path.insert(0, str(manuscript_dir))
    from manuscript.simulator import ManuscriptSimulator  # noqa: PLC0415

    class LockstepSim(ManuscriptSimulator):
        """Golden model whose interrupts are delivered only when the RTL takes them.

        step() first asks _highest_pending_irq() whether to deliver an interrupt (only
        when PSW.IE=1). That single query is answered "none"; later queries in the same
        step (WFI wake-up per C-01, irq_ack reads) see the real pending state.
        """

        _suppress_once = False

        def _highest_pending_irq(self):  # type: ignore[override]
            if self._suppress_once:
                self._suppress_once = False
                return None
            return super()._highest_pending_irq()

        def step(self) -> None:  # type: ignore[override]
            self._suppress_once = bool(self.csrs[self.CSR_PSW] & self.PSW_IE)
            before = (list(self.fpr), list(self.gpr), self.csrs[self.CSR_FCSR]) if enable_fpu else None
            try:
                super().step()
            finally:
                self._suppress_once = False
            if before and self.commits and self.commits[-1].word >> 26 == 0x32 and not self.commits[-1].trap:
                self._exact_fp(self.commits[-1], *before)

        def _exact_fp(self, commit, fpr, gpr, fcsr) -> None:
            """Redo an F instruction with exact IEEE-754 arithmetic (see fp_reference.py)."""
            rs1, rs2 = commit.word >> 16 & 31, commit.word >> 11 & 31
            dest, result, flags = fp_reference.execute(commit.mnemonic, fpr[rs1], fpr[rs2], gpr[rs1], fcsr >> 5 & 7)
            self.csrs[self.CSR_FCSR] = fcsr | flags
            if dest == "f":
                self.fpr[commit.word >> 21 & 31] = result
            elif commit.rd:
                self.gpr[commit.rd] = commit.rd_val = result

    sim = LockstepSim(enable_fpu=enable_fpu, board_id=board_id, record_commits=True)
    data = image_path.read_bytes()
    sim.load_bytes(data, load_addr=load_base, reset_pc=load_base)
    for addr, blob in extra_loads or []:
        sim.memory.write_bytes(addr, blob)

    records = [
        RtlRecord.from_json(json.loads(line))
        for line in rtl_trace.read_text(encoding="utf-8").splitlines()
        if line.strip()
    ]

    history: list[str] = []
    irqs = 0
    synced = 0

    def fail(idx: int, field: str, exp: str, act: str, rec: RtlRecord) -> LockstepResult:
        lines = [
            f"LOCKSTEP FAIL at retirement #{idx} (rtl cycle {rec.cycle}): {field} expected {exp} got {act}",
            f"  RTL   : pc={_hex(rec.pc)} word={_hex(rec.word)} rd=r{rec.rd}={_hex(rec.rd_val)} "
            f"mem={rec.mem_op or '-'}@{_hex(rec.mem_addr)}={_hex(rec.mem_val)} "
            f"trap={rec.trap} cause={_hex(rec.trap_cause)} tval={_hex(rec.trap_tval)}",
            "  previous retirements:",
            *[f"    {h}" for h in history[-context:]],
        ]
        return LockstepResult(False, idx, irqs, synced, "\n".join(lines), sim.uart_tx.decode("latin-1"))

    for idx, rec in enumerate(records):
        if sim.halted:
            return fail(idx, "trace_length", "golden halted", "extra RTL retirement", rec)

        is_irq = rec.trap and bool(rec.trap_cause & 0x8000_0000)
        if is_irq:
            irq_id = rec.trap_cause & 0x1F
            if sim.pc != rec.pc:
                return fail(idx, "irq_epc", _hex(sim.pc), _hex(rec.pc), rec)
            if not (sim.csrs[sim.CSR_PSW] & sim.PSW_IE):
                return fail(idx, "irq_while_ie_clear", "PSW.IE=1", "PSW.IE=0", rec)
            sim._enter_trap(irq_id, irq_id, is_irq=True, epc_val=sim.pc)
            irqs += 1
            history.append(f"#{idx} <IRQ {irq_id}> epc={_hex(rec.pc)}")
            continue

        before = len(sim.commits)
        sim.step()
        if len(sim.commits) == before:
            return fail(idx, "golden_retire", "a retirement", "golden produced none (paused?)", rec)
        g = sim.commits[-1]

        checks: list[tuple[str, int | str | bool, int | str | bool, bool]] = [
            ("pc", g.pc, rec.pc, True),
            ("trap", g.trap, rec.trap, False),
        ]
        if g.trap or rec.trap:
            checks += [
                ("trap_cause", g.trap_cause, rec.trap_cause, True),
                ("trap_tval", g.trap_tval, rec.trap_tval, True),
            ]
        else:
            checks += [
                ("word", g.word, rec.word, True),
                ("priv", g.priv, rec.priv, False),
                ("rd", g.rd, rec.rd, False),
                ("mem_op", g.mem_op, rec.mem_op, False),
            ]
            if g.mem_op:
                checks.append(("mem_addr", g.mem_addr, rec.mem_addr, True))

        for name, exp, act, as_hex in checks:
            if exp != act:
                e = _hex(int(exp)) if as_hex else str(exp)
                a = _hex(int(act)) if as_hex else str(act)
                return fail(idx, name, e, a, rec)

        if not g.trap:
            nondeterministic = (g.mem_op.startswith("R") and g.mem_addr >= MMIO_BASE) or _is_timing_csr_read(g.word)
            if g.mem_op and not g.mem_op.startswith("R") and g.mem_val != rec.mem_val:
                return fail(idx, "mem_wdata", _hex(g.mem_val), _hex(rec.mem_val), rec)
            if g.mem_op.startswith("R") and not nondeterministic and g.mem_val != rec.mem_val:
                return fail(idx, "mem_rdata", _hex(g.mem_val), _hex(rec.mem_val), rec)
            if g.rd != 0 and g.rd_val != rec.rd_val:
                if nondeterministic:
                    sim.gpr[g.rd] = rec.rd_val
                    synced += 1
                else:
                    return fail(idx, "rd_val", _hex(g.rd_val), _hex(rec.rd_val), rec)

        history.append(
            f"#{idx} pc={_hex(rec.pc)} {g.mnemonic:<10} rd=r{rec.rd}={_hex(rec.rd_val)}"
            + (f" {rec.mem_op}@{_hex(rec.mem_addr)}" if rec.mem_op else "")
            + (f" TRAP cause={rec.trap_cause}" if rec.trap else "")
        )

    msg = (
        f"LOCKSTEP PASS: {len(records)} RTL retirements matched the golden ISS "
        f"({irqs} interrupts injected, {synced} timing-dependent values adopted)"
    )
    return LockstepResult(True, len(records), irqs, synced, msg, sim.uart_tx.decode("latin-1"))


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("image", type=Path, help="Raw little-endian binary image (.bin) loaded at --base")
    ap.add_argument("rtl_trace", type=Path, help="RTL retirement JSONL written by tb_nucleus_soc")
    ap.add_argument("--manuscript-dir", type=Path, default=DEFAULT_MANUSCRIPT_DIR)
    ap.add_argument("--base", type=lambda s: int(s, 0), default=0)
    ap.add_argument("--fpu", action="store_true", help="Golden model with the F extension enabled")
    args = ap.parse_args()

    res = run_lockstep(args.image, args.rtl_trace, manuscript_dir=args.manuscript_dir,
                       enable_fpu=args.fpu, load_base=args.base)
    print(res.message, file=sys.stdout if res.ok else sys.stderr)
    return 0 if res.ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
