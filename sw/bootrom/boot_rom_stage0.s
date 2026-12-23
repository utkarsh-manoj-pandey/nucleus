; =============================================================================
; Nucleus 32-bit CPU SoC - Stage-0 Boot ROM v3.0 (reset PC = 0x0000_0000)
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
; Secure boot (on when a public key is present in the key slot at 0x10; see
; scripts/nucleus_sign.py and docs/SECURITY.md)
;   - The debug link is locked within a few instructions of reset, before a debugger
;     could finish sending its attach key.
;   - Every image, from flash or serial, must carry an LMS signature (RFC 8554,
;     LMS_SHA256_M32_H10 / LMOTS_SHA256_N32_W4) and a security version that is not below
;     the minimum in the key slot. The signature covers the security version, the MS32X
;     header and the payload. It relies only on SHA-256, so a quantum computer does not
;     break it.
;   - The image is copied to TCM first and checked there, so nothing can change between
;     the check and the jump. The top 4 KB of TCM belong to the ROM until the jump.
;   Signed file = MS32X container, zero padding to 4 bytes, then the trailer:
;     "MSIG", security version (u32 LE), LMS signature (2508 bytes)
;
; Serial protocol (scripts/nucleus_load.py): the host sends any number of sync
; bytes, then a standard MS32X container (24-byte header + payload). The ROM finds
; the "MS32" magic in the byte stream, checks the header bounds BEFORE writing any
; byte, streams the payload straight into TCM, verifies the CRC-32 and replies
;   "OK <crc>\n" then jumps, or "ERR <code>\n" and waits for the next image.
;   ERR 01 = header rejected, 02 = CRC-32 mismatch, 03 = signature or version rejected.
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
.equ DEBUG_CTRL,       0xF000F01C
.equ MAGIC_MSIG,       0x4749534D    ; little-endian bytes "MSIG"

; Key slot in ROM (filled in by scripts/nucleus_sign.py; all zero = secure boot off)
.equ KEY_ENABLE,       0x10          ; non-zero: secure boot on
.equ KEY_MIN_SVN,      0x14          ; lowest security version accepted
.equ KEY_ID,           0x20          ; LMS key identifier I (16 bytes)
.equ KEY_ROOT,         0x30          ; LMS root T[1] (32 bytes)

; Secure-boot workspace: the top 4 KB of TCM (offsets from its base)
.equ WS_SIZE,          4096
.equ WS_HDR,           0             ; copy of the 24-byte MS32X header
.equ WS_TRAILER,       24            ; "MSIG", security version, signature
.equ TRAILER_SIZE,     2516
.equ TRAILER_WORDS,    629
.equ WS_SVN,           28
.equ WS_Q,             32            ; signature: q, OTS type, C, y[67], LMS type, path[10]
.equ WS_OTS_TYPE,      36
.equ WS_C,             40
.equ WS_Y,             72
.equ WS_LMS_TYPE,      2216
.equ WS_PATH,          2220
.equ WS_CTX,           2544          ; streaming SHA-256 context
.equ WS_CHAIN,         2648          ; second context for the Winternitz chains
.equ WS_DIGEST,        2752          ; 32-byte digest + 16-bit checksum
.equ WS_PREFIX,        2792          ; I (16), u32str(q or node), 16-bit domain tag
; SHA-256 context: H[8], byte count, 64-byte block
.equ SHA_LEN,          32
.equ SHA_BUF,          36
.equ LMS_TYPE_H10,     0x06000000    ; type codes 6 and 3, stored big-endian
.equ OTS_TYPE_W4,      0x03000000
.equ OTS_CHAINS,       67
.equ LMS_LEAVES,       1024

; Register conventions across the ROM:
;   s5 = TCM end address (exclusive), s6..s9 = header fields of the image in flight
;   s1 = entry, s2 = load address, s3 = payload size, s4 = expected CRC-32

.text
.global _start
_start:
    j       reset_entry
    .align  4
key_slot:                            ; 0x10: enable, min version, LMS public key (56 bytes)
    .space  64
reset_entry:
    lw      t0, KEY_ENABLE(zero)
    beqz    t0, 1f
    li      t0, DEBUG_CTRL           ; secure boot: close the debug port first
    li      t1, 1
    sw      t1, 0(t0)
