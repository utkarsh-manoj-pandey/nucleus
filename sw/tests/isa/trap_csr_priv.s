; =============================================================================
; Nucleus directed test: synchronous traps, CSR rules and the User/Kernel boundary
; Checked by lockstep co-simulation against the Manuscript golden ISS: every trap
; cause/value and every CSR read-back below is compared bit-for-bit.
; Covers MS32 v1.0.1: INV-4, C-03, C-06, C-08, C-09, C-10, C-13, C-15, C-17,
; and the user-mode privilege checks of section 6.1.
; =============================================================================

.equ KSTACK,   0x10008000
.equ USTACK,   0x10006000
.equ SCRATCH,  0x10004000

.text
.global _start
_start:
    la      t0, trap_handler
    csrw    vtbase, t0
    li      sp, KSTACK
    csrw    ksp, sp

    ; ---- C-13 reset values read back -------------------------------------------
    csrr    s0, psw
    csrr    s0, isa_id
    csrr    s0, ext_mask
    csrr    s0, hart_id
    csrr    s0, mpu_cfg
    csrr    s0, tdata1
    csrr    s0, timecmp
    csrr    s0, timecmph
    csrr    s0, irq_prio0
    csrr    s0, irq_ack

    ; ---- INV-4 / C-15 / C-10: illegal encodings ---------------------------------
    .word   0x00000000          ; sentinel
    .word   0xFFFFFFFF          ; sentinel
    .word   0x18000000          ; opcode 0x06 reserved
    .word   0x54000000          ; opcode 0x15 reserved
    .word   0xE4000000          ; opcode 0x39 reserved
    .word   0xF0A60000          ; opcode 0x3C custom: not implemented on Nucleus
    .word   0x0CA60800          ; clz t0, t1 with rs2 != 0 (fixed field, C-10)
    .word   0xB4010000          ; eret with zero10 != 0 (C-10)
    .word   0x04A607FF          ; ALU-R with unused funct11
    .word   0x14A00015          ; mfacclo with rs1/rs2 nonzero? (rd=5,f11=0x15, rs1=0) - legal
    .word   0x14A10015          ; mfacclo with rs1 != 0 (fixed field, C-10)
    .word   0xC8000000          ; fadd.s with no F extension

    ; ---- Misaligned data accesses (section 6.3 priority 8) ----------------------
    li      t0, SCRATCH + 1
    lh      t1, 0(t0)
    lhu     t1, 0(t0)
    lw      t1, 0(t0)
    sh      t1, 0(t0)
    sw      t1, 0(t0)
    li      t0, SCRATCH + 2
    lw      t1, 0(t0)
    sw      t1, 0(t0)
    lh      t1, 0(t0)           ; aligned halfword: no trap
    lr.w    t1, (t0)
    sc.w    t2, t1, (t0)
    amoadd.w t2, t1, (t0)

    ; ---- C-09 / C-08: CSR existence, read-only and zero-source rules -------------
    csrr    t1, 0x123           ; does not exist -> illegal
    csrw    0x7FF, t1           ; does not exist -> illegal
    li      t1, 5
    csrw    isa_id, t1          ; read-only write -> illegal
    csrs    isa_id, zero        ; C-08: rs1 = r0 never writes, so no trap
    csrrsi  t1, cycle, 0        ; C-08: uimm5 = 0 never writes, so no trap
    csrrsi  t1, cycle, 1        ; write to read-only -> illegal
    csrrw   zero, irq_ack, t1   ; read-only kernel CSR -> illegal

    ; ---- C-03: WPRI fields read as zero, VTBASE.MODE is WARL -------------------
    li      t1, 0xFFFFF0D1      ; reserved bits set + PRIV + AUTO_SP
    csrw    psw, t1
    csrr    s1, psw
    li      t1, 0x00000F11      ; PRIO_THRESH=15
    csrw    psw, t1
    csrr    s1, psw
    li      t1, 0x00000011
    csrw    psw, t1
    li      t1, -1
    csrw    epsw, t1
    csrr    s1, epsw
    csrw    ecause, t1
    csrr    s1, ecause
    csrw    etval, t1
    csrr    s1, etval
    csrw    mpu_cfg, t1
    csrr    s1, mpu_cfg
    li      t1, 8
    csrw    mpu_cfg, t1
    csrr    s1, mpu_cfg
    li      t1, -1
    csrw    tselect, t1
    csrr    s1, tselect
    csrw    tdata1, t1
    csrr    s1, tdata1
    li      t1, 0x20000000
    csrw    tdata1, t1
    csrw    tselect, zero
    la      t1, trap_handler
    ori     t1, t1, 2           ; reserved mode 2 -> MODE stays 0
    csrw    vtbase, t1
    csrr    s1, vtbase
    la      t1, trap_handler
    ori     t1, t1, 3           ; reserved mode 3 -> MODE stays 0
    csrw    vtbase, t1
    csrr    s1, vtbase
    la      t1, trap_handler
    csrw    vtbase, t1
    li      t1, -1
    csrw    mpu_limit7, t1
    csrr    s1, mpu_limit7
    csrw    mpu_base7, t1       ; sets LOCK (bit 6): region 7 is now frozen
    csrr    s1, mpu_base7
    csrw    mpu_base7, zero     ; ignored (locked)
    csrw    mpu_limit7, zero    ; ignored (locked)
    csrr    s1, mpu_base7
    csrr    s1, mpu_limit7
    csrw    kscratch0, t1
    csrr    s1, kscratch0
    csrw    acc_lo, t1
    csrw    acc_hi, t1
    mfacclo s1
    mfacchi s1
    csrr    s1, acc_lo

    ; ---- SYSCALL / BREAK -------------------------------------------------------
    syscall 42
    syscall 0xFFFF
    break   7
    break

    ; ---- LR/SC reservation rules (C-17 and store invalidation) -----------------
    li      a0, SCRATCH + 0x40
    li      t1, 0x1234
    lr.w    t2, (a0)
    sc.w    t3, t1, (a0)        ; succeeds (t3 = 0)
    lr.w    t2, (a0)
    sw      t1, 0(a0)           ; store to the reserved word clears it
    sc.w    t3, t1, (a0)        ; fails (t3 = 1)
    lr.w    t2, (a0)
    sw      t1, 4(a0)           ; store elsewhere keeps the reservation
    sc.w    t3, t1, (a0)        ; succeeds
    lr.w    t2, (a0)
    syscall 1                   ; C-17: trap entry clears the reservation
    sc.w    t3, t1, (a0)        ; fails
    sc.w    t3, t1, (a0)        ; fails (no reservation at all)
    lr.w    t2, (a0)
    addi    t2, t2, 1
    sc.w    t3, t2, (a0)        ; succeeds
    lw      t2, 0(a0)

    ; ---- Enter User mode (C-06 AUTO_SP_SWAP) -----------------------------------
    li      t1, USTACK
    csrw    usp, t1
    la      t1, user_code
    csrw    epc, t1
    li      t1, 0x10            ; EPSW: PRIV=0, AUTO_SP=1
    csrw    epsw, t1
    eret

