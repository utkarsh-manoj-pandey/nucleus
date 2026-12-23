; =============================================================================
; Nucleus directed test: self-modifying code in cacheable memory (clause C-11).
; A routine in external memory is run (cached), patched, and run again after FENCE.I:
; the new instruction must execute. Lines sharing a cache index are exercised too.
; =============================================================================

.equ CODE,  0x20002000
.equ ALIAS, 0x20003000          ; same index in the 4 KB direct-mapped cache

.text
.global _start
_start:
    li      s0, CODE
    li      s1, ALIAS
    li      s4, 20              ; rounds
    li      s5, 0
    la      t0, templ
    lw      s2, 0(t0)           ; addi a0, zero, 0
    lw      s3, 4(t0)           ; jr ra
round:
    add     t1, s2, s4          ; immediate = round number
    sw      t1, 0(s0)
    sw      s3, 4(s0)
    addi    t1, t1, 100
    sw      t1, 0(s1)
    sw      s3, 4(s1)
    fence.i
    jalr    ra, 0(s0)
    add     s5, s5, a0
    jalr    ra, 0(s1)           ; evicts the first routine
    add     s5, s5, a0
    jalr    ra, 0(s0)           ; refilled from memory
    add     s5, s5, a0
    jalr    ra, 4(s0)           ; second word of the line only
    addi    s4, s4, -1
    bnez    s4, round
    li      t0, 2630            ; 3 * (1+...+20) + 20 * 100
    li      a0, 0
    beq     s5, t0, 1f
    li      a0, 1
1:  halt

.balign 4
templ:
    addi    a0, zero, 0
    jr      ra
