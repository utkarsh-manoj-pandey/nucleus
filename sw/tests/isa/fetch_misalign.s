; EXC_INSTR_MISALIGN: the only way to an unaligned PC is eret with epc[1:0] != 0, because
; branch and jal offsets count words and jalr clears the two low bits of its target.
; Lockstep checks EPC = ETVAL = the unaligned PC; the program checks it again by itself.
.text
.global _start
_start:
    la      t0, handler
    csrw    vtbase, t0
    li      s1, 0                       ; traps seen
    ; jalr to an unaligned address must simply land on the aligned word
    la      t1, landed
    addi    t1, t1, 3
    jalr    ra, 0(t1)
    j       fail
landed:
    li      t2, 1
next:                                   ; t2 = 1, 2, 3: every unaligned offset
    la      s2, resume
    add     t1, s2, t2
    csrw    epc, t1
    li      t0, 0x11                    ; return to Kernel mode
    csrw    epsw, t0
    eret
    j       fail
resume:
    addi    t2, t2, 1
    li      t0, 4
    bne     t2, t0, next
    li      t0, 3
    bne     s1, t0, fail
    li      a0, 0
    halt
fail:
    li      a0, 1
    halt

.align 4
handler:
    csrr    t3, ecause
    bnez    t3, fail                    ; cause 0 = EXC_INSTR_MISALIGN
    csrr    t3, epc
    add     t4, s2, t2
    bne     t3, t4, fail
    csrr    t3, etval
    bne     t3, t4, fail
    addi    s1, s1, 1
    csrw    epc, s2
    eret