kernel_resume:
    csrr    s1, psw
    csrr    s1, usp
    csrr    s1, ksp
    mv      s1, sp
    ; C-06: a trap taken in Kernel mode leaves sp unchanged
    syscall 3
    mv      s1, sp

    ; ---- Hardware triggers: exec, load and store address match -----------------
    li      t1, SCRATCH + 0x80
    csrw    tdata2, t1
    li      t2, 0x20000001      ; TYPE=2, LOAD
    csrw    tdata1, t2
    lw      t3, 0(t1)           ; -> EXC_BREAKPOINT, tval = address
    sw      t3, 0(t1)           ; store not armed: no trap
    li      t2, 0x20000002      ; TYPE=2, STORE
    csrw    tdata1, t2
    sw      t3, 0(t1)           ; -> EXC_BREAKPOINT
    lw      t3, 0(t1)           ; load not armed: no trap
    la      t1, trig_target
    csrw    tdata2, t1
    li      t2, 0x20000004      ; TYPE=2, EXEC
    csrw    tdata1, t2
    nop
trig_target:
    addi    s1, zero, 77        ; fetch matches -> EXC_BREAKPOINT, skipped by handler
    li      t2, 0x20000000
    csrw    tdata1, t2

    csrr    s1, instret
    li      a0, 0
    halt

; ---- User-mode body: every privileged operation must trap -------------------
user_code:
    addi    sp, sp, -16         ; user stack
    sw      ra, 0(sp)
    csrr    t1, isa_id          ; user CSR: allowed
    csrr    t1, cycle           ; user CSR: allowed
    csrr    t1, acc_lo          ; user CSR: allowed
    csrr    t1, psw             ; kernel CSR -> EXC_PRIV_VIOLATION
    csrw    ksp, t1             ; kernel CSR -> EXC_PRIV_VIOLATION
    csrr    t1, irq_ack         ; kernel RO CSR -> EXC_PRIV_VIOLATION (C-09 order)
    csrw    cycle, t1           ; user RO CSR -> EXC_ILLEGAL_INSTR
    csrr    t1, 0x456           ; nonexistent -> EXC_ILLEGAL_INSTR (before privilege)
    eret                        ; -> EXC_PRIV_VIOLATION
    wfi                         ; -> EXC_PRIV_VIOLATION
    mpu.inv                     ; -> EXC_PRIV_VIOLATION
    halt                        ; -> EXC_PRIV_VIOLATION
    break   9
    syscall 5
    lw      ra, 0(sp)
    addi    sp, sp, 16
    syscall 99                  ; handler returns to kernel_resume

; ---- Common trap handler: log cause/value, skip the faulting instruction ------
.align 4
trap_handler:
    csrr    t5, ecause
    csrr    t6, etval
    csrr    t4, epsw
    li      t4, 99
    bne     t6, t4, 1f
    li      t4, 8
    bne     t5, t4, 1f
    la      t4, kernel_resume
    csrw    epc, t4
    li      t4, 0x11
    csrw    epsw, t4
    eret
1:
    csrr    t4, epc
    addi    t4, t4, 4
    csrw    epc, t4
    eret
