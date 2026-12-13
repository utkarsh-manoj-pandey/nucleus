/*
 * Nucleus 32-bit CPU SoC - Hardware CRC-32, TRNG & Dual-Board PMOD HIL_LINK Drivers
 */
#include "nucleus_hal.h"

uint32_t nucleus_crc32_hw(const void *data, size_t len_bytes) {
    const uint8_t *p = (const uint8_t *)data;
    CRC_STATE = 0xFFFFFFFFu;
    if (p == NULL) {
        return 0u;
    }

    while ((len_bytes >= 4u) && (((uintptr_t)p & 3u) != 0u)) {
        CRC_DATA8 = (uint32_t)*p++;
        len_bytes--;
    }
    while (len_bytes >= 4u) {
        CRC_DATA32 = *(const uint32_t *)p;
        p += 4;
        len_bytes -= 4u;
    }
    while (len_bytes > 0u) {
        CRC_DATA8 = (uint32_t)*p++;
        len_bytes--;
    }
    return CRC_RESULT;
}

uint32_t nucleus_trng_next(void) {
    return RNG_DATA;
}

void nucleus_hil_init(bool loopback, bool rx_irq_en) {
    uint32_t ctrl = 0u;
    if (loopback) {
        ctrl |= HIL_CTRL_LOOPBACK;
    }
    if (rx_irq_en) {
        ctrl |= HIL_CTRL_RX_IRQ_EN;
    }
    HIL_STATUS = HIL_STS_RX_OVERRUN; /* W1C */
    HIL_CTRL   = ctrl;
}

bool nucleus_hil_send_word(uint32_t word) {
    if ((HIL_STATUS & HIL_STS_TX_READY) == 0u) {
        return false;
    }
    HIL_TX_DATA = word;
    return true;
}

bool nucleus_hil_recv_word_nonblock(uint32_t *out_word) {
    if ((out_word == NULL) || ((HIL_STATUS & HIL_STS_RX_VALID) == 0u)) {
        return false;
    }
    *out_word = HIL_RX_DATA;
    return true;
}

uint32_t nucleus_hil_link_up(void) {
    return (HIL_STATUS & HIL_STS_LINK_UP) != 0u ? 1u : 0u;
}
