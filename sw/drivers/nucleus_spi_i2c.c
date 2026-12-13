/*
 * Nucleus 32-bit CPU SoC - SPI0 & I2C0 Master Drivers
 */
#include "nucleus_hal.h"

void nucleus_spi_init(uint16_t clk_div, uint8_t cpol, uint8_t cpha, bool xip_mode) {
    uint32_t ctrl = SPI_CTRL_ENABLE | SPI_CTRL_AUTO_CS;
    if (cpol != 0u) {
        ctrl |= SPI_CTRL_CPOL;
    }
    if (cpha != 0u) {
        ctrl |= SPI_CTRL_CPHA;
    }
    if (xip_mode) {
        ctrl |= SPI_CTRL_XIP_MODE;
    }
    SPI0_CLK_DIV = (uint32_t)clk_div;
    SPI0_CTRL    = ctrl;
}

uint8_t nucleus_spi_xfer_byte(uint8_t cs_mask, uint8_t tx_byte) {
    while ((SPI0_STATUS & SPI_STS_BUSY) != 0u) {
    }
    SPI0_CS_MASK = (uint32_t)(cs_mask & 0xFu);
    SPI0_TX_DATA = (uint32_t)tx_byte;
    while ((SPI0_STATUS & SPI_STS_BUSY) != 0u) {
    }
    return (uint8_t)(SPI0_RX_DATA & 0xFFu);
}

void nucleus_i2c_init(uint16_t clk_div) {
    I2C0_CLK_DIV = (clk_div == 0u) ? 1u : (uint32_t)clk_div;
}

static bool i2c_wait_done(void) {
    while ((I2C0_STATUS & I2C_STS_BUSY) != 0u) {
    }
    I2C0_STATUS = I2C_STS_DONE;
    return (I2C0_STATUS & I2C_STS_RX_NACK) == 0u;
}

bool nucleus_i2c_write_reg(uint8_t dev_addr7, uint8_t reg_addr, uint8_t val) {
    bool ok;
    I2C0_DATA = ((uint32_t)dev_addr7 << 1u) | 0u;
    I2C0_CTRL = I2C_CMD_START | I2C_CMD_WRITE;
    ok = i2c_wait_done();
    if (ok) {
        I2C0_DATA = (uint32_t)reg_addr;
        I2C0_CTRL = I2C_CMD_WRITE;
        ok = i2c_wait_done();
    }
    if (ok) {
        I2C0_DATA = (uint32_t)val;
        I2C0_CTRL = I2C_CMD_WRITE;
        ok = i2c_wait_done();
    }
    I2C0_CTRL = I2C_CMD_STOP;
    (void)i2c_wait_done();
    return ok;
}

bool nucleus_i2c_read_reg(uint8_t dev_addr7, uint8_t reg_addr, uint8_t *out_val) {
    bool ok;
    if (out_val == NULL) {
        return false;
    }
    I2C0_DATA = ((uint32_t)dev_addr7 << 1u) | 0u;
    I2C0_CTRL = I2C_CMD_START | I2C_CMD_WRITE;
    ok = i2c_wait_done();
    if (ok) {
        I2C0_DATA = (uint32_t)reg_addr;
        I2C0_CTRL = I2C_CMD_WRITE;
        ok = i2c_wait_done();
    }
    if (ok) {
        I2C0_DATA = ((uint32_t)dev_addr7 << 1u) | 1u;
        I2C0_CTRL = I2C_CMD_START | I2C_CMD_WRITE;
        ok = i2c_wait_done();
    }
    if (ok) {
        I2C0_CTRL = I2C_CMD_READ | I2C_CMD_ACK_OUT; /* NACK final byte */
        (void)i2c_wait_done();
        *out_val = (uint8_t)(I2C0_DATA & 0xFFu);
    }
    I2C0_CTRL = I2C_CMD_STOP;
    (void)i2c_wait_done();
    return ok;
}
