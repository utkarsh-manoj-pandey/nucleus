; =============================================================================
; Nucleus directed test: 8-region base+limit MPU (section 8)
; User-mode isolation (R/W/X/USER), lowest-index priority, Kernel enforcement
; (KMPU_EN) with BG_KERN_RWX, LOCK, MPU_CFG fault logging and misalign priority.
; =============================================================================

.equ KSTACK,   0x10008000
.equ USTACK,   0x10006000
.equ SECRET,   0x10001000       ; kernel-only page
.equ UDATA,    0x10005000       ; user RW
.equ URODATA,  0x10005800       ; user R-only guard page inside UDATA region

.text
.global _start
_start:
    li      sp, KSTACK
    csrw    ksp, sp
    la      t0, trap_handler
    csrw    vtbase, t0

    ; Region 0 (highest priority): user read-only guard page inside region 2
    li      t0, URODATA | 0x13          ; EN|R|USER
    csrw    mpu_base0, t0
    li      t0, URODATA
    csrw    mpu_limit0, t0
    ; Region 1: code + rodata, user R/X
    li      t0, 0x00000000 | 0x1B       ; EN|R|X|USER
    csrw    mpu_base1, t0
    li      t0, 0x00000F00
    csrw    mpu_limit1, t0
    ; Region 2: user data and stack 0x10005000..0x10006FFF, user R/W
    li      t0, UDATA | 0x17            ; EN|R|W|USER
    csrw    mpu_base2, t0
    li      t0, 0x10006F00
    csrw    mpu_limit2, t0
    ; Region 3: kernel secret, no USER
    li      t0, SECRET | 0x07           ; EN|R|W
    csrw    mpu_base3, t0
    li      t0, SECRET
    csrw    mpu_limit3, t0
    mpu.inv

    li      t0, SECRET
    li      t1, 0x5EC12E7
    sw      t1, 0(t0)                   ; kernel without KMPU_EN: allowed

    ; ---- Drop to User mode with MPU_EN -------------------------------------------
    li      t0, USTACK
    csrw    usp, t0
    la      t0, user_code
    csrw    epc, t0
    li      t0, 0x18                    ; EPSW: User, MPU_EN, AUTO_SP
    csrw    epsw, t0
    eret

kernel_resume:
    csrr    s1, mpu_cfg
    ; ---- Kernel enforcement: KMPU_EN with and without background RWX -------------
    li      t0, 0x10000 | 8
    csrw    mpu_cfg, t0                 ; BG_KERN_RWX = 1
    li      t0, 0x20
    csrs    psw, t0                     ; KMPU_EN = 1
    li      t0, 0x10003000
    lw      t1, 0(t0)                   ; unmatched -> background RWX allows
    li      t0, URODATA
    sw      t1, 0(t0)                   ; region 0 has no W -> EXC_MPU_FAULT
    csrr    s1, mpu_cfg
    li      t0, 8
    csrw    mpu_cfg, t0                 ; BG_KERN_RWX = 0
    li      t0, 0x10003000
    lw      t1, 0(t0)                   ; unmatched, no background -> fault (region 0xF)
    csrr    s1, mpu_cfg
    li      t0, 0x20
    csrc    psw, t0                     ; KMPU_EN = 0

    ; ---- LOCK: program limit first, then lock; later writes are ignored ----------
    li      t0, 0x10007000
    csrw    mpu_limit4, t0
    li      t0, 0x10007000 | 0x43       ; EN|R|LOCK
    csrw    mpu_base4, t0
    csrw    mpu_base4, zero
    csrw    mpu_limit4, zero
    csrr    s1, mpu_base4
    csrr    s1, mpu_limit4
    li      a0, 0
    halt

user_code:
    li      t0, UDATA
    li      t1, 0x1234
    sw      t1, 0(t0)                   ; allowed (region 2)
    lw      t2, 0(t0)
    li      t0, URODATA
    lw      t2, 0(t0)                   ; allowed (region 0 R)
    sw      t1, 0(t0)                   ; region 0 overrides region 2: W denied
    li      t0, SECRET
    lw      t2, 0(t0)                   ; no USER -> EXC_MPU_FAULT, secret not leaked
    sw      t1, 0(t0)                   ; no USER -> EXC_MPU_FAULT
    li      t0, 0x10003000
    lw      t2, 0(t0)                   ; no region matches -> fault, region 0xF
    li      t0, SECRET + 1
    lw      t2, 0(t0)                   ; misaligned beats MPU (priority 8 before 9)
    li      t0, 0xF0000000
    sw      t1, 0(t0)                   ; MMIO not mapped for user -> fault
    la      t0, UDATA
    jalr    ra, 0(t0)                   ; execute from non-X data -> fetch fault
    csrr    t2, cycle
    syscall 99

.align 4
trap_handler:
    csrr    t5, ecause
    csrr    t6, etval
    csrr    t3, mpu_cfg
    li      t4, 99
    bne     t6, t4, 1f
    la      t4, kernel_resume
    csrw    epc, t4
    li      t4, 0x11
    csrw    epsw, t4
    eret
1:
    csrr    t4, epc
    bne     t4, t6, 2f                  ; instruction-fetch fault: epc == etval
    csrw    epc, ra                     ; return to the caller instead
    eret
2:
    addi    t4, t4, 4
    csrw    epc, t4
    eret
