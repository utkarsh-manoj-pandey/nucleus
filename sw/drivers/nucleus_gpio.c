/*
 * Nucleus 32-bit CPU SoC - 32-bit Bidirectional GPIO Driver (0xF000_1000, IRQ3)
 */
#include "nucleus_hal.h"

void nucleus_gpio_set_dir(uint32_t out_mask) {
    GPIO_DIR = out_mask;
}

void nucleus_gpio_write(uint32_t value) {
    GPIO_DATA_OUT = value;
}

uint32_t nucleus_gpio_read(void) {
    return GPIO_DATA_IN;
}

void nucleus_gpio_enable_rise_irq(uint32_t pin_mask) {
    GPIO_IRQ_RISE = pin_mask;
}

uint32_t nucleus_gpio_clear_irq(void) {
    uint32_t pend = GPIO_IRQ_PEND;
    GPIO_IRQ_PEND = pend; /* W1C acknowledged bits */
    return pend;
}
