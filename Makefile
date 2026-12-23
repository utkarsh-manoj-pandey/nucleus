PYTHON        ?= python3
CC            ?= gcc
MANUSCRIPT_DIR ?= $(abspath ../manuscript)
SEEDS         ?= 200
PORT          ?= /dev/ttyUSB1
PROG          ?= sw/examples/hello_serial.s

RTL_SRCS = rtl/include/ms32_isa_pkg.sv rtl/include/ms32_decoder_ref.sv \
	rtl/core/*.sv rtl/mem/*.sv rtl/bus/*.sv rtl/periph/*.sv rtl/debug/*.sv rtl/soc/nucleus_soc_top.sv

FORMAL_DECKS = nucleus_decoder nucleus_clic nucleus_interconnect

VBOARD = build/vboard/vboard
# Verilator's makefiles contain the path of its installation, so each installation gets its own folder
VBOARD_OBJ = build/vboard/obj-$(shell command -v verilator | cksum | cut -d' ' -f1)
VBOARD_ROM ?= build/fw/bootrom.word.hex

.PHONY: help sync test hal_check lint regress regress_variants fuzz cosim sim_periph sim_sdram sim_hil formal \
	vboard vboard_build debug load synth oss_gowin flash ulx3s gowin clean

help:
	@echo "Nucleus SoC targets"
	@echo " Test without a board:"
	@echo "  make vboard           virtual Tang Primer 25K: the real SoC behind a serial port (build/vboard/uart)"
	@echo "  make test             pytest (firmware, secure boot, debug link, contract sync, structure)"
	@echo "  make regress          lockstep co-simulation: directed tests + demos + 20 fuzz programs"
	@echo "  make regress_variants the same for MUL_FAST=1, AXI4-Lite, SDRAM and the FPU"
	@echo "  make fuzz             lockstep co-simulation of SEEDS=$(SEEDS) random programs"
	@echo "  make sim_periph       self-checking peripheral bench (Icarus)"
	@echo "  make sim_sdram        SDRAM controller against a timing-checking memory model"
	@echo "  make sim_hil          two SoCs talking over the HIL-Link"
	@echo "  make formal           SymbiYosys proofs (decoder/MPU, CLIC, interconnect)"
	@echo "  make lint             Verilator -Wall lint of nucleus_soc_top"
	@echo " On a board (PORT=$(PORT)):"
	@echo "  make oss_gowin        open-source bitstream for the Tang Primer 25K"
	@echo "  make flash            oss_gowin + load the bitstream over USB-JTAG (SRAM)"
	@echo "  make load             run PROG on the board over the UART"
	@echo "  make debug            debugger on the same UART (also works on the virtual board)"
	@echo "  make ulx3s            open-source bitstream for the ULX3S (ECP5)"
	@echo "  make synth            synthesis for the GW5A-25 + utilization report"
	@echo " Maintenance:"
	@echo "  make sync             regenerate headers, register tables and firmware from Manuscript"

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

# Each variant is a separate Verilator build in its own directory, so they can run together
regress_variants:
	$(PYTHON) scripts/run_regression.py --manuscript-dir $(MANUSCRIPT_DIR) --mul-fast
	$(PYTHON) scripts/run_regression.py --manuscript-dir $(MANUSCRIPT_DIR) --axi
	$(PYTHON) scripts/run_regression.py --manuscript-dir $(MANUSCRIPT_DIR) --sdram
	$(PYTHON) scripts/run_regression.py --manuscript-dir $(MANUSCRIPT_DIR) --fpu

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

# Controller against a memory model that checks the data sheet timing, with a slow and a fast clock pin
sim_sdram:
	@mkdir -p build
	@for f in 12500000 25000000 50000000; do \
	  iverilog -g2012 -s tb_sdram -Ptb_sdram.CLK_FREQ_HZ=$$f -o build/tb_sdram_$$f.vvp \
	    rtl/periph/periph_sdram_ctrl.sv tb/sdram_model.sv tb/tb_sdram.sv || exit 1; \
	  for d in 0 3000 8000; do vvp build/tb_sdram_$$f.vvp +CLK_PAD_PS=$$d || exit 1; done; done

sim_hil:
	@mkdir -p build
	$(PYTHON) scripts/sync_manuscript.py --manuscript-dir $(MANUSCRIPT_DIR) --with-firmware
	iverilog -g2012 -Irtl/include -s tb_dual_board_hil -o build/tb_hil.vvp \
		$(RTL_SRCS) tb/tb_dual_board_hil.sv
	vvp build/tb_hil.vvp +BOOT_HEX=build/fw/dual_board_hil_pingpong.word.hex

$(VBOARD): $(RTL_SRCS) sim/virtual_board.sv sim/virtual_board.cpp
	@mkdir -p $(VBOARD_OBJ)
	verilator --cc --exe --build -j 4 -O3 --x-assign fast --x-initial fast --noassert -CFLAGS "-O2" -Wno-fatal -Wno-lint -Wno-style \
		-Irtl/include --top-module virtual_board --Mdir $(VBOARD_OBJ) -o ../vboard \
		$(RTL_SRCS) sim/virtual_board.sv $(CURDIR)/sim/virtual_board.cpp > build/vboard/build.log 2>&1 \
		|| { tail -40 build/vboard/build.log; exit 1; }

vboard_build: $(VBOARD) build/fw/bootrom.word.hex

build/fw/bootrom.word.hex: sw/bootrom/boot_rom_stage0.s
	$(PYTHON) scripts/sync_manuscript.py --manuscript-dir $(MANUSCRIPT_DIR) --with-firmware > /dev/null

vboard: vboard_build
	$(VBOARD) +BOOT_HEX=$(VBOARD_ROM) --link build/vboard/uart $(VBOARD_ARGS)

debug:
	$(PYTHON) scripts/nucleus_dbg.py $(PORT) --manuscript-dir $(MANUSCRIPT_DIR)

formal:
	@mkdir -p build/formal
	@for p in $(FORMAL_DECKS); do for t in bmc prove; do \
	  sby -f -d build/formal/$${p}_$$t formal/$$p.sby $$t > build/formal/$${p}_$$t.txt 2>&1 & \
	  pids="$$pids $$!:$${p}_$$t"; done; done; rc=0; \
	for j in $$pids; do if wait $${j%%:*}; then echo "[PASS] formal $${j##*:}"; \
	  else echo "[FAIL] formal $${j##*:} (build/formal/$${j##*:}.txt)"; rc=1; fi; done; exit $$rc

synth:
	SYNTH_ONLY=1 ./fpga/tang_primer_25k/build_oss_gw5a.sh

oss_gowin:
	./fpga/tang_primer_25k/build_oss_gw5a.sh

flash:
	./fpga/tang_primer_25k/build_oss_gw5a.sh --flash

load:
	$(PYTHON) scripts/nucleus_load.py $(PORT) $(PROG) --manuscript-dir $(MANUSCRIPT_DIR)

ulx3s:
	./fpga/ulx3s/build.sh

gowin: sync
	gw_sh fpga/tang_primer_25k/build_gowin.tcl

clean:
	rm -rf build obj_dir impl .pytest_cache *.vvp *.vcd *.jsonl
