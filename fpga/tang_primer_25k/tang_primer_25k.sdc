# =============================================================================
# Nucleus 32-bit CPU SoC - Tang Primer 25K Gowin Timing Constraints (.sdc)
# Target: Sipeed Tang Primer 25K Dock (GW5A-LV25MG121NES) @ 50 MHz
# =============================================================================

# Primary 50 MHz on-board crystal clock (20.000 ns period)
create_clock -name clk_50m -period 20.000 -waveform {0.000 10.000} [get_ports {clk_50m_i}]
set_clock_uncertainty -setup 0.350 [get_clocks {clk_50m}]
set_clock_uncertainty -hold  0.150 [get_clocks {clk_50m}]

# Generated SPI NOR Flash SCK (max sys_clk / 4 = 12.5 MHz) & Source-Sync HIL TX clock
create_generated_clock -name spi_sck_clk -source [get_ports {clk_50m_i}] -divide_by 4 [get_ports {flash_sck_o}]
create_generated_clock -name hil_tx_clk  -source [get_ports {clk_50m_i}] -divide_by 4 [get_ports {hil_tx_clk_o}]

# Asynchronous external inputs & dual-board CDC signals (2-FF synchronized in RTL)
set_false_path -from [get_ports {btn_s1_i btn_s2_i board_id_strap_i uart_rx_i}]
set_false_path -from [get_ports {hil_rx_clk_i hil_rx_data_i[*] hil_rx_valid_i}]

# Asynchronous LED / UART / GPIO control paths (no tight cycle-to-cycle pad timing)
set_false_path -to [get_ports {uart_tx_o led_heartbeat_o led_halted_o}]
set_false_path -from [get_ports {pmod_gpio_io[*]}] -to *
set_false_path -to [get_ports {pmod_gpio_io[*]}]

# SPI Flash & PMOD I2C I/O budgets
set_input_delay  -clock clk_50m -max 6.000 [get_ports {flash_miso_i}]
set_input_delay  -clock clk_50m -min 1.000 [get_ports {flash_miso_i}]
set_output_delay -clock clk_50m -max 4.000 [get_ports {flash_sck_o flash_mosi_o flash_cs_no}]
set_output_delay -clock clk_50m -min 0.500 [get_ports {flash_sck_o flash_mosi_o flash_cs_no}]

# Cross-board PMOD HIL TX output skew guard
set_output_delay -clock clk_50m -max 4.000 [get_ports {hil_tx_clk_o hil_tx_data_o[*] hil_tx_valid_o}]
set_output_delay -clock clk_50m -min 0.500 [get_ports {hil_tx_clk_o hil_tx_data_o[*] hil_tx_valid_o}]
