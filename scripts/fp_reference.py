"""Exact IEEE-754 single-precision reference for the MS32 F extension.

The Manuscript simulator computes F instructions with the host's floats: results are right in
round-to-nearest, but it ignores FCSR.RM, never sets NX or UF for ordinary operations, and its
NaN payloads depend on the host. That is not enough to verify an FPU, so the lockstep checker
replaces the simulator's F results with the ones computed here from exact rational arithmetic.

Choices where IEEE-754 leaves room (and the MS32 v1.0.1 text says nothing):
  * every NaN result is the canonical quiet NaN 0x7FC00000;
  * underflow is detected before rounding: UF = tiny exact result and inexact;
  * float-to-integer conversion truncates whatever FCSR.RM says, as the golden model does;
  * NaN and out-of-range inputs of that conversion saturate, with NaN going to the maximum;
  * fmin/fmax return the other operand if one is a NaN, and order -0 below +0;
  * reserved FCSR.RM values (5-7) behave as round to nearest even.
"""

from __future__ import annotations

from fractions import Fraction
from math import isqrt

NX, UF, OF, DZ, NV = 1, 2, 4, 8, 16
RNE, RTZ, RDN, RUP, RMM = range(5)
QNAN, INF, SIGN = 0x7FC00000, 0x7F800000, 0x80000000
TINY = Fraction(1, 1 << 126)


def is_nan(x: int) -> bool:
    return x & 0x7FFFFFFF > INF


def is_snan(x: int) -> bool:
    return is_nan(x) and not x & 0x00400000


def is_inf(x: int) -> bool:
    return x & 0x7FFFFFFF == INF


def value(x: int) -> Fraction:
    exp, frac = x >> 23 & 0xFF, x & 0x7FFFFF
    mag = Fraction(frac, 1 << 149) if exp == 0 else Fraction(frac | 1 << 23) * Fraction(2) ** (exp - 150)
    return -mag if x & SIGN else mag


def pack(sign: int, x: Fraction, rm: int) -> tuple[int, int]:
    """Round the exact magnitude x > 0 to single precision."""
    exp = x.numerator.bit_length() - x.denominator.bit_length()
    if Fraction(2) ** exp > x:
        exp -= 1
    exp = max(exp, -126)
    scaled = x / Fraction(2) ** (exp - 23)
    n = scaled.numerator // scaled.denominator
    rest = scaled - n
    half = Fraction(1, 2)
    up = {RTZ: False, RDN: bool(sign) and rest > 0, RUP: not sign and rest > 0, RMM: rest >= half}.get(
        rm, rest > half or (rest == half and n & 1 == 1))
    flags = (NX if rest else 0) | (UF if rest and x < TINY else 0)
    n += up
    if n == 1 << 24:
        n, exp = 1 << 23, exp + 1
    if exp > 127:
        to_max = rm == RTZ or (rm == RDN and not sign) or (rm == RUP and sign)
        return (sign << 31 | (0x7F7FFFFF if to_max else INF)), OF | NX
    return sign << 31 | (n if n < 1 << 23 else exp + 127 << 23 | n & 0x7FFFFF), flags


def add(a: int, b: int, rm: int) -> tuple[int, int]:
    if is_nan(a) or is_nan(b):
        return QNAN, NV if is_snan(a) or is_snan(b) else 0
    if is_inf(a) or is_inf(b):
        if is_inf(a) and is_inf(b) and a != b:
            return QNAN, NV
        return (a if is_inf(a) else b), 0
    s = value(a) + value(b)
    if s == 0:
        same_sign = (a ^ b) & SIGN == 0
        return (a & SIGN if same_sign else SIGN if rm == RDN else 0), 0
    return pack(int(s < 0), abs(s), rm)


def mul(a: int, b: int, rm: int) -> tuple[int, int]:
    if is_nan(a) or is_nan(b):
        return QNAN, NV if is_snan(a) or is_snan(b) else 0
    sign = (a ^ b) >> 31
    if is_inf(a) or is_inf(b):
        return (QNAN, NV) if value_is_zero(a) or value_is_zero(b) else (sign << 31 | INF, 0)
    p = abs(value(a) * value(b))
    return pack(sign, p, rm) if p else (sign << 31, 0)


def value_is_zero(x: int) -> bool:
    return x & 0x7FFFFFFF == 0


