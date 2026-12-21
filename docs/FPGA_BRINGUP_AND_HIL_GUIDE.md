# FPGA Bring-up Guide: Sipeed Tang Primer 25K Dock (and any other FPGA)

**Document ID:** `NUCLEUS-GUIDE-FPGA-2.0` · **Board:** Sipeed Tang Primer 25K Dock,
`GW5A-LV25MG121NC1/I0` · **Other boards:** Wishbone B4 and AXI4-Lite wrappers

This guide takes you from a fresh checkout to Nucleus running programs on the board, and
explains how to port it to any other FPGA.

---

## 1. What you need

| Item | Notes |
| :--- | :--- |
| Sipeed Tang Primer 25K **with the Dock** | USB-C on the Dock gives JTAG + UART through the BL616 bridge |
| [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build/releases) | Yosys (with the `slang` plugin), nextpnr-himbaechel, gowin_pack, openFPGALoader, Verilator, Icarus, SymbiYosys. Untar it and add its `bin/` to `PATH` |
| Python 3.10+ and `pip install pyserial` | For the serial loader |
| The [Manuscript](https://github.com/utkarsh-manoj-pandey/manuscript) repo next to this one | Golden model, assembler, linker (`../manuscript`, or set `MANUSCRIPT_DIR`) |
| *Optional:* Gowin EDA ≥ 1.9.9 | The vendor flow (`make gowin`), which also maps multipliers onto hard DSPs |

## 2. Build and program (open-source flow)

```bash
make synth            # synthesis only: prints the utilization table (about 1 minute)
make oss_gowin        # synthesis + place & route + timing check + bitstream
make flash            # ... and load it into the FPGA's SRAM over USB-JTAG (lost at power-off)
./fpga/tang_primer_25k/build_oss_gw5a.sh --flash-persist   # write it to the on-module flash instead
```

Knobs (environment variables): `TCM_KB=64|96` (default 64), `SEED=<n>` (placement seed),
`OUT_DIR=<dir>`, `SYNTH_EXTRA=<synth_gowin flags>`, `MANUSCRIPT_DIR=<path>`.

The script stops with an error if the design does not fit, does not place or route, or
misses timing. A green run is a real bitstream that met timing.

### Why the flow looks the way it does
Every choice below came from a failure found while bringing the flow up (findings
F-13…F-15, F-18 in [VERIFICATION_AND_SIGNOFF.md](VERIFICATION_AND_SIGNOFF.md)):

* **yosys-slang frontend** (`yosys -m slang`). Yosys's built-in parser cannot read the
  SystemVerilog packages and imports Nucleus uses.
* **`booth` + `-nowidelut`**. The open GW5A flow has no DSP inference, so multipliers are
  built from LUTs; Booth recoding plus LUT4-only mapping cut the design by roughly 45%.
* **Compact multiplier (`MUL_FAST=0`)**, shared ALU datapath, banked TCM and an MPU with a
  fetch-page cache keep the whole SoC inside the GW5A-25.
* **Placer and router settings.** With default settings nextpnr cannot legalize this design
  next to 40 block RAMs, and router1 / default router2 never converge. `--placer-heap-beta 0.6`
  plus `--router router2 --router2-alt-weights` place and route it (seeds 2 and 3 verified).
* **12.5 MHz SoC clock.** The core's control path (interrupt → WB redirect → MPU → bus
  arbitration → stall → fetch request) is one long combinational chain, so the open-source
  build closes at about 16.7 MHz. The board top divides the 50 MHz crystal by 4 with a hard
  Gowin `CLKDIV` (`SYS_CLK_DIV`, default 4). Pipelining that chain for 50 MHz is the top
  item on the roadmap.

### Measured results

See the table in §7 (updated by the last verified build).

## 3. The Gowin IDE flow (alternative)

```bash
make gowin            # gw_sh fpga/tang_primer_25k/build_gowin.tcl
```
The Tcl script sets device `GW5A-LV25MG121NC1/I0`, SystemVerilog-2017, and releases the
MSPI, READY and DONE dual-purpose pins as user I/O (required: the flash and both LEDs use
them). Gowin synthesis maps `*` onto the GW5A's hard multipliers, so with this flow you can
set `MUL_FAST=1` on `nucleus_soc_top` for 2-cycle multiplies.

