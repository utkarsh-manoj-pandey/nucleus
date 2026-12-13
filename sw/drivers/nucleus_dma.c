/*
 * Nucleus 32-bit CPU SoC - DMA0 Engine Driver (0xF000_4000, IRQ6)
 */
#include "nucleus_hal.h"

void nucleus_dma_start_async(uint32_t dst_addr, uint32_t src_addr, uint32_t num_bytes, bool enable_irq) {
    uint32_t ctrl = DMA_CTRL_START | DMA_CTRL_INC_SRC | DMA_CTRL_INC_DST;
    if (enable_irq) {
        ctrl |= DMA_CTRL_IRQ_EN;
    }
    while ((DMA0_STATUS & DMA_STS_BUSY) != 0u) {
    }
    DMA0_STATUS = DMA_STS_DONE | DMA_STS_ERR; /* W1C */
    DMA0_SRC    = src_addr;
    DMA0_DST    = dst_addr;
    DMA0_LEN    = num_bytes;
    DMA0_CTRL   = ctrl;
}

bool nucleus_dma_is_busy(void) {
    return (DMA0_STATUS & DMA_STS_BUSY) != 0u;
}

bool nucleus_dma_memcpy32(uint32_t dst_addr, uint32_t src_addr, uint32_t num_bytes, bool enable_irq) {
    nucleus_dma_start_async(dst_addr, src_addr, num_bytes, enable_irq);
    while (nucleus_dma_is_busy()) {
    }
    return (DMA0_STATUS & DMA_STS_ERR) == 0u;
}
