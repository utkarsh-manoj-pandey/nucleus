# =============================================================================
# Nucleus 32-bit CPU SoC - Tang Primer 25K Dock timing constraints (Gowin IDE flow)
# Target: GW5A-LV25MG121NC1/I0 (the open-source flow does not read this file: it takes --freq)
# =============================================================================

# 50 MHz on-board oscillator (20.000 ns)
create_clock -name clk_50m -period 20.000 -waveform {0.000 10.000} [get_ports {clk_50m_i}]
set_clock_uncertainty -setup 0.350 [get_clocks {clk_50m}]
set_clock_uncertainty -hold  0.150 [get_clocks {clk_50m}]

# Asynchronous inputs: every one is synchronized with 2 flip-flops in RTL
set_false_path -from [get_ports {btn_s1_ni btn_s2_ni board_id_strap_i uart_rx_i}]
set_false_path -from [get_ports {hil_rx_clk_i hil_rx_data_i[*] hil_rx_valid_i}]
set_false_path -from [get_ports {pmod_gpio_io[*] i2c_scl_io i2c_sda_io}]

# Slow outputs with no cycle-level pad timing requirement
set_false_path -to [get_ports {uart_tx_o led_ready_no led_done_no pwm0_o}]
set_false_path -to [get_ports {pmod_gpio_io[*] i2c_scl_io i2c_sda_io}]
set_false_path -to [get_ports {flash_wp_no flash_hold_no}]

# On-module SPI NOR flash (SCK = sys_clk / 4 or slower)
set_input_delay  -clock clk_50m -max 6.000 [get_ports {flash_miso_i}]
set_input_delay  -clock clk_50m -min 1.000 [get_ports {flash_miso_i}]
set_output_delay -clock clk_50m -max 4.000 [get_ports {flash_sck_o flash_mosi_o flash_cs_no}]
set_output_delay -clock clk_50m -min 0.500 [get_ports {flash_sck_o flash_mosi_o flash_cs_no}]

# Cross-board PMOD HIL-Link transmit (source-synchronous, sys_clk / 4)
set_output_delay -clock clk_50m -max 4.000 [get_ports {hil_tx_clk_o hil_tx_data_o[*] hil_tx_valid_o}]
set_output_delay -clock clk_50m -min 0.500 [get_ports {hil_tx_clk_o hil_tx_data_o[*] hil_tx_valid_o}]
