#!/usr/bin/env bash
# Open-source bitstream for the Radiona ULX3S (Lattice ECP5): Yosys + nextpnr-ecp5 + ecppack.
#   ./fpga/ulx3s/build.sh             build        ./fpga/ulx3s/build.sh --flash   build and load
#   DEVICE=12k|25k|45k|85k (default 85k)   SEED=n   TCM_KB=32|64|96
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DEVICE="${DEVICE:-85k}"; SEED="${SEED:-1}"; TCM_KB="${TCM_KB:-96}"
MANUSCRIPT_DIR="${MANUSCRIPT_DIR:-$ROOT/../manuscript}"
OUT="$ROOT/build/ulx3s_$DEVICE"; mkdir -p "$OUT"; cd "$ROOT"
python3 scripts/sync_manuscript.py --manuscript-dir "$MANUSCRIPT_DIR" --with-firmware >/dev/null

SV=(rtl/include/ms32_isa_pkg.sv rtl/include/ms32_decoder_ref.sv rtl/core/*.sv rtl/mem/*.sv rtl/bus/*.sv
    rtl/periph/*.sv rtl/debug/*.sv rtl/soc/nucleus_soc_top.sv fpga/common/rst_sync.sv
    fpga/ulx3s/top_ulx3s.sv)
echo "[1/3] Yosys"
yosys -m slang -q -l "$OUT/yosys.log" -p "
  read_verilog -lib +/lattice/cells_bb_ecp5.v;
  read_slang --empty-blackboxes -Irtl/include -DSYNTHESIS --top top_ulx3s -G TCM_KB=$TCM_KB -G BOOT_HEX_FILE=\"$ROOT/build/fw/bootrom.word.hex\" ${SV[*]};
  synth_ecp5 -abc9 -top top_ulx3s -json $OUT/nucleus.json; tee -q -o $OUT/stat.txt stat"
echo "[2/3] nextpnr-ecp5 ($DEVICE, 25 MHz)"
nextpnr-ecp5 --"$DEVICE" --package CABGA381 --json "$OUT/nucleus.json" --lpf fpga/ulx3s/ulx3s.lpf --lpf-allow-unconstrained \
  --textcfg "$OUT/nucleus.config" --freq 25 --seed "$SEED" --report "$OUT/pnr_report.json" -l "$OUT/nextpnr.log" -q
grep -E "Total LUT4s|Total DFFs|DP16KD:|MULT18X18D:|Max frequency" "$OUT/nextpnr.log" | tail -5
echo "[3/3] ecppack"
ecppack --compress "$OUT/nucleus.config" "$OUT/nucleus_ulx3s.bit"
echo "Bitstream: $OUT/nucleus_ulx3s.bit"
[[ "${1:-}" == "--flash" ]] && openFPGALoader -b ulx3s "$OUT/nucleus_ulx3s.bit" || true
