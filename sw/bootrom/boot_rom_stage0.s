; =============================================================================
; Nucleus 32-bit CPU SoC - Production Stage-0 Boot ROM (PC = 0x0000_0000)
; Target: Sipeed Tang Primer 25K Dock (GW5A-LV25) & Portable FPGA Boards
; Security & Reliability Flow:
;   1. Configures UART0 BAUD_DIV dynamically from SYSCTRL.CLK_FREQ_HZ / 115200
;   2. Reports SYSCTRL.BOARD_ID in hex over UART0
;   3. Validates Primary SPI Flash Image @ 0x3020_0000 ("MS32" header, ITCM
;      destination bounds, word-aligned entry, AND full IEEE 802.3 CRC-32)
;   4. Automatically falls back to Golden Recovery @ 0x3030_0000 on header,
;      bounds, or CRC-32 failure
;   5. Relocates verified payload to ITCM (0x1000_0000), fences, & boots entry
; =============================================================================

.equ UART0_TX,         0xF0000000
.equ UART0_STATUS,     0xF0000008
.equ UART0_BAUD_DIV,   0xF000000C
.equ SYSCTRL_BOARD_ID, 0xF000F000
.equ SYSCTRL_CLK_HZ,   0xF000F004
.equ FLASH_PRIMARY,    0x30200000
.equ FLASH_RECOVERY,   0x30300000
.equ MAGIC_MS32,       0x3233534D    ; Little-endian bytes "MS32"
.equ ITCM_BASE,        0x10000000
.equ ITCM_END,         0x10018000    ; 96 KB ceiling
.equ MAX_ITCM_BYTES,   0x00018000
.equ CRC32_POLY_REV,   0xEDB88320

.text
.global _start

_start:
    li      sp, ITCM_END
    csrw    ksp, sp

    ; Compute BAUD_DIV = CLK_FREQ_HZ / 115200
    li      t0, SYSCTRL_CLK_HZ
    lw      t1, 0(t0)
    li      t2, 115200
    divu    t3, t1, t2
    li      t0, UART0_BAUD_DIV
    sw      t3, 0(t0)

    la      a0, msg_banner
    call    uart_puts
    li      t0, SYSCTRL_BOARD_ID
    lw      a0, 0(t0)
    call    uart_puthex8
    la      a0, msg_nl
    call    uart_puts

    ; Check Primary MS32X image @ 0x3020_0000 (header + bounds + CRC-32)
    li      s0, FLASH_PRIMARY
    call    try_boot_ms32x

    ; Fallback to Golden Recovery Image @ 0x3030_0000
    la      a0, msg_fallback
    call    uart_puts
    li      s0, FLASH_RECOVERY
    call    try_boot_ms32x

    ; No valid flash image found -> safe deterministic halt
    la      a0, msg_no_img
    call    uart_puts
    li      a0, 1
    halt

; s0 = flash base pointing to MS32X 24-byte header:
;   [0x00] magic ("MS32"), [0x04] version, [0x08] entry_addr,
;   [0x0C] load_addr, [0x10] payload_size, [0x14] crc32
try_boot_ms32x:
    addi    sp, sp, -16
    sw      ra, 12(sp)

    lw      t0, 0(s0)
    li      t1, MAGIC_MS32
    bne     t0, t1, 5f

    lw      s1, 8(s0)                ; entry_addr
    lw      s2, 12(s0)               ; load_addr
    lw      s3, 16(s0)               ; payload_size (bytes)
    lw      s4, 20(s0)               ; expected IEEE 802.3 CRC-32

    beqz    s3, 5f
    li      t2, MAX_ITCM_BYTES
    bgtu    s3, t2, 5f

    ; Destination RAM bounds guard: ITCM_BASE <= load_addr < load_end <= ITCM_END
    li      t0, ITCM_BASE
    bltu    s2, t0, 5f
    add     t1, s2, s3
    bltu    t1, s2, 5f               ; arithmetic overflow check
    li      t0, ITCM_END
    bgtu    t1, t0, 5f

    ; Entry point alignment & containment guard
    andi    t2, s1, 3
    bnez    t2, 5f
    bltu    s1, s2, 5f
    bgeu    s1, t1, 5f

    ; Compute IEEE 802.3 CRC-32 over [s0 + 24 .. s0 + 24 + s3)
    addi    t0, s0, 24               ; byte cursor
    mv      t1, s3                   ; byte count
    li      t2, 0xFFFFFFFF           ; initial CRC
    li      t4, CRC32_POLY_REV
1:
    beqz    t1, 3f
    lbu     t3, 0(t0)
    xor     t2, t2, t3
    li      t5, 8
2:
    andi    t3, t2, 1
    srli    t2, t2, 1
    beqz    t3, 6f
    xor     t2, t2, t4
6:
    addi    t5, t5, -1
    bnez    t5, 2b
    addi    t0, t0, 1
    addi    t1, t1, -1
    j       1b
3:
    nor     t2, t2, zero             ; final inversion (~crc)
    bne     t2, s4, 5f

    ; CRC-32 verified -> relocate words from XIP Flash into ITCM
    addi    t0, s0, 24
    mv      t1, s2
    addi    t2, s3, 3
    srli    t2, t2, 2
4:
    beqz    t2, 7f
    lw      t3, 0(t0)
    sw      t3, 0(t1)
    addi    t0, t0, 4
    addi    t1, t1, 4
    addi    t2, t2, -1
    j       4b
7:
    fence   iorw, iorw
    fence.i

    la      a0, msg_booting
    call    uart_puts
    jalr    ra, 0(s1)
    halt
5:
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret

uart_putc:
    li      t0, UART0_TX
    li      t2, UART0_STATUS
1:
    lw      t3, 0(t2)
    andi    t3, t3, 1
    beqz    t3, 1b
    sw      a0, 0(t0)
    ret

uart_puthex8:
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s5, 8(sp)
    mv      s5, a0
    srli    a0, s5, 4
    andi    a0, a0, 0xF
    call    1f
    andi    a0, s5, 0xF
    call    1f
    lw      s5, 8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret
1:
    li      t0, 10
    bltu    a0, t0, 2f
    addi    a0, a0, 55               ; 'A' - 10
    j       uart_putc
2:
    addi    a0, a0, 48               ; '0'
    j       uart_putc

uart_puts:
    li      t0, UART0_TX
    li      t2, UART0_STATUS
1:
    lbu     t1, 0(a0)
    beqz    t1, 3f
2:
    lw      t3, 0(t2)
    andi    t3, t3, 1                ; TX_READY bit
    beqz    t3, 2b
    sw      t1, 0(t0)
    addi    a0, a0, 1
    j       1b
3:
    ret

.rodata
msg_banner:   .asciz "\n[NUCLEUS] MS32IMAB_Zfx SoC Stage-0 Boot ROM v1.1 Board=0x"
msg_nl:       .asciz "\n"
msg_fallback: .asciz "[NUCLEUS] Primary XIP empty; trying Recovery @ 0x30300000\n"
msg_booting:  .asciz "[NUCLEUS] Verified MS32X image -> Jumping to ITCM\n"
msg_no_img:   .asciz "[NUCLEUS] No bootable MS32X image in SPI Flash; halting.\n"
