; =============================================================================
; Nucleus example: first program for the board, loaded over the UART.
;   make load PORT=/dev/ttyUSB1 PROG=sw/examples/hello_serial.s
; Prints the ISA identity read from CSRs, then echoes every key you type
; (upper-cased) and counts the bytes. Linked for TCM (0x1000_0000).
; =============================================================================

.equ UART0_TX,     0xF0000000
.equ UART0_RX,     0xF0000004
.equ UART0_STATUS, 0xF0000008

.text
.global _start
_start:
    la      a0, msg_hello
    call    puts
    la      a0, msg_isa
    call    puts
    csrr    a0, isa_id
    call    puthex32
    la      a0, msg_ext
    call    puts
    csrr    a0, ext_mask
    call    puthex32
    la      a0, msg_impl
    call    puts
    csrr    a0, impl_id
    call    puthex32
    la      a0, msg_cyc
    call    puts
    rdcycle a0
    call    puthex32
    la      a0, msg_echo
    call    puts

    li      s0, 0                    ; bytes echoed
echo:
    li      t0, UART0_STATUS
1:
    lw      t1, 0(t0)
    andi    t1, t1, 2                ; RX_VALID
    beqz    t1, 1b
    li      t0, UART0_RX
    lw      a0, 0(t0)
    andi    a0, a0, 0xFF
    addi    s0, s0, 1
    ; upper-case a..z with a branch-free compare: (c - 'a') <u 26
    addi    t2, a0, -97
    sltiu   t2, t2, 26
    slli    t2, t2, 5
    sub     a0, a0, t2
    call    putc
    li      t0, 13
    bne     a0, t0, echo
    li      a0, 10
    call    putc
    j       echo

putc:
    li      t0, UART0_STATUS
1:
    lw      t1, 0(t0)
    andi    t1, t1, 1                ; TX_READY
    beqz    t1, 1b
    li      t0, UART0_TX
    sw      a0, 0(t0)
    ret

puts:
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s1, 8(sp)
    mv      s1, a0
1:
    lbu     a0, 0(s1)
    beqz    a0, 2f
    call    putc
    addi    s1, s1, 1
    j       1b
2:
    lw      s1, 8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret

puthex32:
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s1, 8(sp)
    sw      s2, 4(sp)
    mv      s1, a0
    li      s2, 28
1:
    srl     a0, s1, s2
    andi    a0, a0, 0xF
    li      t0, 10
    bltu    a0, t0, 2f
    addi    a0, a0, 7                ; 'A' - '0' - 10
2:
    addi    a0, a0, 48
    call    putc
    addi    s2, s2, -4
    bgez    s2, 1b
    lw      s2, 4(sp)
    lw      s1, 8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret

.rodata
msg_hello: .asciz "\nHello from Nucleus - a 32-bit SoC running the Manuscript-32 ISA\n"
msg_isa:   .asciz "  ISA_ID   = 0x"
msg_ext:   .asciz "\n  EXT_MASK = 0x"
msg_impl:  .asciz "\n  IMPL_ID  = 0x"
msg_cyc:   .asciz "\n  cycle    = 0x"
msg_echo:  .asciz "\nType something (echoed in upper case):\n"
