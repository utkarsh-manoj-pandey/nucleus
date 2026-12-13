#!/usr/bin/env bash
# Open-Source Gowin GW5A Synthesis & Place-and-Route Flow
# Toolchain: yosys + nextpnr-himbaechel + gowin_pack + openFPGALoader
# Usage: ./fpga/tang_primer_25k/build_oss_gw5a.sh [--flash]
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT_DIR="$ROOT_DIR/build/oss_gw5a"
mkdir -p "$OUT_DIR"

for tool in yosys nextpnr-himbaechel gowin_pack; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "error: '$tool' not found in PATH (install OSS CAD Suite)." >&2
    exit 2
  fi
done

echo "[1/4] Syncing Manuscript headers and Stage-0 Boot ROM..."
python3 "$ROOT_DIR/scripts/sync_manuscript.py" --with-firmware

SV_FILES=(
  "$ROOT_DIR/rtl/include/ms32_isa_pkg.sv"
  "$ROOT_DIR/rtl/include/ms32_decoder_ref.sv"
  "$ROOT_DIR/rtl/core/ms32_regfile.sv"
  "$ROOT_DIR/rtl/core/ms32_alu_shift.sv"
  "$ROOT_DIR/rtl/core/ms32_mul_dsp.sv"
  "$ROOT_DIR/rtl/core/ms32_divider.sv"
  "$ROOT_DIR/rtl/core/ms32_fpu.sv"
  "$ROOT_DIR/rtl/core/ms32_mpu.sv"
  "$ROOT_DIR/rtl/core/ms32_clic.sv"
  "$ROOT_DIR/rtl/core/ms32_triggers.sv"
  "$ROOT_DIR/rtl/core/ms32_core.sv"
  "$ROOT_DIR/rtl/mem/nucleus_boot_rom.sv"
  "$ROOT_DIR/rtl/mem/nucleus_tcm_ram.sv"
  "$ROOT_DIR/rtl/bus/nucleus_wb_bridge.sv"
  "$ROOT_DIR/rtl/bus/nucleus_axi4lite_bridge.sv"
  "$ROOT_DIR/rtl/bus/nucleus_interconnect.sv"
  "$ROOT_DIR/rtl/periph/periph_uart.sv"
  "$ROOT_DIR/rtl/periph/periph_gpio.sv"
  "$ROOT_DIR/rtl/periph/periph_spi_xip.sv"
  "$ROOT_DIR/rtl/periph/periph_i2c.sv"
  "$ROOT_DIR/rtl/periph/periph_dma.sv"
  "$ROOT_DIR/rtl/periph/periph_wdt.sv"
  "$ROOT_DIR/rtl/periph/periph_timer_pwm.sv"
  "$ROOT_DIR/rtl/periph/periph_crc_trng.sv"
  "$ROOT_DIR/rtl/periph/periph_hil_link.sv"
  "$ROOT_DIR/rtl/periph/periph_sysctrl.sv"
  "$ROOT_DIR/rtl/periph/periph_sdram_ctrl.sv"
  "$ROOT_DIR/rtl/soc/nucleus_soc_top.sv"
  "$ROOT_DIR/fpga/common/rst_sync.sv"
  "$ROOT_DIR/fpga/tang_primer_25k/top_tang_primer_25k.sv"
)

echo "[2/4] Synthesizing Nucleus SoC for GW5A-25A with Yosys..."
yosys -q -p "read_verilog -sv -I$ROOT_DIR/rtl/include -D SYNTHESIS ${SV_FILES[*]}; synth_gowin -family gw5a -top top_tang_primer_25k -json $OUT_DIR/nucleus.json"

echo "[3/4] Running nextpnr-himbaechel Place & Route..."
nextpnr-himbaechel \
  --json "$OUT_DIR/nucleus.json" \
  --write "$OUT_DIR/nucleus_pnr.json" \
  --device GW5A-LV25MG121NES \
  --vopt family=GW5A-25A \
  --vopt cst="$ROOT_DIR/fpga/tang_primer_25k/tang_primer_25k.cst" \
  --freq 50 \
  --report "$OUT_DIR/pnr_report.json"

echo "[4/4] Packing GW5A bitstream..."
gowin_pack -d GW5A-25A -o "$OUT_DIR/nucleus_tang_primer_25k.fs" "$OUT_DIR/nucleus_pnr.json"
echo "Bitstream generated: $OUT_DIR/nucleus_tang_primer_25k.fs"

if [[ "${1:-}" == "--flash" ]]; then
  openFPGALoader -b tangprimer25k "$OUT_DIR/nucleus_tang_primer_25k.fs"
fi