1:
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
    lw      t0, KEY_ENABLE(zero)
    beqz    t0, 1f
    la      a0, msg_secure
    call    uart_puts
1:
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

    call    uart_getw
    mv      s8, a0                   ; version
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
    mv      a0, s2
    mv      a1, s3
    call    uart_read
    lw      t0, KEY_ENABLE(zero)
    beqz    t0, 3f
    neg     a1, s3                   ; signed image: skip the padding, take the trailer
    andi    a1, a1, 3
    call    workspace
    addi    a0, a0, WS_TRAILER
    call    uart_read
    call    workspace
    sw      s8, 4(a0)                ; container version, as received
    addi    a0, a0, WS_TRAILER
    li      a1, TRAILER_SIZE
    call    uart_read
3:
    mv      a0, s2
    mv      a1, s3
    call    crc32
    mv      s8, a0
    beq     a0, s4, 4f
    li      a0, 2                    ; ERR 2: CRC-32 mismatch
    j       sb_error
4:
    call    check_signature
    beqz    a0, 5f
    li      a0, 3                    ; ERR 3: signature or security version rejected
    j       sb_error
5:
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
; try_boot_flash(s0 = MS32X header in XIP flash): returns only if the image is bad.
; The image is copied to TCM first and checked there: what was checked is what runs.
; The return address stays in s9 because an image may legally cover the ROM's stack.
; =============================================================================
try_boot_flash:
    mv      s9, ra
    lw      t0, 0(s0)
    li      t1, MAGIC_MS32
    bne     t0, t1, 9f
    lw      s8, 4(s0)                ; container version
    lw      s1, 8(s0)                ; entry
    lw      s2, 12(s0)               ; load address
    lw      s3, 16(s0)               ; payload size
    lw      s4, 20(s0)               ; CRC-32
    call    check_header
    bnez    a0, 9f
    addi    a0, s0, 24
    mv      a1, s2
    addi    a2, s3, 3
    srli    a2, a2, 2
    call    copy_words
    lw      t0, KEY_ENABLE(zero)
    beqz    t0, 1f
    mv      t0, a0                   ; the trailer follows the padded payload
    call    workspace
    sw      s8, 4(a0)
    addi    a1, a0, WS_TRAILER
    mv      a0, t0
    li      a2, TRAILER_WORDS
    call    copy_words
1:
    mv      a0, s2
    mv      a1, s3
    call    crc32
    bne     a0, s4, 9f
    call    check_signature
    bnez    a0, 9f
    la      a0, msg_booting
    call    uart_puts
    j       boot_image
9:
    jr      s9

copy_words:                          ; (a0 = from, a1 = to, a2 = words) -> a0 = end of source
    beqz    a2, 2f
1:
    lw      t3, 0(a0)
    sw      t3, 0(a1)
    addi    a0, a0, 4
    addi    a1, a1, 4
    addi    a2, a2, -1
    bnez    a2, 1b
2:
    ret

workspace:                           ; -> a0 = base of the secure-boot workspace
    addi    a0, s5, -WS_SIZE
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
;   TCM_BASE <= load, load word-aligned, load + size <= TCM end (no wrap), size != 0,
;   entry word-aligned and inside [load, load + size).
;   With secure boot on, the image must also stay clear of the ROM's workspace.
; =============================================================================
check_header:
    li      a0, 1
    beqz    s3, 1f
    li      t0, TCM_BASE
    bltu    s2, t0, 1f
    add     t1, s2, s3
    bltu    t1, s2, 1f               ; 32-bit wrap
    mv      t3, s5
    lw      t2, KEY_ENABLE(zero)
    beqz    t2, 2f
    addi    t3, t3, -WS_SIZE
2:
    bgtu    t1, t3, 1f
    or      t2, s1, s2
    andi    t2, t2, 3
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
; check_signature: image in s1..s5; container version and trailer already in the
;   workspace -> a0 = 0 if the image may run. Always 0 while no key is provisioned.
;   LMS verification, RFC 8554 algorithms 6, 6a and 4b.
; =============================================================================
check_signature:
    li      a0, 0
    lw      t0, KEY_ENABLE(zero)
    bnez    t0, 1f
    ret
