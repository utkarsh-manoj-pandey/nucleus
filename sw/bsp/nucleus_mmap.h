/*
 * Nucleus 32-bit CPU SoC - Industrial Memory-Mapped Peripheral Register Definitions
 * Covers: UART0, GPIO, SPI0/XIP, I2C0, DMA0, WDT, TIMER_PWM, CRC_TRNG, HIL_LINK, SYSCTRL
 * License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
 */
#ifndef NUCLEUS_MMAP_H
#define NUCLEUS_MMAP_H

#include <stdint.h>
#include "ms32_csr.h"

#define NUCLEUS_REG32(addr) (*(volatile uint32_t *)(uintptr_t)(addr))

/* Additional SoC Interrupts (extending Manuscript standard IRQ0..IRQ7) */
#define NUCLEUS_IRQ_WDT          8u
#define NUCLEUS_IRQ_TIMER_PWM    9u

/* Peripheral MMIO Base Addresses */
#define NUCLEUS_UART0_BASE       0xF0000000u
#define NUCLEUS_GPIO_BASE        0xF0001000u
#define NUCLEUS_SPI0_BASE        0xF0002000u
#define NUCLEUS_I2C0_BASE        0xF0003000u
#define NUCLEUS_DMA0_BASE        0xF0004000u
#define NUCLEUS_WDT_BASE         0xF0005000u
#define NUCLEUS_PWM_BASE         0xF0006000u
#define NUCLEUS_CRC_TRNG_BASE    0xF0007000u
#define NUCLEUS_HIL_BASE         0xF0008000u
#define NUCLEUS_SYSCTRL_BASE     0xF000F000u
#define NUCLEUS_EXT_BUS_BASE     0xE0000000u

/* ---------------- UART0 (0xF000_0000, IRQ2) ---------------- */
#define UART0_TX_DATA            NUCLEUS_REG32(NUCLEUS_UART0_BASE + 0x00u)
#define UART0_RX_DATA            NUCLEUS_REG32(NUCLEUS_UART0_BASE + 0x04u)
#define UART0_STATUS             NUCLEUS_REG32(NUCLEUS_UART0_BASE + 0x08u)
#define UART0_BAUD_DIV           NUCLEUS_REG32(NUCLEUS_UART0_BASE + 0x0Cu)
#define UART0_IRQ_CTRL           NUCLEUS_REG32(NUCLEUS_UART0_BASE + 0x10u)
#define UART0_FIFO_LEVEL         NUCLEUS_REG32(NUCLEUS_UART0_BASE + 0x14u)

#define UART_STS_TX_READY        (1u << 0)
#define UART_STS_RX_VALID        (1u << 1)
#define UART_STS_TX_IDLE         (1u << 2)
#define UART_STS_RX_OVERRUN      (1u << 3)
#define UART_IRQ_RX_EN           (1u << 0)
#define UART_IRQ_TX_EMPTY_EN     (1u << 1)
#define UART_CTRL_LOOPBACK_EN    (1u << 2)

/* ---------------- GPIO (0xF000_1000, IRQ3) ---------------- */
#define GPIO_DATA_IN             NUCLEUS_REG32(NUCLEUS_GPIO_BASE + 0x00u)
#define GPIO_DATA_OUT            NUCLEUS_REG32(NUCLEUS_GPIO_BASE + 0x04u)
#define GPIO_DIR                 NUCLEUS_REG32(NUCLEUS_GPIO_BASE + 0x08u)
#define GPIO_IRQ_RISE            NUCLEUS_REG32(NUCLEUS_GPIO_BASE + 0x0Cu)
#define GPIO_IRQ_PEND            NUCLEUS_REG32(NUCLEUS_GPIO_BASE + 0x10u)

