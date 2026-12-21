; =============================================================================
; Nucleus directed test: arithmetic corner cases for the shared ALU datapath and
; both multiply engines. Every rd value is compared with the golden ISS in lockstep.
; Operand set: 0, 1, -1, INT_MIN, INT_MAX, 0x8000, 0x7FFF, 0xFFFF8000, 0x12345678,
; 0xDEADBEEF, 0x00010000, 0xFFFF0000.
; =============================================================================

.text
.global _start
_start:
    la      s0, operands
    li      s1, 12                  ; number of operands
    li      s2, 0                   ; i
outer:
    slli    t0, s2, 2
    add     t0, t0, s0
    lw      a0, 0(t0)
    li      s3, 0                   ; j
inner:
    slli    t0, s3, 2
    add     t0, t0, s0
    lw      a1, 0(t0)

    ; ---- I / B register-register ops (shared adder, compares, rotator) ----------
    add     t1, a0, a1
    sub     t1, a0, a1
    slt     t1, a0, a1
    sltu    t1, a0, a1
    sge     t1, a0, a1
    sgeu    t1, a0, a1
    seq     t1, a0, a1
    sne     t1, a0, a1
    sll     t1, a0, a1
    srl     t1, a0, a1
    sra     t1, a0, a1
    rol     t1, a0, a1
    ror     t1, a0, a1
    min     t1, a0, a1
    max     t1, a0, a1
    minu    t1, a0, a1
    maxu    t1, a0, a1
    bset    t1, a0, a1
    bclr    t1, a0, a1
    binv    t1, a0, a1
    bext    t1, a0, a1

    ; ---- M: every multiply / divide flavour --------------------------------------
    mul     t1, a0, a1
    mulh    t1, a0, a1
    mulhsu  t1, a0, a1
    mulhu   t1, a0, a1
    div     t1, a0, a1
    divu    t1, a0, a1
    rem     t1, a0, a1
    remu    t1, a0, a1

    ; ---- Zfx: saturating, Q-format, packed SIMD and accumulator ------------------
    qadd    t1, a0, a1
    qsub    t1, a0, a1
    qaddu   t1, a0, a1
    qsubu   t1, a0, a1
    q15mul  t1, a0, a1
    q31mul  t1, a0, a1
    add16   t1, a0, a1
    sub16   t1, a0, a1
    qadd16  t1, a0, a1
    qsub16  t1, a0, a1
    dot16   t1, a0, a1
    clracc
    macc    a0, a1
    macc    a0, a1               ; back-to-back accumulation (forwarding)
    mfacclo t1
    mfacchi t2
    msub    a1, a0
    maccu   a0, a1
    msubu   a1, a1
    mfacclo t1
    mfacchi t2
    mul     t3, a0, a1           ; multiply followed by dependent use
    add     t3, t3, a0
    dot16   t3, a0, a1
    q31mul  t4, t3, a1

    addi    s3, s3, 1
    blt     s3, s1, inner
    addi    s2, s2, 1
    blt     s2, s1, outer

    ; ---- Unary and immediate forms over every operand ---------------------------
    li      s2, 0
unary:
    slli    t0, s2, 2
    add     t0, t0, s0
    lw      a0, 0(t0)
    clz     t1, a0
    ctz     t1, a0
    popcnt  t1, a0
    rev     t1, a0
    bitrev  t1, a0
    sext.b  t1, a0
    sext.h  t1, a0
    zext.h  t1, a0
    slli    t1, a0, 0
    slli    t1, a0, 31
    srli    t1, a0, 1
    srli    t1, a0, 31
    srai    t1, a0, 0
    srai    t1, a0, 31
    rori    t1, a0, 0
    rori    t1, a0, 1
    rori    t1, a0, 31
    bseti   t1, a0, 31
    bclri   t1, a0, 0
    binvi   t1, a0, 15
    bexti   t1, a0, 31
    bfextu  t1, a0, 0, 32
    bfextu  t1, a0, 8, 8
    bfextu  t1, a0, 28, 8           ; lsb + width > 32: zero-filled above bit 31
    bfextu  t1, a0, 31, 1
    bfexts  t1, a0, 0, 32
    bfexts  t1, a0, 4, 12
    bfexts  t1, a0, 28, 8           ; sign taken from the zero-filled bit 35 -> positive
    bfexts  t1, a0, 24, 8
    bfexts  t1, a0, 31, 1
    bfexts  t1, a0, 15, 1
    slti    t1, a0, -1
    slti    t1, a0, 0x7FFF
    sltiu   t1, a0, -1
    sltiu   t1, a0, 1
    addi    t1, a0, -32768
    andi    t1, a0, 0xFFFF
    ori     t1, a0, 0x8000
    xori    t1, a0, 0xFFFF
    addi    s2, s2, 1
    blt     s2, s1, unary

    li      a0, 0
    halt

.align 2
operands:
    .word   0x00000000, 0x00000001, 0xFFFFFFFF, 0x80000000
    .word   0x7FFFFFFF, 0x00008000, 0x00007FFF, 0xFFFF8000
    .word   0x12345678, 0xDEADBEEF, 0x00010000, 0xFFFF0000