def div(a: int, b: int, rm: int) -> tuple[int, int]:
    if is_nan(a) or is_nan(b):
        return QNAN, NV if is_snan(a) or is_snan(b) else 0
    sign = (a ^ b) >> 31
    if (is_inf(a) and is_inf(b)) or (value_is_zero(a) and value_is_zero(b)):
        return QNAN, NV
    if is_inf(a):
        return sign << 31 | INF, 0
    if value_is_zero(b):
        return sign << 31 | INF, DZ
    if is_inf(b) or value_is_zero(a):
        return sign << 31, 0
    return pack(sign, abs(value(a) / value(b)), rm)


def sqrt(a: int, rm: int) -> tuple[int, int]:
    if is_nan(a):
        return QNAN, NV if is_snan(a) else 0
    if value_is_zero(a):
        return a, 0
    if a & SIGN:
        return QNAN, NV
    if is_inf(a):
        return a, 0
    n = value(a) * (1 << 400)                    # an integer: the smallest subnormal is 2**-149
    root = isqrt(n.numerator)
    exact = root * root == n.numerator
    # Far below the last result bit, "a little more than root" rounds like the irrational value
    return pack(0, (Fraction(root) + (0 if exact else Fraction(1, 2))) / (1 << 200), rm)


def less(a: int, b: int) -> bool:
    if is_inf(a) or is_inf(b):
        rank = [(-1 if x & SIGN else 1) if is_inf(x) else 0 for x in (a, b)]
        return rank[0] < rank[1]
    return value(a) < value(b)


def equal(a: int, b: int) -> bool:
    return a == b or (value_is_zero(a) and value_is_zero(b))


def to_int(a: int, unsigned: bool) -> tuple[int, int]:
    low, high = (0, 0xFFFFFFFF) if unsigned else (-0x80000000, 0x7FFFFFFF)
    if is_nan(a) or is_inf(a):
        return (low if is_inf(a) and a & SIGN else high) & 0xFFFFFFFF, NV
    v = value(a)
    n = int(v)                                   # truncates toward zero
    if not low <= n <= high:
        return (low if n < low else high) & 0xFFFFFFFF, NV
    return n & 0xFFFFFFFF, 0 if v == n else NX


def classify(a: int) -> int:
    sign = a >> 31
    if is_nan(a):
        return 1 << (8 if is_snan(a) else 9)
    if is_inf(a):
        bit = 0
    elif value_is_zero(a):
        bit = 3
    else:
        bit = 1 if a & INF else 2
    return 1 << (bit if sign else 7 - bit)


def execute(mnemonic: str, a: int, b: int, x: int, rm: int) -> tuple[str, int, int]:
    """Run one OP_FP_R instruction: a, b = FPR operands, x = GPR operand.
    Returns (destination file "f" or "x", result, flags)."""
    m = mnemonic.removesuffix(".s")
    nv = NV if is_snan(a) or is_snan(b) else 0
    if m in ("fadd", "fsub", "fmul", "fdiv"):
        op = {"fadd": add, "fsub": add, "fmul": mul, "fdiv": div}[m]
        return "f", *op(a, b ^ SIGN if m == "fsub" and not is_nan(b) else b, rm)
    if m == "fsqrt":
        return "f", *sqrt(a, rm)
    if m in ("fmin", "fmax"):
        if is_nan(a) or is_nan(b):
            return "f", QNAN if is_nan(a) and is_nan(b) else b if is_nan(a) else a, nv
        a_first = less(a, b) or (equal(a, b) and a & SIGN != 0)
        return "f", (a if a_first else b) if m == "fmin" else (b if a_first else a), 0
    if m in ("fsgnj", "fsgnjn", "fsgnjx"):
        s = {"fsgnj": b, "fsgnjn": ~b, "fsgnjx": a ^ b}[m] & SIGN
        return "f", a & 0x7FFFFFFF | s, 0
    if m in ("feq", "flt", "fle"):
        if is_nan(a) or is_nan(b):
            return "x", 0, nv if m == "feq" else NV
        return "x", int({"feq": equal(a, b), "flt": less(a, b), "fle": less(a, b) or equal(a, b)}[m]), 0
    if mnemonic in ("fcvt.w.s", "fcvt.wu.s"):
        return "x", *to_int(a, mnemonic == "fcvt.wu.s")
    if mnemonic in ("fcvt.s.w", "fcvt.s.wu"):
        sign = int(mnemonic == "fcvt.s.w" and x >> 31)
        mag = (1 << 32) - x if sign else x
        return "f", *(pack(sign, Fraction(mag), rm) if mag else (0, 0))
    if mnemonic == "fmv.x.w":
        return "x", a, 0
    if mnemonic == "fmv.w.x":
        return "f", x, 0
    if mnemonic == "fclass.s":
        return "x", classify(a), 0
    raise ValueError(mnemonic)