/* ---------------- SPI0 / XIP Flash (0xF000_2000, IRQ4) ---------------- */
#define SPI0_CTRL                NUCLEUS_REG32(NUCLEUS_SPI0_BASE + 0x00u)
#define SPI0_STATUS              NUCLEUS_REG32(NUCLEUS_SPI0_BASE + 0x04u)
#define SPI0_TX_DATA             NUCLEUS_REG32(NUCLEUS_SPI0_BASE + 0x08u)
#define SPI0_RX_DATA             NUCLEUS_REG32(NUCLEUS_SPI0_BASE + 0x0Cu)
#define SPI0_CLK_DIV             NUCLEUS_REG32(NUCLEUS_SPI0_BASE + 0x10u)
#define SPI0_CS_MASK             NUCLEUS_REG32(NUCLEUS_SPI0_BASE + 0x14u)

#define SPI_CTRL_ENABLE          (1u << 0)
#define SPI_CTRL_CPOL            (1u << 1)
#define SPI_CTRL_CPHA            (1u << 2)
#define SPI_CTRL_AUTO_CS         (1u << 3)
#define SPI_CTRL_XIP_MODE        (1u << 8)
#define SPI_STS_BUSY             (1u << 0)
#define SPI_STS_IDLE             (1u << 1)
#define SPI_STS_RX_VALID         (1u << 2)

/* ---------------- I2C0 (0xF000_3000, IRQ5) ---------------- */
#define I2C0_CTRL                NUCLEUS_REG32(NUCLEUS_I2C0_BASE + 0x00u)
#define I2C0_STATUS              NUCLEUS_REG32(NUCLEUS_I2C0_BASE + 0x04u)
#define I2C0_DATA                NUCLEUS_REG32(NUCLEUS_I2C0_BASE + 0x08u)
#define I2C0_CLK_DIV             NUCLEUS_REG32(NUCLEUS_I2C0_BASE + 0x0Cu)

#define I2C_CMD_START            (1u << 0)
#define I2C_CMD_STOP             (1u << 1)
#define I2C_CMD_WRITE            (1u << 2)
#define I2C_CMD_READ             (1u << 3)
#define I2C_CMD_ACK_OUT          (1u << 4)
#define I2C_CMD_IRQ_EN           (1u << 5)
#define I2C_STS_BUSY             (1u << 0)
#define I2C_STS_RX_NACK          (1u << 1)
#define I2C_STS_DONE             (1u << 2)

/* ---------------- DMA0 (0xF000_4000, IRQ6) ---------------- */
#define DMA0_SRC                 NUCLEUS_REG32(NUCLEUS_DMA0_BASE + 0x00u)
#define DMA0_DST                 NUCLEUS_REG32(NUCLEUS_DMA0_BASE + 0x04u)
#define DMA0_LEN                 NUCLEUS_REG32(NUCLEUS_DMA0_BASE + 0x08u)
#define DMA0_CTRL                NUCLEUS_REG32(NUCLEUS_DMA0_BASE + 0x0Cu)
#define DMA0_STATUS              NUCLEUS_REG32(NUCLEUS_DMA0_BASE + 0x10u)

#define DMA_CTRL_START           (1u << 0)
#define DMA_CTRL_IRQ_EN          (1u << 1)
#define DMA_CTRL_INC_SRC         (1u << 2)
#define DMA_CTRL_INC_DST         (1u << 3)
#define DMA_STS_BUSY             (1u << 0)
#define DMA_STS_DONE             (1u << 1)
#define DMA_STS_ERR              (1u << 2)

/* ---------------- Watchdog Timer WDT (0xF000_5000, IRQ8) ---------------- */
#define WDT_LOAD                 NUCLEUS_REG32(NUCLEUS_WDT_BASE + 0x00u)
#define WDT_COUNT                NUCLEUS_REG32(NUCLEUS_WDT_BASE + 0x04u)
#define WDT_CTRL                 NUCLEUS_REG32(NUCLEUS_WDT_BASE + 0x08u)
#define WDT_KEY                  NUCLEUS_REG32(NUCLEUS_WDT_BASE + 0x0Cu)
#define WDT_STATUS               NUCLEUS_REG32(NUCLEUS_WDT_BASE + 0x10u)
#define WDT_WINDOW               NUCLEUS_REG32(NUCLEUS_WDT_BASE + 0x14u)