## 4. Pin map (Tang Primer 25K Dock)

Every location was cross-checked against Sipeed's own examples and the LiteX board
definition (sources in [VERIFICATION_AND_SIGNOFF.md §6](VERIFICATION_AND_SIGNOFF.md)).

| Function | Port | Ball(s) | Notes |
| :--- | :--- | :--- | :--- |
| 50 MHz clock | `clk_50m_i` | E2 | Divided by 4 (`CLKDIV`) to the 12.5 MHz SoC clock |
| Reset | `btn_s1_ni` | H11 | Dock button **S1**, active-low; plus a 1.3 ms power-on reset |
| User button | `btn_s2_ni` | H10 | Dock button **S2** → `GPIO[0]` (reads 1 when pressed). Hold it during reset to force serial boot |
| UART0 | `uart_rx_i` / `uart_tx_o` | B3 / C3 | BL616 USB-C bridge, 115200 8N1 |
| LEDs | `led_ready_no` / `led_done_no` | E8 / D7 | READY blinks while the CPU runs; DONE lights when it halts |
| SPI NOR flash | `flash_cs_no`, `flash_sck_o`, `flash_mosi_o`, `flash_miso_i`, `flash_wp_no`, `flash_hold_no` | E6, E7, D6, E5, D5, E4 | On-module flash (MSPI pins). WP/HOLD held high |
| HIL-Link TX | PMOD **J4** pins 1,2,3,4,7,8 | G11, D11, B11, C11, G10, D10 | clk, data[0..3], valid |
| HIL-Link RX | PMOD **J5** pins 1,2,3,4,7,8 | A11, E11, K11, L5, A10, E10 | clk, data[0..3], valid |
| I²C0 | `i2c_scl_io` / `i2c_sda_io` | F5 / G7 (PMOD **J6** 1, 2) | Open-drain; add 4.7 kΩ pull-ups to 3V3 |
| GPIO[4:1] | `pmod_gpio_io[3:0]` | H8, H5, G5, G8 (J6 3, 4, 7, 8) | |
| PWM0 | `pwm0_o` | H7 (J6 9) | |
| Board ID strap | `board_id_strap_i` | J5 (J6 10) | Open = board 0; jumper to J6 pin 12 (3V3) = board 1 |
| SDR SDRAM | `sdram_*` | J3 header (see `.cst`) | Sipeed SDRAM module; idle unless `ENABLE_SDRAM=1` |

## 5. First boot: run a program over the UART (no flash writes)

The Stage-0 Boot ROM v2.0 accepts programs over the USB-C UART:

```bash
make flash                                              # program the FPGA
make load PORT=/dev/ttyUSB1 PROG=sw/examples/hello_serial.s
# [load] MS32X v1: load=0x10000000 entry=0x10000000 ...
# [load] waiting for the Boot ROM: press S1 (reset) on the Dock now ...
#   ... press S1 ...
# [NUCLEUS] MS32 v1.0.1 SoC Stage-0 Boot ROM v2.0 Board=0x00
# [NUCLEUS] SERIAL BOOT ready: send MS32X image
# [load] OK 1A2B3C4D  (... bytes) - running
# Hello from Nucleus - a 32-bit SoC running the Manuscript-32 ISA
#   ISA_ID   = 0x4D530101
```

The BL616 exposes two serial ports; the UART is usually the second one (`/dev/ttyUSB1`
on Linux, the higher COM number on Windows). Any `.s` file is assembled for TCM
(`0x1000_0000`) automatically; a prebuilt `.ms32x` is sent as is.

How the ROM decides what to boot, after printing its banner:
1. **S2 held**, or **a byte already waiting** on the UART (the loader sends sync bytes
   while you press reset): serial boot.
2. Otherwise the **primary flash image** at `0x3020_0000`, then the **recovery image** at
   `0x3030_0000`. Each must pass the `"MS32"` magic, TCM bounds, entry alignment and a
   full CRC-32.
