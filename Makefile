PYTHON        ?= python3
CC            ?= gcc
MANUSCRIPT_DIR ?= $(abspath ../manuscript)
SEEDS         ?= 200
PORT          ?= /dev/ttyUSB1
PROG          ?= sw/examples/hello_serial.s

RTL_SRCS = rtl/include/ms32_isa_pkg.sv rtl/include/ms32_decoder_ref.sv \
	rtl/core/*.sv rtl/mem/*.sv rtl/bus/*.sv rtl/periph/*.sv rtl/soc/nucleus_soc_top.sv

.PHONY: help sync test hal_check lint regress fuzz cosim sim_periph sim_hil formal synth oss_gowin \
	flash load gowin clean

help:
	@echo "Nucleus SoC targets:"
	@echo "  make sync        regenerate ISA contract headers + firmware from Manuscript"
	@echo "  make test        pytest (golden ISS firmware, contract sync, structure, optional RTL)"
	@echo "  make lint        Verilator -Wall lint of nucleus_soc_top"
	@echo "  make regress     lockstep co-simulation: directed tests + demos + 20 fuzz programs"
	@echo "  make fuzz        lockstep co-simulation of SEEDS=$(SEEDS) random programs"
	@echo "  make sim_periph  self-checking peripheral bench (Icarus)"
	@echo "  make formal      SymbiYosys proofs (decoder/MPU, CLIC/interconnect)"
	@echo "  make synth       Yosys synthesis for GW5A-25 + utilization report"
	@echo "  make oss_gowin   full open-source bitstream for the Tang Primer 25K"
	@echo "  make flash       oss_gowin + program the board over USB-JTAG (SRAM)"
	@echo "  make load        run PROG on the board over the UART (PORT=$(PORT))"

sync:
	$(PYTHON) scripts/sync_manuscript.py --manuscript-dir $(MANUSCRIPT_DIR) --with-firmware

test:
	MANUSCRIPT_DIR=$(MANUSCRIPT_DIR) pytest -v

hal_check:
	$(CC) -std=c99 -Wall -Wextra -Werror -Isw/include -Isw/bsp -Isw/drivers -fsyntax-only \
		sw/drivers/nucleus_uart.c \
		sw/drivers/nucleus_gpio.c \
		sw/drivers/nucleus_spi_i2c.c \
		sw/drivers/nucleus_dma.c \
		sw/drivers/nucleus_timer_wdt.c \
		sw/drivers/nucleus_crc_hil.c

lint:
	verilator --lint-only -Wall -Wno-DECLFILENAME -Wno-UNUSEDPARAM -Irtl/include --top-module nucleus_soc_top \
		$(RTL_SRCS)

regress:
	$(PYTHON) scripts/run_regression.py --manuscript-dir $(MANUSCRIPT_DIR)

fuzz:
	$(PYTHON) scripts/run_regression.py --manuscript-dir $(MANUSCRIPT_DIR) --only fuzz --fuzz-seeds $(SEEDS)

cosim: regress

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
	$(PYTHON) scripts/sync_manuscript.py --manuscript-dir $(MANUSCRIPT_DIR) --with-firmware
	iverilog -g2012 -Irtl/include -s tb_dual_board_hil -o build/tb_hil.vvp \
		$(RTL_SRCS) tb/tb_dual_board_hil.sv
	vvp build/tb_hil.vvp +BOOT_HEX=build/fw/dual_board_hil_pingpong.word.hex

formal:
	@mkdir -p build/formal
	sby -f --prefix build/formal/nucleus_decoder formal/nucleus_decoder.sby
	sby -f --prefix build/formal/nucleus_clic_interconnect formal/nucleus_clic_interconnect.sby

synth:
	SYNTH_ONLY=1 ./fpga/tang_primer_25k/build_oss_gw5a.sh

oss_gowin:
	./fpga/tang_primer_25k/build_oss_gw5a.sh

flash:
	./fpga/tang_primer_25k/build_oss_gw5a.sh --flash

load:
	$(PYTHON) scripts/nucleus_load.py $(PORT) $(PROG) --manuscript-dir $(MANUSCRIPT_DIR)

gowin: sync
	gw_sh fpga/tang_primer_25k/build_gowin.tcl

clean:
	rm -rf build obj_dir impl .pytest_cache *.vvp *.vcd *.jsonl