#define WDT_KEY_FEED             0x57445431u  /* "WDT1" */
#define WDT_KEY_UNLOCK           0x554E4C4Bu  /* "UNLK" */
#define WDT_CTRL_EN              (1u << 0)
#define WDT_CTRL_RST_EN          (1u << 1)
#define WDT_CTRL_PREWARN_IRQ_EN  (1u << 2)
#define WDT_CTRL_WINDOW_EN       (1u << 3)
#define WDT_CTRL_LOCK            (1u << 4)
#define WDT_STS_ACTIVE           (1u << 0)
#define WDT_STS_PREWARN_PEND     (1u << 1)
#define WDT_STS_WINDOW_FAULT     (1u << 2)
#define WDT_STS_LOCKED           (1u << 3)

/* ---------------- Timer & 4-Ch PWM (0xF000_6000, IRQ9) ---------------- */
#define TIM_CTRL                 NUCLEUS_REG32(NUCLEUS_PWM_BASE + 0x00u)
#define TIM_PSC                  NUCLEUS_REG32(NUCLEUS_PWM_BASE + 0x04u)
#define TIM_CNT                  NUCLEUS_REG32(NUCLEUS_PWM_BASE + 0x08u)
#define TIM_ARR                  NUCLEUS_REG32(NUCLEUS_PWM_BASE + 0x0Cu)
#define TIM_SR                   NUCLEUS_REG32(NUCLEUS_PWM_BASE + 0x10u)
#define TIM_CCR0                 NUCLEUS_REG32(NUCLEUS_PWM_BASE + 0x14u)
#define TIM_CCR1                 NUCLEUS_REG32(NUCLEUS_PWM_BASE + 0x18u)
#define TIM_CCR2                 NUCLEUS_REG32(NUCLEUS_PWM_BASE + 0x1Cu)
#define TIM_CCR3                 NUCLEUS_REG32(NUCLEUS_PWM_BASE + 0x20u)
#define TIM_CC_IRQ_EN            NUCLEUS_REG32(NUCLEUS_PWM_BASE + 0x24u)

#define TIM_CTRL_EN              (1u << 0)
#define TIM_CTRL_AUTO_RELOAD     (1u << 1)
#define TIM_CTRL_IRQ_OVF_EN      (1u << 2)
#define TIM_CTRL_CENTER_MODE     (1u << 3)
#define TIM_CTRL_CH_EN(ch)       (1u << (4u + ((ch) & 3u)))
#define TIM_CTRL_CH_POL(ch)      (1u << (8u + ((ch) & 3u)))
#define TIM_SR_OVF               (1u << 0)
#define TIM_SR_CC(ch)            (1u << (1u + ((ch) & 3u)))

/* ---------------- Hardware CRC-32 & PRNG, not a true RNG (0xF000_7000) ---------------- */
#define CRC_STATE                NUCLEUS_REG32(NUCLEUS_CRC_TRNG_BASE + 0x00u)
#define CRC_DATA32               NUCLEUS_REG32(NUCLEUS_CRC_TRNG_BASE + 0x04u)
#define CRC_DATA8                NUCLEUS_REG32(NUCLEUS_CRC_TRNG_BASE + 0x08u)
#define CRC_RESULT               NUCLEUS_REG32(NUCLEUS_CRC_TRNG_BASE + 0x0Cu)
#define RNG_CTRL                 NUCLEUS_REG32(NUCLEUS_CRC_TRNG_BASE + 0x10u)
#define RNG_DATA                 NUCLEUS_REG32(NUCLEUS_CRC_TRNG_BASE + 0x14u)
#define CRC_BYTE_CNT             NUCLEUS_REG32(NUCLEUS_CRC_TRNG_BASE + 0x18u)

