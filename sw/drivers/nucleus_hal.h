/*
 * Nucleus 32-bit CPU SoC - Industrial C99 Hardware Abstraction Layer (HAL) API
 * License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
 */
#ifndef NUCLEUS_HAL_H
#define NUCLEUS_HAL_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include "nucleus_mmap.h"

/* ---- UART0 Driver ---- */
void     nucleus_uart_init(uint32_t baud_rate);
void     nucleus_uart_putc(char c);
int      nucleus_uart_getc_nonblock(void);
void     nucleus_uart_puts(const char *s);
void     nucleus_uart_puthex(uint32_t val);
void     nucleus_uart_set_loopback(bool enable);

/* ---- GPIO Driver ---- */
void     nucleus_gpio_set_dir(uint32_t out_mask);
void     nucleus_gpio_write(uint32_t value);
uint32_t nucleus_gpio_read(void);
void     nucleus_gpio_enable_rise_irq(uint32_t pin_mask);
uint32_t nucleus_gpio_clear_irq(void);

/* ---- SPI0 / XIP Flash Driver ---- */
void     nucleus_spi_init(uint16_t clk_div, uint8_t cpol, uint8_t cpha, bool xip_mode);
uint8_t  nucleus_spi_xfer_byte(uint8_t cs_mask, uint8_t tx_byte);

/* ---- I2C0 Open-Drain Master Driver ---- */
void     nucleus_i2c_init(uint16_t clk_div);
bool     nucleus_i2c_write_reg(uint8_t dev_addr7, uint8_t reg_addr, uint8_t val);
bool     nucleus_i2c_read_reg(uint8_t dev_addr7, uint8_t reg_addr, uint8_t *out_val);

/* ---- DMA0 Engine ---- */
bool     nucleus_dma_memcpy32(uint32_t dst_addr, uint32_t src_addr, uint32_t num_bytes, bool enable_irq);
void     nucleus_dma_start_async(uint32_t dst_addr, uint32_t src_addr, uint32_t num_bytes, bool enable_irq);
bool     nucleus_dma_is_busy(void);

/* ---- Hardware Watchdog & 4-Channel PWM Timer ---- */
void     nucleus_wdt_configure(uint32_t timeout_cycles, uint32_t window_cycles, bool reset_en, bool prewarn_irq, bool lock);
void     nucleus_wdt_kick(void);
void     nucleus_pwm_init(uint16_t prescaler, uint32_t period_arr, bool center_aligned);
void     nucleus_pwm_set_channel(uint8_t ch, uint32_t duty_ccr, bool enable, bool active_low);

/* ---- Hardware IEEE 802.3 CRC-32, Entropy RNG & Dual-Board HIL_LINK ---- */
uint32_t nucleus_crc32_hw(const void *data, size_t len_bytes);
uint32_t nucleus_trng_next(void);
void     nucleus_hil_init(bool loopback, bool rx_irq_en);
bool     nucleus_hil_send_word(uint32_t word);
bool     nucleus_hil_recv_word_nonblock(uint32_t *out_word);
uint32_t nucleus_hil_link_up(void);

/* ---- Inline SYSCTRL & CLIC / MPU Helpers ---- */
static inline uint32_t nucleus_board_id(void)        { return SYSCTRL_BOARD_ID_REG & 0xFFu; }
static inline uint32_t nucleus_clk_freq_hz(void)     { return SYSCTRL_CLK_HZ_REG; }
static inline uint32_t nucleus_uptime_us(void)       { return SYSCTRL_UPTIME_US; }
static inline uint32_t nucleus_capabilities(void)    { return SYSCTRL_CAPABILITY; }
static inline void     nucleus_soft_reset(void)      { SYSCTRL_SOFT_RESET = SYSCTRL_SOFT_RESET_MAGIC; }

#endif /* NUCLEUS_HAL_H */
