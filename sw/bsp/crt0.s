; =============================================================================
; Nucleus 32-bit CPU SoC - Industrial Startup Code (crt0.s)
; Compatible with bare-metal firmware & Plasma RTOS (/home/utkarsh/plasma)
; Configures Stack, KSP, .bss zeroing, CLIC Mode-1 VTBASE, & calls main(hart_id)
; =============================================================================

.extern __kernel_stack_top
.extern _bss_start
.extern _bss_end
.extern nucleus_trap_vector_base
.extern main

.section .text.boot
.global _start

_start:
    la      sp, __kernel_stack_top
    csrw    ksp, sp

    ; Install Vectored CLIC Mode-1 Base (bit[0] = 1)
    la      t0, nucleus_trap_vector_base
    ori     t0, t0, 1
    csrw    vtbase, t0

    ; Enable AUTO_SP_SWAP + Kernel Mode clean PSW (interrupts masked until main)
    li      t0, 0x00000011           ; PRIV=1 | AUTO_SP_SWAP=1
    csrw    psw, t0

    ; Zero-initialize .bss section (word-aligned)
    la      t0, _bss_start
    la      t1, _bss_end
1:
    bgeu    t0, t1, 2f
    sw      zero, 0(t0)
    addi    t0, t0, 4
    j       1b
2:
    fence   iorw, iorw
    fence.i

    ; Pass hart_id / board_id in a0 to C entry `int main(uint32_t hart_id)`
    csrr    a0, hart_id
    call    main

    ; Write SIM_EXIT & cleanly halt on return
    li      t0, 0xF0000FFC
    sw      a0, 0(t0)
    halt
