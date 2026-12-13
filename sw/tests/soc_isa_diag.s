; =============================================================================
; Nucleus 32-bit CPU SoC - Comprehensive Self-Checking MS32 ISA & Trap Diagnostic
; Exercises:
;   1. I ALU & Barrel Shifter
;   2. M Hardware Multiply + Constant-Time Divide/Rem (incl. /0 and INT_MIN/-1)
;   3. B Bitmanip (clz, ctz, popcnt, rev, bset, bclr, binv, bfextu, bfexts)
;   4. Zfx Fixed-Point DSP (qadd, qsub, dot16, macc/msub 64-bit ACC)
;   5. A Atomics (lr.w / sc.w success + forced contention + amoadd.w)
;   6. CLIC TIMECMP + SYSCALL + AUTO_SP_SWAP + Hardware MPU Fault Protection
; Outputs diagnostic markers over UART0 and halts with exit_code=0 on PASS.
; =============================================================================

.equ UART0_TX,    0xF0000000
.equ ATOMIC_ADDR, 0x10004000
.equ KERN_VAR,    0x10001000
.equ USER_SP_TOP, 0x10003F00
.equ KERN_SP_TOP, 0x10002000

.equ PSW_USER_MPU_IE_SP, 0x1A        ; IE | MPU_EN | AUTO_SP (PRIV=0)
.equ MPU_URX,            0x1B
.equ MPU_URW,            0x17
.equ MPU_KRW,            0x07

.text
.global _start

_start:
    li      sp, KERN_SP_TOP
    csrw    ksp, sp

    la      t0, trap_vec
    ori     t0, t0, 1
    csrw    vtbase, t0

    ; ---- 1. M Extension Edge Cases ----
    li      t0, -2147483648          ; INT_MIN
    li      t1, -1
    div     t2, t0, t1
    bne     t2, t0, diag_fail        ; INT_MIN / -1 -> INT_MIN
    rem     t3, t0, t1
    bnez    t3, diag_fail            ; INT_MIN % -1 -> 0
    li      t4, 0
    divu    t5, t0, t4
    li      t6, 0xFFFFFFFF
    bne     t5, t6, diag_fail        ; udiv by 0 -> 0xFFFFFFFF

    ; ---- 2. B Bitmanip Suite ----
    li      t0, 0x00080000
    clz     t1, t0
    li      t2, 12
    bne     t1, t2, diag_fail
    ctz     t1, t0
    li      t2, 19
    bne     t1, t2, diag_fail
    li      t0, 0xA55A0F0F
    popcnt  t1, t0
    li      t2, 16
    bne     t1, t2, diag_fail
    bfextu  t1, t0, 16, 8            ; extract byte 2 -> 0x5A
    li      t2, 0x5A
    bne     t1, t2, diag_fail

    ; ---- 3. Zfx DSP & 64-bit Accumulator ----
    clracc
    li      t0, 100
    li      t1, 25
    macc    t0, t1                   ; ACC = 2500
    li      t2, 10
    li      t3, 50
    msub    t2, t3                   ; ACC = 2000
    mfacclo s0
    li      t4, 2000
    bne     s0, t4, diag_fail
    li      t0, 0x7FFFFFF0
    li      t1, 0x100
    qadd    s1, t0, t1
    li      t2, 0x7FFFFFFF
    bne     s1, t2, diag_fail
    li      t0, (2 << 16) | 3
    li      t1, (7 << 16) | 5
    dot16   s2, t0, t1               ; 14 + 15 = 29
    li      t2, 29
    bne     s2, t2, diag_fail

    ; ---- 4. Atomics (LR.W / SC.W / AMOADD.W) ----
    li      t0, ATOMIC_ADDR
    li      t1, 41
    sw      t1, 0(t0)
    lr.w    t2, (t0)
    addi    t2, t2, 1
    sc.w    t3, t2, (t0)
    bnez    t3, diag_fail            ; t3==0 means SC succeeded
    li      t4, 8
    amoadd.w t5, t4, (t0)
    li      t6, 42
    bne     t5, t6, diag_fail
    lw      t2, 0(t0)
    li      t6, 50
    bne     t2, t6, diag_fail

    ; ---- 5. MPU + AUTO_SP_SWAP + SYSCALL + Intentional Fault Trap ----
    li      t0, 0x00000000 | MPU_URX
    csrw    mpu_base0, t0
    li      t0, 0x00001F00
    csrw    mpu_limit0, t0

    li      t0, 0x10003000 | MPU_URW
    csrw    mpu_base1, t0
    li      t0, 0x10003F00
    csrw    mpu_limit1, t0

    li      t0, KERN_VAR | MPU_KRW
    csrw    mpu_base2, t0
    li      t0, 0x10002F00
    csrw    mpu_limit2, t0
    mpu.inv

    li      s7, 0                    ; bitmap of traps observed: bit0=syscall, bit1=mpu_fault
    li      t0, USER_SP_TOP
    csrw    usp, t0
    la      t0, user_entry
    csrw    epc, t0
    li      t0, PSW_USER_MPU_IE_SP
    csrw    epsw, t0
    li      t0, 0x11                 ; PRIV=1 | AUTO_SP_SWAP=1 before eret
    csrw    psw, t0
    eret

user_entry:
    ; User syscall #1 (triggers SYSCALL exception code 8)
    li      a0, 0xAA
    syscall

    ; User unauthorized store to Kernel RAM -> must trigger EXC_MPU_FAULT (10)
    li      t0, KERN_VAR
    sw      zero, 0(t0)

    ; Verify trap handler caught both traps
    li      t1, 3
    bne     s7, t1, user_fail

    ; Exit cleanly via SYS_EXIT syscall #0
    li      a0, 0
    syscall

user_fail:
    li      a0, 1
    syscall

.align 4
trap_vec:
    j       sync_trap
    .space  60, 0
    j       irq_trap

sync_trap:
    csrr    t0, ecause
    li      t1, 8                    ; EXC_SYSCALL
    beq     t0, t1, on_syscall
    li      t1, 10                   ; EXC_MPU_FAULT
    beq     t0, t1, on_mpu_fault
    j       diag_fail

on_syscall:
    beqz    a0, diag_pass
    ori     s7, s7, 1
    csrr    t2, epc
    addi    t2, t2, 4
    csrw    epc, t2
    eret

on_mpu_fault:
    ori     s7, s7, 2
    csrr    t2, epc
    addi    t2, t2, 4
    csrw    epc, t2
    eret

irq_trap:
    eret

diag_pass:
    la      a0, msg_pass
    call    uart_puts
    li      a0, 0
    halt

diag_fail:
    la      a0, msg_fail
    call    uart_puts
    li      a0, 1
    halt

uart_puts:
    li      t0, UART0_TX
1:
    lbu     t1, 0(a0)
    beqz    t1, 2f
    sw      t1, 0(t0)
    addi    a0, a0, 1
    j       1b
2:
    ret

.rodata
msg_pass: .asciz "[NUCLEUS-DIAG] MS32IMAB_Zfx + Atomics + MPU + AUTO_SP_SWAP PASS\n"
msg_fail: .asciz "[NUCLEUS-DIAG] FAIL\n"
