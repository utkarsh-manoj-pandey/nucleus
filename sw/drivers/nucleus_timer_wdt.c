/*
 * Nucleus 32-bit CPU SoC - Watchdog Timer (WDT) & 4-Ch PWM Timer Drivers
 */
#include "nucleus_hal.h"

void nucleus_wdt_configure(uint32_t timeout_cycles, uint32_t window_cycles, bool reset_en, bool prewarn_irq, bool lock) {
    uint32_t ctrl = WDT_CTRL_EN;
    if (reset_en) {
        ctrl |= WDT_CTRL_RST_EN;
    }
    if (prewarn_irq) {
        ctrl |= WDT_CTRL_PREWARN_IRQ_EN;
    }
    if (window_cycles > 0u) {
        ctrl |= WDT_CTRL_WINDOW_EN;
    }
    if (lock) {
        ctrl |= WDT_CTRL_LOCK;
    }

    WDT_KEY    = WDT_KEY_UNLOCK;
    WDT_LOAD   = timeout_cycles;
    WDT_KEY    = WDT_KEY_UNLOCK;
    WDT_WINDOW = window_cycles;
    WDT_STATUS = WDT_STS_PREWARN_PEND | WDT_STS_WINDOW_FAULT;
    WDT_KEY    = WDT_KEY_UNLOCK;
    WDT_CTRL   = ctrl;
}

void nucleus_wdt_kick(void) {
    WDT_KEY = WDT_KEY_FEED;
}

void nucleus_pwm_init(uint16_t prescaler, uint32_t period_arr, bool center_aligned) {
    uint32_t ctrl = (TIM_CTRL & 0x0FF0u) | TIM_CTRL_EN | TIM_CTRL_AUTO_RELOAD;
    if (center_aligned) {
        ctrl |= TIM_CTRL_CENTER_MODE;
    }
    TIM_CTRL = 0u;
    TIM_PSC  = (uint32_t)prescaler;
    TIM_ARR  = (period_arr == 0u) ? 1u : period_arr;
    TIM_CNT  = 0u;
    TIM_SR   = 0x1Fu;
    TIM_CTRL = ctrl;
}

void nucleus_pwm_set_channel(uint8_t ch, uint32_t duty_ccr, bool enable, bool active_low) {
    uint32_t channel = (uint32_t)(ch & 3u);
    uint32_t ctrl = TIM_CTRL;

    switch (channel) {
        case 0u: TIM_CCR0 = duty_ccr; break;
        case 1u: TIM_CCR1 = duty_ccr; break;
        case 2u: TIM_CCR2 = duty_ccr; break;
        default: TIM_CCR3 = duty_ccr; break;
    }

    if (enable) {
        ctrl |= TIM_CTRL_CH_EN(channel);
    } else {
        ctrl &= ~TIM_CTRL_CH_EN(channel);
    }
    if (active_low) {
        ctrl |= TIM_CTRL_CH_POL(channel);
    } else {
        ctrl &= ~TIM_CTRL_CH_POL(channel);
    }
    TIM_CTRL = ctrl;
}