1:
    addi    sp, sp, -32
    sw      ra, 28(sp)
    sw      s0, 24(sp)
    sw      s6, 20(sp)
    sw      s7, 16(sp)
    sw      s8, 12(sp)
    sw      s9, 8(sp)
    sw      s10, 4(sp)
    call    workspace
    mv      s0, a0

    ; Rebuild the header from the values the ROM acts on, so those are what is signed
    li      t0, MAGIC_MS32
    sw      t0, WS_HDR(s0)
    sw      s1, WS_HDR + 8(s0)
    sw      s2, WS_HDR + 12(s0)
    sw      s3, WS_HDR + 16(s0)
    sw      s4, WS_HDR + 20(s0)

    ; Trailer sanity: magic, security version, type codes, leaf number
    lw      t0, WS_TRAILER(s0)
    li      t1, MAGIC_MSIG
    bne     t0, t1, sig_bad
    lw      t0, WS_SVN(s0)
    lw      t1, KEY_MIN_SVN(zero)
    bltu    t0, t1, sig_bad
    lw      t0, WS_OTS_TYPE(s0)
    li      t1, OTS_TYPE_W4
    bne     t0, t1, sig_bad
    lw      t0, WS_LMS_TYPE(s0)
    li      t1, LMS_TYPE_H10
    bne     t0, t1, sig_bad
    lw      s10, WS_Q(s0)
    rev     s10, s10                 ; s10 = q
    li      t1, LMS_LEAVES
    bgeu    s10, t1, sig_bad

    li      a0, KEY_ID               ; the key identifier starts every hash input
    addi    a1, s0, WS_PREFIX
    li      a2, 4
    call    copy_words
    li      a0, KEY_ID
    addi    a1, s0, WS_CHAIN + SHA_BUF
    li      a2, 4
    call    copy_words

    ; Q = H(I || q || D_MESG || C || security version || header || payload)
    mv      a0, s10
    li      a1, 0x8181
    call    hash_begin
    addi    a1, s0, WS_C
    li      a2, 32
    call    hash_more
    addi    a1, s0, WS_SVN
    li      a2, 4
    call    hash_more
    addi    a1, s0, WS_HDR
    li      a2, 24
    call    hash_more
    mv      a1, s2
    mv      a2, s3
    call    hash_more
    addi    a1, s0, WS_DIGEST
    call    hash_end

    ; Checksum over the 64 digits of Q: sum of (15 - digit), shifted left by 4
    addi    t0, s0, WS_DIGEST
    addi    t1, t0, 32
    li      t2, 960                  ; 64 * 15
1:
    lbu     t3, 0(t0)
    andi    t4, t3, 15
    srli    t3, t3, 4
    sub     t2, t2, t3
    sub     t2, t2, t4
    addi    t0, t0, 1
    bne     t0, t1, 1b
    slli    t2, t2, 4
    srli    t3, t2, 8
    sb      t3, 0(t1)
    sb      t2, 1(t1)

    ; Finish the 67 Winternitz chains; Kc = H(I || q || D_PBLC || z[0] || ... || z[66])
    mv      a0, s10
    li      a1, 0x8080
    call    hash_begin
    addi    t0, s0, WS_CHAIN + SHA_BUF
    rev     t1, s10
    sw      t1, 16(t0)               ; block: I, q, i (2), j (1), value (32), 0x80, bit length
    sb      zero, 20(t0)
    li      t1, 0x80
    sb      t1, 55(t0)
    li      t1, 0xB8010000           ; 55 bytes = 440 bits, big-endian, in the last two bytes
    sw      zero, 56(t0)
    sw      t1, 60(t0)
    li      s6, 0                    ; s6 = chain i
    addi    s8, s0, WS_Y             ; s8 = y[i]
2:
    addi    a1, s0, WS_CHAIN + SHA_BUF
    sb      s6, 21(a1)
    addi    a1, a1, 23
    li      a2, 32
3:
    lbu     t0, 0(s8)                ; value = y[i]
    sb      t0, 0(a1)
    addi    s8, s8, 1
    addi    a1, a1, 1
    addi    a2, a2, -1
    bnez    a2, 3b
    srli    t0, s6, 1                ; j = digit i of (Q || checksum), high nibble first
    add     t0, t0, s0
    lbu     s7, WS_DIGEST(t0)
    andi    t1, s6, 1
    bnez    t1, 4f
    srli    s7, s7, 4
4:
    andi    s7, s7, 15
