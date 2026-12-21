; =============================================================================
; Nucleus 32-bit CPU SoC - Stage-0 Boot ROM v2.0 (reset PC = 0x0000_0000)
; Target: Sipeed Tang Primer 25K Dock (GW5A-LV25) and any board running Nucleus
;
; Boot flow
;   1. BAUD_DIV = SYSCTRL.CLK_FREQ_HZ / 115200; TCM size from SYSCTRL.SOC_CAPABILITY
;      (falls back to 64 KB on platforms without SYSCTRL capability, e.g. the ISS).
;   2. Banner + board ID on UART0.
;   3. SERIAL BOOT if the user holds S2 (GPIO[0]) or a byte is already waiting in
;      the UART RX FIFO (the host loader spams a sync byte while you press reset).
;   4. Otherwise: primary SPI flash image @ 0x3020_0000, then golden recovery image
;      @ 0x3030_0000. Each must pass: "MS32" magic, TCM bounds (overflow-safe),
;      word-aligned entry inside the image, and a full IEEE 802.3 CRC-32.
;   5. No valid flash image: fall into SERIAL BOOT (wait for an image forever).
;
; Serial protocol (scripts/nucleus_load.py): the host sends any number of sync
; bytes, then a standard MS32X container (24-byte header + payload). The ROM finds
; the "MS32" magic in the byte stream, checks the header bounds BEFORE writing any
; byte, streams the payload straight into TCM, verifies the CRC-32 and replies
;   "OK <crc>\n" then jumps, or "ERR <code>\n" and waits for the next image.
; =============================================================================

.equ UART0_TX,         0xF0000000
.equ UART0_RX,         0xF0000004
.equ UART0_STATUS,     0xF0000008
.equ UART0_BAUD_DIV,   0xF000000C
.equ GPIO_DATA_IN,     0xF0001000
.equ SYSCTRL_BOARD_ID, 0xF000F000
.equ SYSCTRL_CLK_HZ,   0xF000F004
.equ SYSCTRL_CAP,      0xF000F010
.equ FLASH_PRIMARY,    0x30200000
.equ FLASH_RECOVERY,   0x30300000
.equ MAGIC_MS32,       0x3233534D    ; little-endian bytes "MS32"
.equ TCM_BASE,         0x10000000
.equ CRC32_POLY_REV,   0xEDB88320

; Register conventions across the ROM:
;   s5 = TCM end address (exclusive), s6..s9 = header fields of the image in flight
;   s1 = entry, s2 = load address, s3 = payload size, s4 = expected CRC-32

.text
.global _start
_start:
    ; ---- TCM size: SOC_CAPABILITY[5:0] = TCM_KB / 4 ------------------------------
    li      t0, SYSCTRL_CAP
    lw      t1, 0(t0)
    andi    t1, t1, 0x3F
    bnez    t1, 1f
    li      t1, 16                   ; no capability word: assume 64 KB
1:
    slli    t1, t1, 12               ; (KB/4) * 4096 bytes
    li      s5, TCM_BASE
    add     s5, s5, t1
    mv      sp, s5
    csrw    ksp, sp

    ; ---- UART0 = 115200 8N1 ----------------------------------------------------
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

    ; ---- Serial boot requested? (S2 held, or host already sending) --------------
    li      t0, GPIO_DATA_IN
    lw      t1, 0(t0)
    andi    t1, t1, 1
    bnez    t1, serial_boot
    li      t0, UART0_STATUS
    lw      t1, 0(t0)
    andi    t1, t1, 2                ; RX_VALID
    bnez    t1, serial_boot

    ; ---- SPI flash: primary, then golden recovery ------------------------------
    li      s0, FLASH_PRIMARY
    call    try_boot_flash
    la      a0, msg_fallback
    call    uart_puts
    li      s0, FLASH_RECOVERY
    call    try_boot_flash
    la      a0, msg_no_img
    call    uart_puts

; =============================================================================
; Serial boot: never returns except by jumping into a verified image
; =============================================================================
serial_boot:
    la      a0, msg_serial
    call    uart_puts
sb_wait_magic:
    li      s0, 0                    ; 4-byte sliding window over the stream
sb_scan:
    call    uart_getc
    srli    s0, s0, 8
    slli    a0, a0, 24
    or      s0, s0, a0
    li      t0, MAGIC_MS32
    bne     s0, t0, sb_scan

    call    uart_getw                ; version
    call    uart_getw
    mv      s1, a0                   ; entry
    call    uart_getw
    mv      s2, a0                   ; load address
    call    uart_getw
    mv      s3, a0                   ; payload size
    call    uart_getw
    mv      s4, a0                   ; CRC-32

    call    check_header             ; a0 = 0 if the header is acceptable
    beqz    a0, 1f
    li      a0, 1                    ; ERR 1: header rejected (bounds/alignment)
    j       sb_error
1:
    ; Stream the payload straight into TCM
    mv      s6, s2
    mv      s7, s3
2:
    beqz    s7, 3f
    call    uart_getc
    sb      a0, 0(s6)
    addi    s6, s6, 1
    addi    s7, s7, -1
    j       2b
3:
    mv      a0, s2
    mv      a1, s3
    call    crc32
    mv      s8, a0
    beq     a0, s4, 4f
    li      a0, 2                    ; ERR 2: CRC-32 mismatch
    j       sb_error
4:
    la      a0, msg_ok
    call    uart_puts
    mv      a0, s8
    call    uart_puthex32
    la      a0, msg_nl
    call    uart_puts
    j       boot_image

