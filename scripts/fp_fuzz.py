"""Random floating-point programs for the lockstep regression (`run_regression.py --fpu`).

Manuscript's own fuzzer spends about 4% of its instructions on F and starts from converted
integers. These programs are mostly F instructions, start from the values where FPUs go wrong
(NaNs, infinities, subnormals, rounding ties, the ends of the range), use only eight registers
so that results are consumed at once, change the rounding mode, and read results and flags back.
"""

from __future__ import annotations

import random

CORNERS = [
    0x00000000, 0x80000000, 0x3F800000, 0xBF800000, 0x7F800000, 0xFF800000, 0x7FC00000, 0xFFC00001, 0x7F800001,
    0x00000001, 0x80000001, 0x007FFFFF, 0x00800000, 0x00800001, 0x7F7FFFFF, 0xFF7FFFFF, 0x4F000000, 0xCF000000,
    0x4F800000, 0x4EFFFFFF, 0x3F000000, 0x3EFFFFFF, 0x3F000001, 0x4B000001, 0x4B800000, 0x3FFFFFFF, 0x34000000,
    0x33800000,
]
TWO_OPERANDS = ["fadd.s", "fsub.s", "fmul.s", "fdiv.s", "fmin.s", "fmax.s", "fsgnj.s", "fsgnjn.s", "fsgnjx.s"]
COMPARE = ["feq.s", "flt.s", "fle.s"]
TO_INT = ["fcvt.w.s", "fcvt.wu.s", "fmv.x.w", "fclass.s"]
TO_FLOAT = ["fcvt.s.w", "fcvt.s.wu", "fmv.w.x"]
ALL = [*TWO_OPERANDS, *COMPARE, *TO_INT, *TO_FLOAT, "fsqrt.s", "flw", "fsw"]


def fp_program(seed: int, count: int) -> str:
    r = random.Random(seed)
    # Half of the programs concentrate on three instructions, the others mix all of them
    ops = r.sample(ALL, 3) if seed & 2 else ALL

    def value() -> int:
        kind = r.random()
        if kind < 0.5:
            return r.choice(CORNERS)
        if kind < 0.7:
            return r.getrandbits(32)
        exponent = r.randrange(120, 136) if kind < 0.9 else 0
        return r.getrandbits(1) << 31 | exponent << 23 | r.getrandbits(23)

    def freg() -> str:
        return f"f{r.randrange(8)}"

    def word() -> str:
        return f"{4 * r.randrange(16)}(r29)"

    out = [".text", ".global _start", "_start:", "    li r29, 0x10002000"]
    for i in range(16):
        out += [f"    li r1, 0x{value():08X}", f"    sw r1, {4 * i}(r29)"]
    for i in range(32):
        out += [f"    li r1, 0x{value():08X}", f"    fmv.w.x f{i}, r1"]
    for _ in range(count):
        op, rd, fd = r.choice(ops), f"r{r.randrange(10, 16)}", freg()
        if op in TWO_OPERANDS:
            out.append(f"    {op} {fd}, {freg()}, {freg()}")
        elif op in COMPARE:
            out.append(f"    {op} {rd}, {freg()}, {freg()}")
        elif op in TO_INT:
            out.append(f"    {op} {rd}, {freg()}")
        elif op in TO_FLOAT:
            out.append(f"    {op} {fd}, {rd}")
        elif op == "fsqrt.s":
            out.append(f"    {op} {fd}, {freg()}")
        else:
            out.append(f"    {op} {fd}, {word()}")
        if r.random() < 0.4:
            out.append(f"    fmv.x.w r9, {fd}")
        if r.random() < 0.4:
            out.append("    csrr r9, fcsr")
        if r.random() < 0.15:
            out += [f"    li r9, {r.randrange(8) << 5}", "    csrw fcsr, r9"]
        if r.random() < 0.1:
            out += [f"    lw r9, {word()}", f"    fmv.w.x {freg()}, r9"]
        if r.random() < 0.25:
            out += [f"    li r9, 0x{value():08X}", f"    fmv.w.x {freg()}, r9"]
    out += [f"    fmv.x.w r9, f{i}" for i in range(32)]
    return "\n".join([*out, "    li a0, 0", "    halt", ""])
