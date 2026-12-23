#!/usr/bin/env bash
# =============================================================================
# Nucleus SoC - open-source bitstream flow for the Sipeed Tang Primer 25K Dock
# (GW5A-LV25MG121NC1/I0): Yosys (slang frontend) -> nextpnr-himbaechel -> gowin_pack
#
#   ./fpga/tang_primer_25k/build_oss_gw5a.sh            # full build
#   SYNTH_ONLY=1 ./fpga/tang_primer_25k/build_oss_gw5a.sh   # synthesis + utilization only
#   ./fpga/tang_primer_25k/build_oss_gw5a.sh --flash    # build, then load into SRAM over USB-JTAG
#   ./fpga/tang_primer_25k/build_oss_gw5a.sh --flash-persist   # build, then write to SPI flash
#
# Environment:
#   MANUSCRIPT_DIR   ISA checkout (default ../manuscript)
#   SEED             placement seed, or a list: tried in order until one meets timing
#   SYS_CLK_DIV      2 = 25 MHz SoC clock (default), 4 = 12.5 MHz (twice the timing margin)
#   TCM_KB           64 (default) or 32
#   SDRAM            1 = build the SDRAM controller for the Sipeed module on J3 (default 0)
#   BOOT_HEX         boot ROM image, e.g. one with a secure-boot key (scripts/nucleus_sign.py rom)
# Tools: OSS CAD Suite (yosys + yosys-slang, nextpnr-himbaechel, gowin_pack, openFPGALoader).
# =============================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="${OUT_DIR:-$ROOT/build/oss_gw5a}"
MANUSCRIPT_DIR="${MANUSCRIPT_DIR:-$ROOT/../manuscript}"
TCM_KB="${TCM_KB:-64}"
SDRAM="${SDRAM:-0}"
SEED="${SEED:-6 4 8 3 2}"
SYS_CLK_DIV="${SYS_CLK_DIV:-2}"                               # SoC clock = 50 MHz / SYS_CLK_DIV
FREQ_MHZ="${FREQ_MHZ:-$(python3 -c "print(50 / $SYS_CLK_DIV)")}"
DEVICE="GW5A-LV25MG121NC1/I0"
FAMILY="GW5A-25A"
TOP="top_tang_primer_25k"
SYNTH_EXTRA="${SYNTH_EXTRA:-}"   # extra synth_gowin flags (e.g. -nolutram)
mkdir -p "$OUT"

need() { command -v "$1" >/dev/null 2>&1 || { echo "error: '$1' not found in PATH (install the OSS CAD Suite)" >&2; exit 2; }; }
need yosys; need nextpnr-himbaechel; need gowin_pack

echo "[1/5] Manuscript contract headers + Stage-0 Boot ROM image"
python3 "$ROOT/scripts/sync_manuscript.py" --manuscript-dir "$MANUSCRIPT_DIR" --with-firmware >/dev/null
BOOT_HEX="$(realpath "${BOOT_HEX:-$ROOT/build/fw/bootrom.word.hex}")"
[[ -f "$BOOT_HEX" ]] || { echo "error: $BOOT_HEX missing" >&2; exit 1; }

SV_FILES=(
  rtl/include/ms32_isa_pkg.sv rtl/include/ms32_decoder_ref.sv
  rtl/core/ms32_regfile.sv rtl/core/ms32_alu_shift.sv rtl/core/ms32_mul_dsp.sv rtl/core/ms32_divider.sv
  rtl/core/ms32_fpu.sv rtl/core/ms32_mpu.sv rtl/core/ms32_clic.sv rtl/core/ms32_triggers.sv rtl/core/ms32_core.sv
  rtl/mem/nucleus_boot_rom.sv rtl/mem/nucleus_tcm_ram.sv rtl/mem/nucleus_icache.sv
  rtl/bus/nucleus_wb_bridge.sv rtl/bus/nucleus_axi4lite_bridge.sv rtl/bus/nucleus_interconnect.sv
  rtl/periph/periph_uart.sv rtl/periph/periph_gpio.sv rtl/periph/periph_spi_xip.sv rtl/periph/periph_i2c.sv
  rtl/periph/periph_dma.sv rtl/periph/periph_wdt.sv rtl/periph/periph_timer_pwm.sv rtl/periph/periph_crc_trng.sv
  rtl/periph/periph_hil_link.sv rtl/periph/periph_sysctrl.sv rtl/periph/periph_sdram_ctrl.sv
  rtl/debug/nucleus_debug.sv rtl/soc/nucleus_soc_top.sv fpga/common/rst_sync.sv fpga/tang_primer_25k/gowin_prims.sv fpga/tang_primer_25k/top_tang_primer_25k.sv
)