5:
    li      t0, 15
    beq     s7, t0, 6f
    addi    a0, s0, WS_CHAIN
    sb      s7, SHA_BUF + 22(a0)
    call    sha_reset
    addi    a0, s0, WS_CHAIN
    call    sha_block
    addi    a0, s0, WS_CHAIN
    addi    a1, a0, SHA_BUF + 23
    call    put_digest
    addi    s7, s7, 1
    j       5b
6:
    addi    a1, s0, WS_CHAIN + SHA_BUF + 23
    li      a2, 32
    call    hash_more
    addi    s6, s6, 1
    li      t0, OTS_CHAINS
    bne     s6, t0, 2b
    addi    a1, s0, WS_DIGEST
    call    hash_end

    ; Leaf, then up the tree: node numbers run from 1024 + q down to 1
    addi    s9, s10, LMS_LEAVES
    mv      a0, s9
    li      a1, 0x8282
    call    hash_begin
    addi    a1, s0, WS_DIGEST
    li      a2, 32
    call    hash_more
    addi    a1, s0, WS_DIGEST
    call    hash_end
    addi    s8, s0, WS_PATH
7:
    andi    s7, s9, 1                ; odd node: it is the right child, sibling goes first
    srli    s9, s9, 1
    mv      a0, s9
    li      a1, 0x8383
    call    hash_begin
    mv      a1, s8
    bnez    s7, 8f
    addi    a1, s0, WS_DIGEST
8:
    li      a2, 32
    call    hash_more
    addi    a1, s0, WS_DIGEST
    bnez    s7, 9f
    mv      a1, s8
9:
    li      a2, 32
    call    hash_more
    addi    a1, s0, WS_DIGEST
    call    hash_end
    addi    s8, s8, 32
    li      t0, 1
    bne     s9, t0, 7b

    ; Compare all 32 bytes of the root
    li      a0, 0
    li      t0, KEY_ROOT
    addi    t1, s0, WS_DIGEST
    li      t2, 8
1:
    lw      t3, 0(t0)
    lw      t4, 0(t1)
    xor     t3, t3, t4
    or      a0, a0, t3
    addi    t0, t0, 4
    addi    t1, t1, 4
    addi    t2, t2, -1
    bnez    t2, 1b
    j       sig_done
sig_bad:
    li      a0, 1
sig_done:
    lw      s10, 4(sp)
    lw      s9, 8(sp)
    lw      s8, 12(sp)
    lw      s7, 16(sp)
    lw      s6, 20(sp)
    lw      s0, 24(sp)
    lw      ra, 28(sp)
    addi    sp, sp, 32
    ret

; =============================================================================
; SHA-256 (FIPS 180-4). hash_* work on the streaming context in the workspace (s0);
; every routine here may change all t and a registers and keeps the s registers.
; =============================================================================
hash_begin:                          ; (a0 = q or node number, a1 = domain tag): absorb I, a0, tag
    rev     a0, a0
    sw      a0, WS_PREFIX + 16(s0)
    sh      a1, WS_PREFIX + 20(s0)
    mv      t2, ra
    addi    a0, s0, WS_CTX
    call    sha_reset
    mv      ra, t2
    addi    a1, s0, WS_PREFIX
    li      a2, 22

hash_more:                           ; (a1 = data, a2 = byte count)
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      s6, 8(sp)
    sw      s7, 4(sp)
    mv      s6, a1
    mv      s7, a2
1:
    beqz    s7, 4f
    addi    a0, s0, WS_CTX
    lw      t0, SHA_LEN(a0)
2:
    andi    t1, t0, 63
    add     t1, t1, a0
    lbu     t2, 0(s6)
    sb      t2, SHA_BUF(t1)
    addi    s6, s6, 1
    addi    s7, s7, -1
    addi    t0, t0, 1
    andi    t1, t0, 63
    beqz    t1, 3f
    bnez    s7, 2b
3:
    sw      t0, SHA_LEN(a0)
    bnez    t1, 4f
    call    sha_block
    j       1b
4:
    lw      s7, 4(sp)
    lw      s6, 8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16
    ret

hash_end:                            ; (a1 = where the 32-byte digest goes)
    addi    sp, sp, -16
    sw      ra, 12(sp)
    sw      a1, 8(sp)
    addi    a0, s0, WS_CTX
    lw      t0, SHA_LEN(a0)
    andi    t0, t0, 63
    add     t1, a0, t0
    li      t2, 0x80
    sb      t2, SHA_BUF(t1)
    addi    t0, t0, 1
    li      t2, 56
    bleu    t0, t2, 1f
    li      t2, 64                   ; no room for the length: pad out this block first