3. Neither valid: serial boot, waiting forever for an image.

The serial path checks the header bounds before writing any byte, verifies CRC-32, and
replies `OK <crc>` or `ERR 01` (bad header) / `ERR 02` (CRC mismatch), then waits for the
next image.

## 6. Boot from flash (stand-alone board)

```bash
python3 -m manuscript asm app.s -o build/app --base 0x10000000 --format ms32x   # in ../manuscript's env
openFPGALoader -b tangprimer25k -f --offset 0x200000 build/app.ms32x            # primary slot
openFPGALoader -b tangprimer25k -f --offset 0x300000 build/app.ms32x            # recovery slot
```
The bitstream lives at the start of the same flash; keep images at or above `0x200000`.

## 7. Resource use and timing (Tang Primer 25K, `TCM_KB=64`, open-source flow)

Measured on 2026-12-21 (OSS CAD Suite 2026-12-21, seed 2; seed 3 also passes at 16.40 MHz):

| Resource | Used | Available |
| :--- | ---: | ---: |
| LUT4 (after packing) | 16 674 (72%) | 23 040 |
| ALU (carry) | 2 704 | 17 280 |
| Flip-flops | 5 610 (24%) | 23 040 |
| Block RAM (18 Kbit) | 40 (8 ROM + 32 TCM) | 56 |
| LUT-RAM (RAM16SDP4) | 52 | 2 880 |
| I/O | 47 | 85 |
| SoC clock | **16.69 MHz achieved, 12.5 MHz required: PASS** (no hold violations) | |
| Bitstream | `build/oss_gw5a/nucleus_tang_primer_25k.fs` (7.1 MB) | |

The UART still runs at 115200 baud: the boot ROM reads `SYSCTRL.CLK_FREQ_HZ` (12.5 MHz)
and programs `BAUD_DIV = 108` (0.5% error).

## 8. Two boards: the HIL-Link

Wire **pin n of PMOD J4 on board A to pin n of PMOD J5 on board B** for n = 1, 2, 3, 4, 7, 8,
and the same from B's J4 to A's J5, plus **one ground wire** (PMOD pin 5 or 11).

> [!CAUTION]
> Connect **ground only** between the boards. Never connect the 3V3 pins (PMOD 6 and 12)
> of two boards that are each powered from their own USB port.

Give the second board ID 1 with a jumper from J6 pin 10 to J6 pin 12, then load
`dual_board_hil_pingpong` on both (`make sim_hil` runs the same exchange in simulation
with the two boards on slightly different clocks).

## 9. Porting to another FPGA

`rtl/` is vendor-neutral SystemVerilog; everything board-specific lives under `fpga/`.

| Your board | Start from | Notes |
| :--- | :--- | :--- |
| Lattice ECP5/iCE40, AMD Artix-7 (LiteX, FuseSoC), Intel Cyclone | [top_generic_wb.sv](../fpga/generic_wishbone/top_generic_wb.sv) | Wishbone B4 master for your own peripherals |
| AMD Vivado/Zynq, Intel Platform Designer, Lattice Propel | [top_generic_axi.sv](../fpga/generic_axi4lite/top_generic_axi.sv) | AXI4-Lite master |

Checklist: drive `clk_i` at the frequency you pass as `CLK_FREQ_HZ` (the boot ROM sets the
baud rate from it), give `rst_ni` a synchronized active-low reset, constrain the UART, set
`TCM_KB` to what your block RAM allows, and use `MUL_FAST=1` if your tool infers DSPs.
Then run `make regress` once: the RTL you synthesize is the RTL that passed lockstep.

## 10. Testing without a board

| Command | What it runs |
| :--- | :--- |
| `make regress` | The whole SoC in Verilator, every instruction checked against the golden ISS |
| `make fuzz SEEDS=500` | 500 random programs in lockstep |
| `make sim_hil` | Two SoCs talking over the HIL-Link in one simulation |
| `pytest` | Boot ROM (flash, recovery, serial boot), contract sync, structure, HAL |
