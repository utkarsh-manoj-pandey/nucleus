PYTHON ?= python3
CC ?= gcc
MANUSCRIPT_DIR ?= /home/utkarsh/manuscript

.PHONY: sync test hal_check cosim sim_periph sim_hil formal lint gowin oss_gowin clean

sync:
	$(PYTHON) scripts/sync_manuscript.py --manuscript-dir $(MANUSCRIPT_DIR) --with-firmware

test:
	pytest -v

hal_check:
	$(CC) -std=c99 -Wall -Wextra -Werror -Isw/include -Isw/bsp -Isw/drivers -fsyntax-only \
		sw/drivers/nucleus_uart.c \
		sw/drivers/nucleus_gpio.c \
		sw/drivers/nucleus_spi_i2c.c \
		sw/drivers/nucleus_dma.c \
		sw/drivers/nucleus_timer_wdt.c \
		sw/drivers/nucleus_crc_hil.c

cosim:
	$(PYTHON) scripts/run_cosim.py --manuscript-dir $(MANUSCRIPT_DIR) --seeds 5 --count 300

sim_periph:
	@mkdir -p build
	iverilog -g2012 -Irtl/include -s tb_periph_suite -o build/tb_periph_suite.vvp \
		rtl/include/ms32_isa_pkg.sv \
		rtl/bus/nucleus_wb_bridge.sv \
		rtl/bus/nucleus_axi4lite_bridge.sv \
		rtl/periph/periph_uart.sv \
		rtl/periph/periph_gpio.sv \
		rtl/periph/periph_spi_xip.sv \
		rtl/periph/periph_i2c.sv \
		rtl/periph/periph_dma.sv \
		rtl/periph/periph_wdt.sv \
		rtl/periph/periph_timer_pwm.sv \
		rtl/periph/periph_crc_trng.sv \
		rtl/periph/periph_hil_link.sv \
		rtl/periph/periph_sysctrl.sv \
		tb/tb_periph_suite.sv
	vvp build/tb_periph_suite.vvp

sim_hil:
	@mkdir -p build
	$(PYTHON) scripts/sync_manuscript.py --with-firmware
	iverilog -g2012 -Irtl/include -s tb_dual_board_hil -o build/tb_hil.vvp \
		rtl/include/ms32_isa_pkg.sv rtl/include/ms32_decoder_ref.sv \
		rtl/core/*.sv rtl/mem/*.sv rtl/bus/*.sv rtl/periph/*.sv rtl/soc/nucleus_soc_top.sv \
		tb/tb_dual_board_hil.sv
	vvp build/tb_hil.vvp +BOOT_HEX=build/fw/dual_board_hil_pingpong.word.hex

formal:
	sby -f formal/nucleus_decoder.sby
	sby -f formal/nucleus_clic_interconnect.sby

lint:
	verilator --lint-only -Wall -Wno-DECLFILENAME -Wno-UNUSEDPARAM -Irtl/include --top-module nucleus_soc_top \
		rtl/include/ms32_isa_pkg.sv rtl/include/ms32_decoder_ref.sv \
		rtl/core/*.sv rtl/mem/*.sv rtl/bus/*.sv rtl/periph/*.sv rtl/soc/nucleus_soc_top.sv

gowin: sync
	gw_sh fpga/tang_primer_25k/build_gowin.tcl

oss_gowin:
	./fpga/tang_primer_25k/build_oss_gw5a.sh

clean:
	rm -rf build obj_dir impl .pytest_cache *.vvp *.vcd *.jsonl