1:
    beq     t0, t2, 2f
    add     t1, a0, t0
    sb      zero, SHA_BUF(t1)
    addi    t0, t0, 1
    j       1b
2:
    li      t1, 56
    beq     t0, t1, 3f
    call    sha_block
    addi    a0, s0, WS_CTX
    li      t0, 0
    li      t2, 56
    j       1b
3:
    lw      t0, SHA_LEN(a0)
    srli    t1, t0, 29
    slli    t0, t0, 3
    rev     t1, t1
    rev     t0, t0
    sw      t1, SHA_BUF + 56(a0)
    sw      t0, SHA_BUF + 60(a0)
    call    sha_block
    addi    a0, s0, WS_CTX
    lw      a1, 8(sp)
    lw      ra, 12(sp)
    addi    sp, sp, 16

put_digest:                          ; (a0 = context, a1 = 32 bytes at any alignment)
    addi    t3, a0, 32
1:
    lw      t0, 0(a0)
    srli    t1, t0, 24
    sb      t1, 0(a1)
    srli    t1, t0, 16
    sb      t1, 1(a1)
    srli    t1, t0, 8
    sb      t1, 2(a1)
    sb      t0, 3(a1)
    addi    a0, a0, 4
    addi    a1, a1, 4
    bne     a0, t3, 1b
    ret

sha_reset:                           ; (a0 = context): initial hash value, empty message
    sw      zero, SHA_LEN(a0)
    la      t0, sha_iv
    addi    t3, a0, 32
1:
    lw      t1, 0(t0)
    sw      t1, 0(a0)
    addi    t0, t0, 4
    addi    a0, a0, 4
    bne     a0, t3, 1b
    ret

sha_block:                           ; (a0 = context): compress its 64-byte block
    addi    sp, sp, -256             ; message schedule W[0..63]
    addi    a1, a0, SHA_BUF
    mv      a2, sp
    addi    a3, sp, 64
1:
    lw      t0, 0(a1)
    addi    a1, a1, 4
    rev     t0, t0
    sw      t0, 0(a2)
    addi    a2, a2, 4
    bne     a2, a3, 1b
    addi    a3, sp, 256
2:
    lw      t0, -60(a2)              ; sigma0(W[t-15])
    lw      t5, -8(a2)               ; sigma1(W[t-2])
    rori    t1, t0, 7
    rori    t2, t0, 18
    srli    t0, t0, 3
    xor     t1, t1, t2
    xor     t1, t1, t0
    rori    t2, t5, 17
    rori    t3, t5, 19
    srli    t5, t5, 10
    xor     t2, t2, t3
    xor     t2, t2, t5
    lw      t3, -64(a2)
    lw      t4, -28(a2)
    add     t1, t1, t2
    add     t1, t1, t3
    add     t1, t1, t4
    sw      t1, 0(a2)
    addi    a2, a2, 4
    bne     a2, a3, 2b

    lw      t0, 0(a0)                ; a..h = t0..t7
    lw      t1, 4(a0)
    lw      t2, 8(a0)
    lw      t3, 12(a0)
    lw      t4, 16(a0)
    lw      t5, 20(a0)
    lw      t6, 24(a0)
    lw      t7, 28(a0)
    la      a1, sha_k
    mv      a2, sp
