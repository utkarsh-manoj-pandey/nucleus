; =============================================================================
; Nucleus directed test: CLIC interrupts, priority threshold, vectored mode,
; WFI wake-up with interrupts masked (C-01), 64-bit timer and IRQ from User mode.
; Lockstep co-simulation injects each interrupt into the golden ISS at the exact
; instruction boundary where the RTL took it, then compares everything after it.
; =============================================================================

.equ KSTACK,  0x10008000
.equ USTACK,  0x10006000
.equ FLAG,    0x10004000

.text
.global _start
_start:
    li      sp, KSTACK
    csrw    ksp, sp
    la      t0, vectors
    ori     t0, t0, 1           ; vectored mode
    csrw    vtbase, t0
    csrr    s0, vtbase

    ; ---- Software interrupt (IRQ1) via IRQ_PEND[1] --------------------------------
    li      t0, 0x2
    csrw    irq_en, t0
    csrsi   psw, 2              ; PSW.IE = 1
    csrsi   irq_pend, 2         ; raise IRQ_SW -> taken at the next boundary
    nop
    nop
    li      t1, FLAG
    lw      s1, 0(t1)           ; handler wrote 1

    ; ---- Priority threshold masks an eligible interrupt ---------------------------
    csrci   psw, 2
    li      t0, 0x00000111      ; PRIV | AUTO_SP | PRIO_THRESH=1
    csrw    psw, t0
    csrsi   psw, 2
    csrsi   irq_pend, 2         ; IRQ1 prio 1 is not > 1: stays pending
    nop
    nop
    csrr    s1, irq_pend
    li      t0, 0x11111131      ; IRQ1 priority 3 > threshold 1
    csrw    irq_prio0, t0       ; -> taken after this CSR write
    nop
    nop
    li      t0, 0x11111111
    csrw    irq_prio0, t0
    csrci   psw, 2
    li      t0, 0x11
    csrw    psw, t0

    ; ---- C-01: WFI wakes on a pending interrupt even with PSW.IE = 0 ----------------
    csrsi   irq_pend, 2         ; pending, but IE = 0: never taken
    wfi                         ; must retire immediately
    csrr    s1, irq_pend
    csrci   irq_pend, 2
    csrr    s1, irq_pend

    ; ---- 64-bit timer interrupt (IRQ0) waking WFI -------------------------------
    li      t1, FLAG
    sw      zero, 0(t1)
    li      t0, -1
    csrw    timecmp, t0         ; glitch-free 64-bit TIMECMP update (section 7.3)
    csrw    timecmph, zero
    rdtime  t0
    addi    t0, t0, 120
    csrw    timecmp, t0
    li      t0, 0x1
    csrw    irq_en, t0
    csrsi   psw, 2
1:
    wfi
    lw      s1, 0(t1)
    beqz    s1, 1b
    csrci   psw, 2

    ; ---- Timer interrupt while running in User mode (AUTO_SP_SWAP) -----------------
    sw      zero, 0(t1)
    li      t0, -1
    csrw    timecmp, t0         ; handler left TIMECMPH = -1: re-arm glitch-free
    csrw    timecmph, zero
    rdtime  t0
    addi    t0, t0, 200
    csrw    timecmp, t0
    li      t0, USTACK
    csrw    usp, t0
    la      t0, user_spin
    csrw    epc, t0
    li      t0, 0x12            ; EPSW: User, IE=1, AUTO_SP
    csrw    epsw, t0
    eret

kernel_resume:
    csrr    s1, psw
    mv      s1, sp
    csrw    irq_en, zero
    csrr    s1, instret
    li      a0, 0
    halt

user_spin:
    li      t1, FLAG
2:
    lw      t2, 0(t1)
    addi    t3, t3, 1
    beqz    t2, 2b
    syscall 99                  ; back to the kernel

; ---- Vectored trap table: sync at base, IRQ i at base + (16 + i) * 4 ------------
.align 6
vectors:
    j       sync_handler        ; slot 0
    .word   0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    j       timer_handler       ; slot 16: IRQ0
    j       sw_handler          ; slot 17: IRQ1

sw_handler:
    csrr    t5, ecause
    csrr    t6, etval
    csrci   irq_pend, 2
    li      t4, FLAG
    li      t6, 1
    sw      t6, 0(t4)
    eret

timer_handler:
    addi    sp, sp, -16
    sw      t0, 0(sp)
    csrr    t5, ecause
    li      t0, -1
    csrw    timecmp, t0         ; disarm (TIMECMPH is already 0, so -1 is far away)
    csrw    timecmph, t0
    li      t4, FLAG
    li      t6, 1
    sw      t6, 0(t4)
    lw      t0, 0(sp)
    addi    sp, sp, 16
    eret

sync_handler:
    csrr    t5, ecause
    csrr    t6, etval
    li      t4, 99
    bne     t6, t4, 3f
    la      t4, kernel_resume
    csrw    epc, t4
    li      t4, 0x11
    csrw    epsw, t4
    eret
3:
    csrr    t4, epc
    addi    t4, t4, 4
    csrw    epc, t4
    eret
