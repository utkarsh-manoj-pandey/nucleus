; =============================================================================
; Nucleus 32-bit CPU SoC - Vectored CLIC Mode-1 Trap Table & 144-byte Context Frame
; Implements exact MS32 EABI 36-word (144-byte) trap prologue/epilogue compatible
; with Plasma RTOS preemption and nested CLIC priority dispatch.
; =============================================================================

.weak nucleus_sync_trap_handler
.weak nucleus_irq_handler

.section .text.vectors
.align 4
.global nucleus_trap_vector_base
nucleus_trap_vector_base:
    ; Offset 0x00: Synchronous Exceptions & Traps
    j       nucleus_sync_trap_entry
    .space  60, 0

    ; Offset 0x40..0xBC: CLIC Mode-1 Vector Jump Table IRQ0 .. IRQ31
    ; Formula in ms32_core: vtbase_aligned + ((16 + irq_id) * 4)
    j       nucleus_irq0_timer
    j       nucleus_irq1_sw
    j       nucleus_irq2_uart0
    j       nucleus_irq3_gpio
    j       nucleus_irq4_spi0
    j       nucleus_irq5_i2c0
    j       nucleus_irq6_dma0
    j       nucleus_irq7_hil
    j       nucleus_irq8_wdt
    j       nucleus_irq9_pwm
    j       nucleus_irq_generic      ; IRQ10
    j       nucleus_irq_generic      ; IRQ11
    j       nucleus_irq_generic      ; IRQ12
    j       nucleus_irq_generic      ; IRQ13
    j       nucleus_irq_generic      ; IRQ14
    j       nucleus_irq_generic      ; IRQ15

.macro SAVE_CONTEXT_FRAME
    addi    sp, sp, -144
    sw      ra,    8(sp)
    sw      gp,   16(sp)
    sw      tp,   20(sp)
    sw      t0,   24(sp)
    sw      t1,   28(sp)
    sw      t2,   32(sp)
    sw      fp,   36(sp)
    sw      s1,   40(sp)
    sw      a0,   44(sp)
    sw      a1,   48(sp)
    sw      a2,   52(sp)
    sw      a3,   56(sp)
    sw      a4,   60(sp)
    sw      a5,   64(sp)
    sw      s2,   68(sp)
    sw      s3,   72(sp)
    sw      s4,   76(sp)
    sw      s5,   80(sp)
    sw      s6,   84(sp)
    sw      s7,   88(sp)
    sw      s8,   92(sp)
    sw      s9,   96(sp)
    sw      t3,  100(sp)
    sw      t4,  104(sp)
    sw      t5,  108(sp)
    sw      t6,  112(sp)
    sw      t7,  116(sp)
    sw      t8,  120(sp)
    sw      s10, 124(sp)
    sw      t9,  128(sp)
    csrr    t0, epc
    csrr    t1, epsw
    csrr    t2, usp
    sw      t0,    0(sp)
    sw      t1,    4(sp)
    sw      t2,   12(sp)
    mfacclo t0
    mfacchi t1
    sw      t0,  132(sp)
    sw      t1,  136(sp)
.endm

.macro RESTORE_CONTEXT_FRAME
    lw      t0,  132(sp)
    lw      t1,  136(sp)
    mtacclo t0
    mtacchi t1
    lw      t0,    0(sp)
    lw      t1,    4(sp)
    lw      t2,   12(sp)
    csrw    epc, t0
    csrw    epsw, t1
    csrw    usp, t2
    lw      ra,    8(sp)
    lw      gp,   16(sp)
    lw      tp,   20(sp)
    lw      t0,   24(sp)
    lw      t1,   28(sp)
    lw      t2,   32(sp)
    lw      fp,   36(sp)
    lw      s1,   40(sp)
    lw      a0,   44(sp)
    lw      a1,   48(sp)
    lw      a2,   52(sp)
    lw      a3,   56(sp)
    lw      a4,   60(sp)
    lw      a5,   64(sp)
    lw      s2,   68(sp)
    lw      s3,   72(sp)
    lw      s4,   76(sp)
    lw      s5,   80(sp)
    lw      s6,   84(sp)
    lw      s7,   88(sp)
    lw      s8,   92(sp)
    lw      s9,   96(sp)
    lw      t3,  100(sp)
    lw      t4,  104(sp)
    lw      t5,  108(sp)
    lw      t6,  112(sp)
    lw      t7,  116(sp)
    lw      t8,  120(sp)
    lw      s10, 124(sp)
    lw      t9,  128(sp)
    addi    sp, sp, 144
.endm

nucleus_sync_trap_entry:
    SAVE_CONTEXT_FRAME
    csrr    a0, ecause
    csrr    a1, etval
    mv      a2, sp
    call    nucleus_sync_trap_handler
    RESTORE_CONTEXT_FRAME
    eret

nucleus_irq0_timer:
nucleus_irq1_sw:
nucleus_irq2_uart0:
nucleus_irq3_gpio:
nucleus_irq4_spi0:
nucleus_irq5_i2c0:
nucleus_irq6_dma0:
nucleus_irq7_hil:
nucleus_irq8_wdt:
nucleus_irq9_pwm:
nucleus_irq_generic:
    SAVE_CONTEXT_FRAME
    csrr    a0, irq_ack
    call    nucleus_irq_handler
    RESTORE_CONTEXT_FRAME
    eret

nucleus_sync_trap_handler:
    li      a0, 99
    li      t0, 0xF0000FFC
    sw      a0, 0(t0)
    halt

nucleus_irq_handler:
    ret