3:
    rori    t8, t4, 6                ; T1 = h + SIGMA1(e) + Ch(e,f,g) + K[t] + W[t]
    rori    t9, t4, 11
    xor     t8, t8, t9
    rori    t9, t4, 25
    xor     t8, t8, t9
    add     t7, t7, t8
    xor     t8, t5, t6
    and     t8, t8, t4
    xor     t8, t8, t6
    add     t7, t7, t8
    lw      t8, 0(a1)
    lw      t9, 0(a2)
    addi    a1, a1, 4
    add     t7, t7, t8
    add     t7, t7, t9
    rori    t8, t0, 2                ; T2 = SIGMA0(a) + Maj(a,b,c)
    rori    t9, t0, 13
    xor     t8, t8, t9
    rori    t9, t0, 22
    xor     t8, t8, t9
    xor     a4, t0, t1
    and     a4, a4, t2
    and     t9, t0, t1
    xor     a4, a4, t9
    add     t8, t8, a4
    add     a4, t7, t8               ; new a = T1 + T2
    add     a5, t3, t7               ; new e = d + T1
    mv      t7, t6
    mv      t6, t5
    mv      t5, t4
    mv      t4, a5
    mv      t3, t2
    mv      t2, t1
    mv      t1, t0
    mv      t0, a4
    addi    a2, a2, 4
    bne     a2, a3, 3b

    lw      t8, 0(a0)
    lw      t9, 4(a0)
    add     t0, t0, t8
    add     t1, t1, t9
    sw      t0, 0(a0)
    sw      t1, 4(a0)
    lw      t8, 8(a0)
    lw      t9, 12(a0)
    add     t2, t2, t8
    add     t3, t3, t9
    sw      t2, 8(a0)
    sw      t3, 12(a0)
    lw      t8, 16(a0)
    lw      t9, 20(a0)
    add     t4, t4, t8
    add     t5, t5, t9
    sw      t4, 16(a0)
    sw      t5, 20(a0)
    lw      t8, 24(a0)
    lw      t9, 28(a0)
    add     t6, t6, t8
    add     t7, t7, t9
    sw      t6, 24(a0)
    sw      t7, 28(a0)
    addi    sp, sp, 256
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

uart_read:                           ; (a0 = buffer, a1 = byte count); t4, t5 hold them
    mv      t6, ra
    mv      t4, a0
    mv      t5, a1
1:
    beqz    t5, 2f
    call    uart_getc
    sb      a0, 0(t4)
    addi    t4, t4, 1
    addi    t5, t5, -1
    j       1b
2:
    jr      t6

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
msg_banner:   .asciz "\n[NUCLEUS] MS32 v1.0.1 SoC Stage-0 Boot ROM v3.0 Board=0x"
msg_nl:       .asciz "\n"
msg_fallback: .asciz "[NUCLEUS] Primary flash image invalid; trying recovery @ 0x30300000\n"
msg_booting:  .asciz "[NUCLEUS] Verified flash image -> jumping to TCM\n"
msg_no_img:   .asciz "[NUCLEUS] No bootable MS32X image in SPI flash.\n"
msg_secure:   .asciz "[NUCLEUS] Secure boot is on: signed images only\n"
msg_serial:   .asciz "[NUCLEUS] SERIAL BOOT ready: send MS32X image\n"
msg_ok:       .asciz "OK "
msg_err:      .asciz "ERR "

; SHA-256 constants (FIPS 180-4)
.align 2
sha_iv:
    .word   0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A
    .word   0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19
sha_k:
    .word   0x428A2F98, 0x71374491, 0xB5C0FBCF, 0xE9B5DBA5
    .word   0x3956C25B, 0x59F111F1, 0x923F82A4, 0xAB1C5ED5
    .word   0xD807AA98, 0x12835B01, 0x243185BE, 0x550C7DC3
    .word   0x72BE5D74, 0x80DEB1FE, 0x9BDC06A7, 0xC19BF174
    .word   0xE49B69C1, 0xEFBE4786, 0x0FC19DC6, 0x240CA1CC
    .word   0x2DE92C6F, 0x4A7484AA, 0x5CB0A9DC, 0x76F988DA
    .word   0x983E5152, 0xA831C66D, 0xB00327C8, 0xBF597FC7
    .word   0xC6E00BF3, 0xD5A79147, 0x06CA6351, 0x14292967
    .word   0x27B70A85, 0x2E1B2138, 0x4D2C6DFC, 0x53380D13
    .word   0x650A7354, 0x766A0ABB, 0x81C2C92E, 0x92722C85
    .word   0xA2BFE8A1, 0xA81A664B, 0xC24B8B70, 0xC76C51A3
    .word   0xD192E819, 0xD6990624, 0xF40E3585, 0x106AA070
    .word   0x19A4C116, 0x1E376C08, 0x2748774C, 0x34B0BCB5
    .word   0x391C0CB3, 0x4ED8AA4A, 0x5B9CCA4F, 0x682E6FF3
    .word   0x748F82EE, 0x78A5636F, 0x84C87814, 0x8CC70208
    .word   0x90BEFFFA, 0xA4506CEB, 0xBEF9A3F7, 0xC67178F2