/* ---------------- Dual-Board PMOD HIL_LINK (0xF000_8000, IRQ7) ---------------- */
#define HIL_TX_DATA              NUCLEUS_REG32(NUCLEUS_HIL_BASE + 0x00u)
#define HIL_RX_DATA              NUCLEUS_REG32(NUCLEUS_HIL_BASE + 0x04u)
#define HIL_STATUS               NUCLEUS_REG32(NUCLEUS_HIL_BASE + 0x08u)
#define HIL_CTRL                 NUCLEUS_REG32(NUCLEUS_HIL_BASE + 0x0Cu)
#define HIL_SEQ_NUM              NUCLEUS_REG32(NUCLEUS_HIL_BASE + 0x10u)
#define HIL_RX_PKT_CNT           NUCLEUS_REG32(NUCLEUS_HIL_BASE + 0x14u)
#define HIL_ERR_CNT              NUCLEUS_REG32(NUCLEUS_HIL_BASE + 0x18u)

#define HIL_STS_TX_READY         (1u << 0)
#define HIL_STS_RX_VALID         (1u << 1)
#define HIL_STS_LINK_UP          (1u << 2)
#define HIL_STS_RX_OVERRUN       (1u << 8)
#define HIL_CTRL_LOOPBACK        (1u << 0)
#define HIL_CTRL_RX_IRQ_EN       (1u << 1)

/* ---------------- SYSCTRL & SIM_EXIT (0xF000_F000) ---------------- */
#define SYSCTRL_BOARD_ID_REG     NUCLEUS_REG32(NUCLEUS_SYSCTRL_BASE + 0x00u)
#define SYSCTRL_CLK_HZ_REG       NUCLEUS_REG32(NUCLEUS_SYSCTRL_BASE + 0x04u)
#define SYSCTRL_RESET_CAUSE      NUCLEUS_REG32(NUCLEUS_SYSCTRL_BASE + 0x08u)
#define SYSCTRL_SOFT_RESET       NUCLEUS_REG32(NUCLEUS_SYSCTRL_BASE + 0x0Cu)
#define SYSCTRL_CAPABILITY       NUCLEUS_REG32(NUCLEUS_SYSCTRL_BASE + 0x10u)
#define SYSCTRL_UPTIME_US        NUCLEUS_REG32(NUCLEUS_SYSCTRL_BASE + 0x14u)
#define SYSCTRL_SCRATCH          NUCLEUS_REG32(NUCLEUS_SYSCTRL_BASE + 0x18u)
#define SYSCTRL_DEBUG_CTRL       NUCLEUS_REG32(NUCLEUS_SYSCTRL_BASE + 0x1Cu)
#define SYSCTRL_PERIPH_MAP       NUCLEUS_REG32(NUCLEUS_SYSCTRL_BASE + 0x20u)
#define NUCLEUS_SIM_EXIT         NUCLEUS_REG32(MS32_SIM_EXIT_ADDR)

#define SYSCTRL_SOFT_RESET_MAGIC 0x52535431u /* "RST1" */
#define SYSCTRL_RST_POR          0u
#define SYSCTRL_RST_SOFT         1u
#define SYSCTRL_RST_WDT          2u
#define SYSCTRL_RST_DEBUG        3u

/* SYSCTRL_CAPABILITY: bits [5:0] = TCM size in units of 4 KB */
#define SYSCTRL_CAP_TCM_KB(cap)  (((cap) & 0x3Fu) * 4u)
#define SYSCTRL_CAP_FPU          (1u << 6)
#define SYSCTRL_CAP_SDRAM        (1u << 7)
#define SYSCTRL_CAP_WDT          (1u << 8)
#define SYSCTRL_CAP_PWM          (1u << 9)
#define SYSCTRL_CAP_CRC          (1u << 10)
#define SYSCTRL_CAP_DEBUG        (1u << 11)
#define SYSCTRL_CAP_ICACHE       (1u << 12)

/* SYSCTRL_DEBUG_CTRL: LOCK closes the debug link until the next power-on reset */
#define SYSCTRL_DBG_LOCK         (1u << 0)   /* write 1 to set; cannot be cleared by software */
#define SYSCTRL_DBG_SESSION      (1u << 1)   /* read-only: a debugger is attached */
#define SYSCTRL_DBG_PRESENT      (1u << 2)   /* read-only: the debug module is built in */

#endif /* NUCLEUS_MMAP_H */