sb_error:
    mv      s8, a0
    la      a0, msg_err
    call    uart_puts
    mv      a0, s8
    call    uart_puthex8
    la      a0, msg_nl
    call    uart_puts
    j       sb_wait_magic

; =============================================================================
; try_boot_flash(s0 = MS32X header in XIP flash): returns only if the image is bad
; =============================================================================
try_boot_flash:
    addi    sp, sp, -16
    sw      ra, 12(sp)
    lw      t0, 0(s0)
    li      t1, MAGIC_MS32
    bne     t0, t1, 9f
    lw      s1, 8(s0)                ; entry
    lw      s2, 12(s0)               ; load address
    lw      s3, 16(s0)               ; payload size
    lw      s4, 20(s0)               ; CRC-32
    call    check_header
    bnez    a0, 9f
    addi    a0, s0, 24
    mv      a1, s3
    call    crc32
    bne     a0, s4, 9f
    ; Verified: copy to TCM word by word (XIP reads are word-sized)
    addi    t0, s0, 24
    mv      t1, s2
    addi    t2, s3, 3
    srli    t2, t2, 2
1:
    beqz    t2, 2f
    lw      t3, 0(t0)
    sw      t3, 0(t1)
    addi    t0, t0, 4
    addi    t1, t1, 4
    addi    t2, t2, -1
    j       1b
2:
    la      a0, msg_booting
    call    uart_puts
    j       boot_image
9:
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret

; =============================================================================
; boot_image: s1 = verified entry point. Orders memory, syncs I-fetch, jumps.
; =============================================================================
boot_image:
    fence   iorw, iorw
    fence.i
    mv      sp, s5
    jalr    ra, 0(s1)
    halt                             ; image returned: halt with its a0 as exit code

; =============================================================================
; check_header: s1 entry, s2 load, s3 size, s5 TCM end -> a0 = 0 ok, 1 bad
;   TCM_BASE <= load, load + size <= TCM end (no wrap), size != 0,
;   entry word-aligned and inside [load, load + size)
; =============================================================================
check_header:
    li      a0, 1
    beqz    s3, 1f
    li      t0, TCM_BASE
    bltu    s2, t0, 1f
    add     t1, s2, s3
    bltu    t1, s2, 1f               ; 32-bit wrap
    bgtu    t1, s5, 1f
    andi    t2, s1, 3
    bnez    t2, 1f
    bltu    s1, s2, 1f
    bgeu    s1, t1, 1f
    li      a0, 0
1:
    ret

; =============================================================================
; crc32(a0 = buffer, a1 = length) -> a0 = IEEE 802.3 CRC-32 (reflected, ~init, ~out)
; =============================================================================
crc32:
    li      t2, 0xFFFFFFFF
    li      t4, CRC32_POLY_REV
1:
    beqz    a1, 4f
    lbu     t3, 0(a0)
    xor     t2, t2, t3
    li      t5, 8
2:
    andi    t3, t2, 1
    srli    t2, t2, 1
    beqz    t3, 3f
    xor     t2, t2, t4
3:
    addi    t5, t5, -1
    bnez    t5, 2b
    addi    a0, a0, 1
    addi    a1, a1, -1
    j       1b
4:
    nor     a0, t2, zero
    ret

; =============================================================================
; UART helpers (polled; MMIO accessed with 32-bit lw/sw only, per C-12)
; =============================================================================
uart_getc:                           ; -> a0 = next received byte (blocks)
    li      t0, UART0_STATUS
1:
    lw      t1, 0(t0)
    andi    t1, t1, 2
    beqz    t1, 1b
    li      t0, UART0_RX
    lw      a0, 0(t0)
    andi    a0, a0, 0xFF
    ret

uart_getw:                           ; -> a0 = next little-endian 32-bit word
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s9, 8(sp)
    li      s9, 0
    call    uart_getc
    or      s9, s9, a0
    call    uart_getc
    slli    a0, a0, 8
    or      s9, s9, a0
    call    uart_getc
    slli    a0, a0, 16
    or      s9, s9, a0
    call    uart_getc
    slli    a0, a0, 24
    or      a0, s9, a0
    lw      s9, 8(sp)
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

uart_puthex32:
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s9, 8(sp)
    mv      s9, a0
    srli    a0, s9, 24
    call    uart_puthex8
    srli    a0, s9, 16
    call    uart_puthex8
    srli    a0, s9, 8
    call    uart_puthex8
    mv      a0, s9
    call    uart_puthex8
    lw      s9, 8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret

uart_puthex8:
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s10, 8(sp)
    andi    s10, a0, 0xFF
    srli    a0, s10, 4
    call    1f
    andi    a0, s10, 0xF
    call    1f
    lw      s10, 8(sp)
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
    andi    t3, t3, 1                ; TX_READY
    beqz    t3, 2b
    sw      t1, 0(t0)
    addi    a0, a0, 1
    j       1b
3:
    ret

.rodata
msg_banner:   .asciz "\n[NUCLEUS] MS32 v1.0.1 SoC Stage-0 Boot ROM v2.0 Board=0x"
msg_nl:       .asciz "\n"
msg_fallback: .asciz "[NUCLEUS] Primary flash image invalid; trying recovery @ 0x30300000\n"
msg_booting:  .asciz "[NUCLEUS] Verified flash image -> jumping to TCM\n"
msg_no_img:   .asciz "[NUCLEUS] No bootable MS32X image in SPI flash.\n"
msg_serial:   .asciz "[NUCLEUS] SERIAL BOOT ready: send MS32X image\n"
msg_ok:       .asciz "OK "
msg_err:      .asciz "ERR "
