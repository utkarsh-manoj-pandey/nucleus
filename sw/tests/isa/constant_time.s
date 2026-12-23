; =============================================================================
; Nucleus directed test: data-independent timing (clause C-04, INV-5).
; Runs each arithmetic instruction on all 144 pairs of 12 corner operands and measures it
; with the cycle counter. Every pair must take exactly as long as the first one did.
; Lockstep checks the results; this program checks the clock.
; =============================================================================

.text
.global _start
_start:
    la      s6, ops
    li      s7, 0                       ; operation index
next_op:
    slli    t0, s7, 3
    add     s8, s6, t0                  ; routine: two instructions
    la      s2, vals
    li      s5, 0                       ; reference time, 0 = not measured yet
    li      s3, 0
outer:
    li      s4, 0
inner:
    slli    t0, s3, 2
    add     t0, t0, s2
    lw      a1, 0(t0)
    slli    t0, s4, 2
    add     t0, t0, s2
    lw      a2, 0(t0)
    jalr    ra, 0(s8)                   ; warm run: same path into the timed one
    csrr    s0, cycle
    jalr    ra, 0(s8)
    csrr    s1, cycle
    sub     s1, s1, s0
    bnez    s5, compare
    mv      s5, s1
compare:
    bne     s1, s5, fail
    addi    s4, s4, 1
    li      t0, 12
    bne     s4, t0, inner
    addi    s3, s3, 1
    bne     s3, t0, outer
    addi    s7, s7, 1
    li      t0, 24
    bne     s7, t0, next_op
    li      a0, 0
    halt
fail:
    addi    a0, s7, 1                   ; exit code = number of the operation
    halt

.align 8
ops:
    mul     a0, a1, a2
    jr      ra
    mulh    a0, a1, a2
    jr      ra
    mulhu   a0, a1, a2
    jr      ra
    mulhsu  a0, a1, a2
    jr      ra
    div     a0, a1, a2
    jr      ra
    divu    a0, a1, a2
    jr      ra
    rem     a0, a1, a2
    jr      ra
    remu    a0, a1, a2
    jr      ra
    macc    a1, a2
    jr      ra
    maccu   a1, a2
    jr      ra
    msub    a1, a2
    jr      ra
    q31mul  a0, a1, a2
    jr      ra
    dot16   a0, a1, a2
    jr      ra
    qadd    a0, a1, a2
    jr      ra
    qsub    a0, a1, a2
    jr      ra
    qadd16  a0, a1, a2
    jr      ra
    add     a0, a1, a2
    jr      ra
    sltu    a0, a1, a2
    jr      ra
    sll     a0, a1, a2
    jr      ra
    sra     a0, a1, a2
    jr      ra
    ror     a0, a1, a2
    jr      ra
    clz     a0, a1
    jr      ra
    ctz     a0, a1
    jr      ra
    popcnt  a0, a1
    jr      ra

.align 4
vals:
    .word 0x00000000, 0x00000001, 0xFFFFFFFF, 0x80000000, 0x7FFFFFFF, 0x00008000
    .word 0x80008000, 0x7FFF7FFF, 0x0000FFFF, 0x00010000, 0xAAAAAAAA, 0x55555555
