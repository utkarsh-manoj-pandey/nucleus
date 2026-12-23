; =============================================================================
; Nucleus directed test: a load from slow memory (expansion bus / SDRAM / XIP, several
; cycles) whose result is consumed by the very next instruction, for every execution unit.
; Regression test for F-22: mul/div/macc used to latch the operand before it had arrived.
; =============================================================================

.equ SLOW, 0x20001000

.text
.global _start
_start:
    li      s0, SLOW
    li      s1, 0x12345678
    li      s2, -7
    li      s3, 0xFFFF8001
    sw      s1, 0(s0)
    sw      s2, 4(s0)
    sw      s3, 8(s0)
    li      s4, 3
    clracc

    lw      t0, 0(s0)           ; mul family, slow value as first then second operand
    mul     t1, t0, s4
    lw      t0, 4(s0)
    mul     t1, s4, t0
    lw      t0, 4(s0)
    mulh    t1, t0, s1
    lw      t0, 8(s0)
    mulhu   t1, s1, t0

    lw      t0, 0(s0)           ; divider
    div     t1, t0, s2
    lw      t0, 4(s0)
    div     t1, s1, t0
    lw      t0, 8(s0)
    remu    t1, t0, s4
    lhu     t0, 10(s0)
    rem     t1, s1, t0

    lw      t0, 0(s0)           ; DSP accumulator and packed multiply
    macc    t0, s2
    lh      t0, 8(s0)
    maccu   s4, t0
    lw      t0, 4(s0)
    msub    t0, t0
    lbu     t0, 1(s0)
    msubu   s1, t0
    mfacclo t1
    mfacchi t1
    lw      t0, 8(s0)
    q15mul  t1, t0, s1
    lw      t0, 0(s0)
    q31mul  t1, s2, t0
    lw      t0, 0(s0)
    dot16   t1, t0, s3

    lw      t0, 0(s0)           ; single-cycle units, branches, store data and address
    add     t1, t0, s4
    lw      t0, 4(s0)
    sra     t1, t0, s4
    lw      t0, 4(s0)
    blt     t0, zero, 1f
    addi    t1, t1, 1
1:  lw      t0, 0(s0)
    sw      t0, 12(s0)
    sw      s0, 16(s0)
    lw      t0, 16(s0)
    lw      t1, 4(t0)
    amoadd.w t1, s4, (s0)
    mul     t2, t1, t1
    lr.w    t1, (s0)
    divu    t2, t1, s4
    li      a0, 0
    halt