echo "[2/5] Yosys synthesis for $FAMILY (TCM_KB=$TCM_KB, SDRAM=$SDRAM)"
# booth: compact soft multipliers (no GW5A DSP inference in the open flow)
# -nowidelut: plain LUT4 mapping, ~45% fewer LUTs than LUT5..LUT8 mux trees
( cd "$ROOT" && yosys -m slang -q -l "$OUT/yosys.log" -p "
  read_slang -Irtl/include -DSYNTHESIS --top $TOP -G TCM_KB=$TCM_KB -G ENABLE_SDRAM=$SDRAM -G SYS_CLK_DIV=$SYS_CLK_DIV -G BOOT_HEX_FILE=\"$BOOT_HEX\" ${SV_FILES[*]};
  synth_gowin -family gw5a -nowidelut $SYNTH_EXTRA -top $TOP -run :coarse;
  booth;
  synth_gowin -family gw5a -nowidelut $SYNTH_EXTRA -top $TOP -run coarse: -json $OUT/nucleus.json;
  tee -q -o $OUT/stat.txt stat" )

python3 - "$OUT/stat.txt" "$OUT/utilization.txt" <<'PY'
import re, sys
cells = {}
for line in open(sys.argv[1]):
    m = re.match(r"\s+(\d+)\s+([A-Za-z0-9_$]+)\s*$", line)
    if m:
        cells[m.group(2)] = cells.get(m.group(2), 0) + int(m.group(1))
lut  = sum(v for k, v in cells.items() if re.fullmatch(r"LUT[1-4]", k))
alu  = cells.get("ALU", 0)
ff   = sum(v for k, v in cells.items() if k.startswith("DFF"))
bram = sum(cells.get(k, 0) for k in ("DPB", "DPX9B", "SDPB", "SDPX9B", "SP", "SPX9", "pROM", "pROMX9"))
lram = cells.get("RAM16SDP4", 0)
rows = [("Logic (LUT4 + ALU)", lut + alu, 23040), ("  of which LUT4", lut, None), ("  of which ALU", alu, None),
        ("Flip-flops", ff, 23040), ("Block RAM (18 Kbit)", bram, 56), ("LUT-RAM (RAM16SDP4)", lram, None)]
with open(sys.argv[2], "w") as fh:
    fh.write("Nucleus SoC on GW5A-LV25 (Tang Primer 25K) - post-synthesis utilization\n")
    for name, used, cap in rows:
        pct = f"{100.0 * used / cap:5.1f}%" if cap else ""
        fh.write(f"  {name:<24} {used:>6}" + (f" / {cap:<6} {pct}" if cap else "") + "\n")
print(open(sys.argv[2]).read(), end="")
if bram > 56 or lut + alu > 23040:
    sys.exit("error: design does not fit the GW5A-25")
PY

if [[ "${SYNTH_ONLY:-0}" == "1" ]]; then
  echo "SYNTH_ONLY=1: stopping after synthesis ($OUT/utilization.txt)"
  exit 0
fi

echo "[3/5] nextpnr-himbaechel place & route ($FREQ_MHZ MHz SoC clock; takes a while)"
# --placer-heap-beta 0.6: spread cells (the default density target fails to legalize this
#   design next to 43 BSRAMs, and 0.6 routes best); router2 with --router2-alt-weights:
#   the only router setting that converges on this design (router1 and default router2 stall).
# With some seeds one last connection can never be made and the router repeats itself forever:
#   the log then shows "overused=0 ... archfail=" growing by one each time. Give up on that seed.
place_and_route() {
  local pid rc=0
  nextpnr-himbaechel \
    --json "$OUT/nucleus.json" \
    --write "$OUT/nucleus_pnr.json" \
    --device "$DEVICE" \
    --vopt family="$FAMILY" \
    --vopt cst="$ROOT/fpga/tang_primer_25k/tang_primer_25k.cst" \
    --freq "$FREQ_MHZ" --seed "$1" --timing-allow-fail \
    --placer-heap-beta 0.6 --router router2 --router2-alt-weights \
    --report "$OUT/pnr_report.json" \
    -l "$OUT/nextpnr.log" >"$OUT/nextpnr.stdout" 2>&1 &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    sleep 5
    if [[ "$(grep -c 'overused=0 overuse=0 archfail=[1-9]' "$OUT/nextpnr.log")" -gt 100 ]]; then
      kill "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
      echo "  the router is stuck with this seed" >&2
      return 1
    fi
  done
  wait "$pid" || rc=$?
  (( rc == 0 )) || { grep -E "ERROR" "$OUT/nextpnr.log" | head -5 >&2; return 1; }
  python3 - "$OUT/pnr_report.json" <<'PY'
import json, sys
fmax = json.load(open(sys.argv[1])).get("fmax", {})
ok = bool(fmax)
for clk, d in fmax.items():
    ach, con = d.get("achieved", 0.0), d.get("constraint", 0.0)
    print(f"  clock {clk}: achieved {ach:.2f} MHz, required {con:.2f} MHz -> {'PASS' if ach >= con else 'FAIL'}")
    ok &= ach >= con
sys.exit(not ok)
PY
}
MET=""
for s in $SEED; do
  rm -f "$OUT/pnr_report.json" "$OUT/nucleus_pnr.json"
  echo "  seed $s"
  if place_and_route "$s"; then MET="$s"; break; fi
done
[[ -n "$MET" ]] || { echo "error: no seed of '$SEED' routed and met timing (log: $OUT/nextpnr.log); try other seeds or SYS_CLK_DIV=4" >&2; exit 1; }
grep -E "^Info:\s+(LUT4|ALU|DFF|BSRAM|IOB|RAM16SDP4):" "$OUT/nextpnr.log" | head -6 || true

echo "[4/5] gowin_pack (MSPI, READY and DONE pins released as user I/O)"
gowin_pack -d "$FAMILY" --mspi_as_gpio --ready_as_gpio --done_as_gpio \
  -o "$OUT/nucleus_tang_primer_25k.fs" "$OUT/nucleus_pnr.json"
echo "[5/5] Bitstream: $OUT/nucleus_tang_primer_25k.fs"

case "${1:-}" in
  --flash)         openFPGALoader -b tangprimer25k "$OUT/nucleus_tang_primer_25k.fs" ;;
  --flash-persist) openFPGALoader -b tangprimer25k -f "$OUT/nucleus_tang_primer_25k.fs" ;;
esac
