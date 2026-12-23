# =============================================================================
# Nucleus 32-bit CPU SoC - Gowin EDA CLI Bitstream Build Script (gw_sh)
# Target: Sipeed Tang Primer 25K Dock (GW5A-LV25MG121NC1/I0)
# Usage: gw_sh fpga/tang_primer_25k/build_gowin.tcl
# =============================================================================

set_device -name GW5A-25A GW5A-LV25MG121NC1/I0

add_file rtl/include/ms32_isa_pkg.sv
add_file rtl/include/ms32_decoder_ref.sv
add_file rtl/core/ms32_regfile.sv
add_file rtl/core/ms32_alu_shift.sv
add_file rtl/core/ms32_mul_dsp.sv
add_file rtl/core/ms32_divider.sv
add_file rtl/core/ms32_fpu.sv
add_file rtl/core/ms32_mpu.sv
add_file rtl/core/ms32_clic.sv
add_file rtl/core/ms32_triggers.sv
add_file rtl/core/ms32_core.sv
add_file rtl/mem/nucleus_boot_rom.sv
add_file rtl/mem/nucleus_tcm_ram.sv
add_file rtl/mem/nucleus_icache.sv
add_file rtl/bus/nucleus_wb_bridge.sv
add_file rtl/bus/nucleus_axi4lite_bridge.sv
add_file rtl/bus/nucleus_interconnect.sv
add_file rtl/periph/periph_uart.sv
add_file rtl/periph/periph_gpio.sv
add_file rtl/periph/periph_spi_xip.sv
add_file rtl/periph/periph_i2c.sv
add_file rtl/periph/periph_dma.sv
add_file rtl/periph/periph_wdt.sv
add_file rtl/periph/periph_timer_pwm.sv
add_file rtl/periph/periph_crc_trng.sv
add_file rtl/periph/periph_hil_link.sv
add_file rtl/periph/periph_sysctrl.sv
add_file rtl/periph/periph_sdram_ctrl.sv
add_file rtl/debug/nucleus_debug.sv
add_file rtl/soc/nucleus_soc_top.sv
add_file fpga/common/rst_sync.sv
add_file fpga/tang_primer_25k/top_tang_primer_25k.sv

add_file fpga/tang_primer_25k/tang_primer_25k.cst
add_file fpga/tang_primer_25k/tang_primer_25k.sdc

set_option -top_module top_tang_primer_25k
set_option -verilog_std sysv2017
set_option -use_mspi_as_gpio 1
set_option -use_sspi_as_gpio 1
set_option -use_done_as_gpio 1
set_option -use_ready_as_gpio 1
set_option -output_base_name nucleus_tang_primer_25k

run all
