# FPGA bring-up guide

**Applies to:** Nucleus v3.0 (2026-12-23)

From a fresh checkout to a program running on an FPGA board, and how to move Nucleus to a board
that is not listed here. To try it without a board, use the
[virtual board](VIRTUAL_BOARD_AND_DEBUGGING.md).

> [!IMPORTANT]
> The bitstreams below build and meet timing, but **none has been run on a physical board yet**.
> Pins come from the board makers' published files, not from measurement. If something does not
> behave as described here, §8 has a list of things to check, and a bug report is welcome.

| Board | FPGA | Build command | SoC clock | Status |
| :--- | :--- | :--- | ---: | :--- |
| Sipeed Tang Primer 25K with Dock | Gowin GW5A-LV25 | `make oss_gowin` | 25 MHz | Bitstream builds, timing met |
| Radiona ULX3S | Lattice ECP5 (12F to 85F) | `make ulx3s` | 25 MHz | Bitstream builds for the 85F, timing met |
| Any other | | see §9 | | Wishbone and AXI4-Lite wrappers |

## 1. What you need

| Item | Notes |
| :--- | :--- |
| The board | On the Tang Dock, one USB-C cable carries programming and the serial port |
| [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build/releases) | Unpack it and put its `bin/` on your `PATH`. It has every tool used here |
| Python 3.10 or newer | The loader and the debugger need no extra packages on Linux; install `pyserial` on other systems |
| [Manuscript](https://github.com/utkarsh-manoj-pandey/manuscript) next to this repository | Assembler and golden model. Set `MANUSCRIPT_DIR` if it is somewhere else |

## 2. Tang Primer 25K: build and program

```bash
make synth        # synthesis only, prints how full the chip is (about a minute)
make oss_gowin    # the whole flow, down to build/oss_gw5a/nucleus_tang_primer_25k.fs
make flash        # the same, then loads it over USB. Gone after power-off
./fpga/tang_primer_25k/build_oss_gw5a.sh --flash-persist    # writes it to the board's flash instead
```

The script stops with an error if the design does not fit, does not route, or misses timing.

| Variable | Default | Effect |
| :--- | :--- | :--- |
| `SEED` | `"6 4 8 3 2"` | Placement seeds, tried in order until one meets timing |
| `SYS_CLK_DIV` | 2 | SoC clock = 50 MHz / this. Use 4 (12.5 MHz) for twice the timing margin |
| `TCM_KB` | 64 | 32 or 64. More does not fit |
| `SDRAM` | 0 | 1 adds the controller for the Sipeed SDRAM module on J3 (§6) |
| `BOOT_HEX` | the normal ROM | Another boot ROM, for example with a [secure boot key](SECURITY.md) |
| `OUT_DIR` | `build/oss_gw5a` | Where the results go |

### Results

Open-source flow, OSS CAD Suite 2026-12-21, `TCM_KB=64`, instruction cache and debugger included:

| Resource | Used | Available |
| :--- | ---: | ---: |
| LUT4 | 17 274 (75%) | 23 040 |
| Carry logic (ALU) | 2 794 (16%) | 17 280 |
| Flip-flops | 5 959 (26%) | 23 040 |
| Block RAM, 18 Kbit | 43 (77%): 32 TCM, 8 boot ROM, 3 cache | 56 |
| I/O | 49 | 85 |
| **SoC clock** | **26.0 MHz reached, 25 MHz needed** | |

The margin is small. Of seven seeds tried on this netlist, five met 25 MHz (25.5 to 26.3 MHz) and two just
missed it (24.7 and 24.9 MHz). Any change to the design changes the result for every seed, so the script
tries several. If your own changes miss timing with all of them, build with `SYS_CLK_DIV=4`:
12.5 MHz leaves plenty of room.

### Why the flow is set up this way

Each of these came from a build that failed.

* **yosys-slang** reads the source. Yosys's own parser cannot handle the SystemVerilog packages.
* **`booth` and `-nowidelut`**: the open flow cannot use the GW5A's hard multipliers, so they are
  built from logic. These two options make that about 45% smaller.
* **`--placer-heap-beta 0.6 --router router2 --router2-alt-weights`**: with the default settings
  this design cannot be placed or never finishes routing.
* **The script watches the router.** Sometimes one connection cannot be made and nextpnr repeats itself
  forever. The script then stops it and tries the next seed.
* **Two flip-flops at a fixed position** (`X89Y28`, in the board top). The chip's global-reset cell
  uses a wire there that nextpnr may also give to other flip-flops, and routing then fails. The
  comment in the source has the details.

### With the Gowin IDE

`make gowin` runs [build_gowin.tcl](../fpga/tang_primer_25k/build_gowin.tcl), which sets the
device, the language version and the dual-purpose pins. Gowin's tool can use the hard
multipliers, so `MUL_FAST=1` is worth setting. **This flow has not been run for v3.0**, because
the vendor tool was not available.

## 3. Tang Primer 25K: pins

| Function | Port | Ball(s) | Notes |
| :--- | :--- | :--- | :--- |
| Clock | `clk_50m_i` | E2 | 50 MHz, divided by 2 |
| Reset | `btn_s1_ni` | H11 | Button **S1**. Power-on reset lasts another 2.6 ms |
| User button | `btn_s2_ni` | H10 | Button **S2**, `GPIO[0]`, reads 1 when pressed. Held during reset: wait for a program on the UART |
| UART0 | `uart_rx_i`, `uart_tx_o` | B3, C3 | Through the Dock's USB-C, 115200 8N1. Console, loader and debugger |
| LEDs | `led_ready_no`, `led_done_no` | E8, D7 | READY blinks while the CPU runs, DONE lights when it has halted |
| SPI flash | `flash_*` | E6, E7, D6, E5, D5, E4 | CS, SCK, MOSI, MISO, WP, HOLD, on the module |
| HIL-Link out | PMOD **J4** pins 1, 2, 3, 4, 7, 8 | G11, D11, B11, C11, G10, D10 | clock, data 0 to 3, valid |
| HIL-Link in | PMOD **J5** pins 1, 2, 3, 4, 7, 8 | A11, E11, K11, L5, A10, E10 | clock, data 0 to 3, valid |
| I²C0 | PMOD **J6** pins 1, 2 | F5, G7 | SCL, SDA. Add 4.7 kΩ pull-ups to 3V3 |
| `GPIO[4:1]` | J6 pins 3, 4, 7, 8 | H8, H5, G5, G8 | `GPIO[1]` is pin 3 |
| PWM0 | J6 pin 9 | H7 | |
| Board ID | J6 pin 10 | J5 | Open = board 0, jumper to pin 12 (3V3) = board 1 |
| SDRAM | header J3 | see the `.cst` file | Only with `SDRAM=1` |

Sources for every pin: [VERIFICATION_AND_SIGNOFF.md §6](VERIFICATION_AND_SIGNOFF.md#6-board-pin-provenance-tang-primer-25k-dock).

## 4. First program

No flash writing is needed. The boot ROM takes programs over the USB serial port:

```bash
make flash
make load PORT=/dev/ttyUSB1 PROG=sw/examples/hello_serial.s
```
```text
[load] MS32X v1: load=0x10000000 entry=0x10000000 size=526 B crc=0xC71A60D1
[NUCLEUS] MS32 v1.0.1 SoC Stage-0 Boot ROM v3.0 Board=0x00
[NUCLEUS] SERIAL BOOT ready: [load] OK C71A60D1  (550 bytes, ...) - running
Hello from Nucleus - a 32-bit SoC running the Manuscript-32 ISA
```

The loader resets the CPU through the debug link. If that is not possible, because the port is
locked or an older bitstream is loaded, it asks you to press S1.

The Dock shows up as two serial ports, and the UART is usually the second: `/dev/ttyUSB1` on
Linux, the higher COM number on Windows. `PROG` can be a `.s` source file or a finished `.ms32x`
image. `make debug PORT=/dev/ttyUSB1` opens the
[debugger](VIRTUAL_BOARD_AND_DEBUGGING.md#2-debug-a-program) on the same port.

**What the boot ROM does after reset:**

1. If S2 is held, or a byte is already waiting on the UART, it waits for a program there.
2. Otherwise it tries the flash image at `0x3020_0000`, then the recovery image at `0x3030_0000`.
   An image must have the right magic number, fit into the TCM, have an aligned entry address and
   a correct CRC-32. With secure boot it also needs a valid signature.
3. If neither is good, it waits for a program on the UART.

| Reply | Meaning |
| :--- | :--- |
| `OK <crc>` | Accepted and started |
| `ERR 01` | Bad header: wrong magic, does not fit, or entry not aligned |
| `ERR 02` | CRC does not match: transmission error |
| `ERR 03` | Secure boot: signature or security version refused |

## 5. Start a program from flash

```bash
PYTHONPATH=../manuscript python3 -m manuscript asm app.s -o build/app.ms32x --base 0x10000000 --format ms32x
openFPGALoader -b tangprimer25k -f --offset 0x200000 build/app.ms32x     # primary image
openFPGALoader -b tangprimer25k -f --offset 0x300000 build/app.ms32x     # recovery image
```

The bitstream is at the start of the same flash chip (7.2 MB as a file, much less as data). Never
write an image below `0x200000`.

## 6. SDRAM on the Tang Dock

The controller is for the 32 MB module that Sipeed sells for header J3 (Winbond W9825G6KH, 16
bits wide). It is off by default. To use it:

```bash
SDRAM=1 OUT_DIR=build/oss_gw5a_sdram ./fpga/tang_primer_25k/build_oss_gw5a.sh
```

It uses 17 456 LUT4 instead of 17 274 and reached **26.2 MHz where 25 MHz is needed**. Three of five
seeds met timing.

The memory is at `0x2000_0000`. The window is 64 MB, so the same 32 MB appear twice. Programs can run
from it: instruction fetches go through the cache. `SYSCTRL.SOC_CAPABILITY` bit 7 tells software
that the controller is there.

The module must connect the two byte-mask pins (DQM), as Sipeed's does. MiSTer-style modules wire
them differently and will not work.

## 7. ULX3S

```bash
make ulx3s                          # 85F board
DEVICE=45k make ulx3s               # 12k, 25k, 45k or 85k; only 85k has been built
./fpga/ulx3s/build.sh --flash       # build and load
```

With `TCM_KB=96` and hardware multipliers (`MUL_FAST=1`) on the 85F: 17 722 of 83 640 LUT4, 5 533
flip-flops, 59 of 208 block RAMs, 4 of 156 multipliers, and **28.6 MHz reached where 25 MHz is needed**.

| Function | Where |
| :--- | :--- |
| Console, loader, debugger | USB port US1 (FT231X), 115200 8N1 |
| Reset | PWR button |
| `GPIO[0]` | FIRE1. Held during reset: wait for a program on the UART |
| LEDs | D0 to D5 = `GPIO[13:8]`, D6 = halted, D7 blinks while running |
| Boot flash | The configuration flash, the same image addresses as above |
| `GP`/`GN` 0 to 6 | I²C (0), PWM (1), `GPIO[4:1]` (2 and 3), HIL-Link out (4 to 6) |

The board's own SDRAM is not connected yet.

## 8. If it does not work

| What you see | Check |
| :--- | :--- |
| No LED at all | Was the bitstream loaded? `make flash` ends with openFPGALoader's own message. Is the module seated in the Dock? |
| READY blinks, no text | The other serial port; 115200 baud; press S1 while the terminal is open |
| Unreadable text | The clock: `SYS_CLK_DIV` must be the one the bitstream was built with, because the ROM derives the baud rate from it |
| `ERR 02` again and again | Cable or USB hub. Try a small program first |
| Works warm, fails cold, or the other way round | Timing: build with `SYS_CLK_DIV=4` and compare |
| The loader keeps asking for S1 | Normal with secure boot. Otherwise the firmware locked the debug port |

## 9. Another FPGA board

Everything under `rtl/` is plain SystemVerilog without vendor cells. Board-specific parts are in
`fpga/`.

1. Start from [top_ulx3s.sv](../fpga/ulx3s/top_ulx3s.sv), the shortest complete example. To put
   Nucleus into a larger design, start from the wrapper for
   [Wishbone B4](../fpga/generic_wishbone/top_generic_wb.sv) or
   [AXI4-Lite](../fpga/generic_axi4lite/top_generic_axi.sv).
2. Connect a clock and pass its frequency as `CLK_FREQ_HZ`. The boot ROM sets the baud rate from it.
3. Give `rst_ni` an active-low reset through [rst_sync.sv](../fpga/common/rst_sync.sv).
4. Connect the UART. This is the only interface you need for the console, the loader and the
   debugger.
5. Choose `TCM_KB` (a multiple of 32) to suit the block RAM, and `MUL_FAST=1` if your tool can use
   hard multipliers.
6. Look at the timing report. The open flow reaches about 27 MHz on both boards above.

Room needed: about 17 000 LUT4 and 43 block RAMs of 18 Kbit with 64 KB of TCM. `ENABLE_ICACHE=0`,
`ENABLE_DEBUG=0` and `TCM_KB=32` make it smaller.

## 10. Two boards: the HIL-Link

Connect pin n of PMOD J4 on board A to pin n of PMOD J5 on board B, for n = 1, 2, 3, 4, 7 and 8,
the same from B's J4 to A's J5, and **one ground wire** (PMOD pin 5 or 11).

> [!CAUTION]
> Connect ground only. Never connect the 3V3 pins (PMOD 6 and 12) of two boards that each have
> their own USB power.

Make the second board number 1 with a jumper from J6 pin 10 to J6 pin 12, and load Manuscript's
demo on both, board 1 first:

```bash
make load PORT=/dev/ttyUSB3 PROG=../manuscript/examples/dual_board_hil_pingpong.s
make load PORT=/dev/ttyUSB1 PROG=../manuscript/examples/dual_board_hil_pingpong.s
```

`make sim_hil` runs the same exchange in simulation, with two boards whose clocks differ slightly.
