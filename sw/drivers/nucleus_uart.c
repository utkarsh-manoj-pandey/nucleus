/*
 * Nucleus 32-bit CPU SoC - UART0 Driver (0xF000_0000, IRQ2)
 */
#include "nucleus_hal.h"

void nucleus_uart_init(uint32_t baud_rate) {
    uint32_t clk = nucleus_clk_freq_hz();
    uint32_t div = (baud_rate != 0u) ? (clk / baud_rate) : 1u;
    UART0_BAUD_DIV = (div == 0u) ? 1u : (div & 0xFFFFu);
    UART0_STATUS   = UART_STS_RX_OVERRUN; /* W1C overrun */
}

void nucleus_uart_putc(char c) {
    while ((UART0_STATUS & UART_STS_TX_READY) == 0u) {
    }
    UART0_TX_DATA = (uint32_t)(uint8_t)c;
}

int nucleus_uart_getc_nonblock(void) {
    if ((UART0_STATUS & UART_STS_RX_VALID) == 0u) {
        return -1;
    }
    return (int)(UART0_RX_DATA & 0xFFu);
}

void nucleus_uart_puts(const char *s) {
    if (s == NULL) {
        return;
    }
    while (*s != '\0') {
        if (*s == '\n') {
            nucleus_uart_putc('\r');
        }
        nucleus_uart_putc(*s++);
    }
}

void nucleus_uart_puthex(uint32_t val) {
    static const char hex[] = "0123456789ABCDEF";
    nucleus_uart_puts("0x");
    for (int shift = 28; shift >= 0; shift -= 4) {
        nucleus_uart_putc(hex[(val >> (uint32_t)shift) & 0xFu]);
    }
}

void nucleus_uart_set_loopback(bool enable) {
    uint32_t ctrl = UART0_IRQ_CTRL;
    if (enable) {
        ctrl |= UART_CTRL_LOOPBACK_EN;
    } else {
        ctrl &= ~UART_CTRL_LOOPBACK_EN;
    }
    UART0_IRQ_CTRL = ctrl;
}
