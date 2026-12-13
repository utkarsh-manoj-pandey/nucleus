# FPGA Portability & Dual Tang Primer 25K Dock Bring-Up Guide

**Document ID:** `NUCLEUS-GUIDE-FPGA-1.1`
**Primary Silicon Target:** 2 × Sipeed Tang Primer 25K Dock (`GW5A-LV25MG121NES`) | **Generic Buses:** Wishbone B4 & AMBA AXI4-Lite

---

## 1. Universal FPGA Portability Architecture

Nucleus cleanly isolates board-level reset synchronization, PLL clock generation, bidirectional tristate `IOBUF` pads, and pinout constraints under [fpga/](file:///home/utkarsh/nucleus/fpga), keeping 100% of core and SoC IP ([rtl/](file:///home/utkarsh/nucleus/rtl)) pure `IEEE 1800-2017` SystemVerilog without proprietary vendor primitives.

| Target Platform | Top Wrapper Module | External Expansion Interface | Bridge RTL |
| :--- | :--- | :--- | :--- |
| **Lattice ECP5 / iCE40, AMD Artix-7 (LiteX / FuseSoC), Intel Cyclone V** | [top_generic_wb.sv](file:///home/utkarsh/nucleus/fpga/generic_wishbone/top_generic_wb.sv) | **Wishbone B4 Master** (`EXT_BUS_AXI4LITE=0`) | [nucleus_wb_bridge.sv](file:///home/utkarsh/nucleus/rtl/bus/nucleus_wb_bridge.sv) |
| **AMD Vivado / Zynq PS-PL, Intel Platform Designer, Lattice Propel** | [top_generic_axi.sv](file:///home/utkarsh/nucleus/fpga/generic_axi4lite/top_generic_axi.sv) | **AMBA AXI4-Lite Master** (`EXT_BUS_AXI4LITE=1`) | [nucleus_axi4lite_bridge.sv](file:///home/utkarsh/nucleus/rtl/bus/nucleus_axi4lite_bridge.sv) |
| **Sipeed Tang Primer 25K Dock (`GW5A-LV25MG121NES`)** | [top_tang_primer_25k.sv](file:///home/utkarsh/nucleus/fpga/tang_primer_25k/top_tang_primer_25k.sv) | Single-chip SoC + Dual-Board PMOD `HIL_LINK` | [rst_sync.sv](file:///home/utkarsh/nucleus/fpga/common/rst_sync.sv) |

### Wishbone B4 & AMBA AXI4-Lite Integration Notes
- External expansion maps `0xE000_0000..0xEFFF_FFFF` (256 MB custom accelerators) and `0xF001_0000+` (user MMIO), plus `0x2000_0000..0x23FF_FFFF` whenever `ENABLE_SDRAM=0`.
- **Timeout Safety:** Never drop a stalled Wishbone/AXI slave silently — `nucleus_interconnect` automatically bounds any external stall to `BUS_TIMEOUT_CYCLES` (`65535`) and traps cleanly to `EXC_BUS_TIMEOUT (11)`.
- **Atomic Lock:** `wb_lock_o` stays high whenever `ms32_core` issues locked `AMO*.W` read-modify-write sequences.

---

## 2. Sipeed Tang Primer 25K Dock (`GW5A-LV25MG121NES`) Resource & Clock Engineering

| `GW5A-LV25` Silicon Resource | Available on Die | Nucleus Config (`TCM_KB=96, FPU=0`) | Nucleus Config (`TCM_KB=64, FPU=0`) |
| :--- | :--- | :--- | :--- |
| `LUT4` Logic Elements | `23,040` | Compact 5-stage core + 11 peripherals | Identical core/peripherals; even higher PnR slack |
| `18 Kb` B-SRAM Blocks | `56` (`1,008 Kb`) | `8` (`BOOT_ROM`) + `48` (`ITCM/DTCM`) = `56/56` | `8` (`BOOT_ROM`) + `32` (`TCM`) = `40/56` (`16` free) |
| `MULT18X18` DSP Blocks | `28` | `4/28` (`ms32_mul_dsp` `M` + `20` `Zfx` ops) | `4/28` (`14%`) |
| Distributed S-SRAM | Logic Slices | `32×32` GPR file (`ms32_regfile`) | `32×32` GPR file |

### Timing Constraints Summary ([tang_primer_25k.sdc](file:///home/utkarsh/nucleus/fpga/tang_primer_25k/tang_primer_25k.sdc))
- Primary `50 MHz` crystal (`clk_50m_i` on ball `E2`): `20.000 ns` period (`0.350 ns` setup / `0.150 ns` hold clock uncertainty).
- Derived clocks: `spi_sck_clk` (`div/4` on `flash_sck_o`) and `hil_tx_clk` (`div/4` on `hil_tx_clk_o`).
- Asynchronous false paths cleanly declared on debounced buttons (`btn_s1_i`, `btn_s2_i`), strap (`board_id_strap_i`), UART (`uart_rx_i`), GPIO pads, and `hil_rx_*` inputs (all synchronized internally via 2-FF flip-flop chains).

---

## 3. Synthesis, Bitstream Build & Programming Flows

### Flow A: Official Gowin EDA CLI (`gw_sh`)
1. Run `make sync` to guarantee up-to-date `bootrom.word.hex` & SV headers.
2. Execute `make gowin` (`gw_sh fpga/tang_primer_25k/build_gowin.tcl`).
   *(Script configures `-verilog_std sysv2017` and sets `-use_mspi_as_gpio 1`, `-use_sspi_as_gpio 1`, `-use_done_as_gpio 1`, `-use_ready_as_gpio 1` so on-board SPI NOR Flash XIP pins function in user mode.)*
3. Inspect PnR timing report inside `impl/pnr/` verifying zero negative slack on `clk_50m`.
4. Flash FPGA SRAM or internal configuration Flash:
   ```bash
   openFPGALoader -b tangprimer25k impl/pnr/nucleus_tang_primer_25k.fs
   ```

### Flow B: 100% Open-Source Toolchain (`Yosys + nextpnr-himbaechel + gowin_pack`)
```bash
./fpga/tang_primer_25k/build_oss_gw5a.sh          # Synthesize, PnR @ 50 MHz, Pack .fs
./fpga/tang_primer_25k/build_oss_gw5a.sh --flash  # Program via openFPGALoader
```

---

## 4. Physical Dual-Board Tang Primer 25K HIL Bring-Up & Safety

### Pin-to-Pin Cross Wiring Diagram ([tang_primer_25k.cst](file:///home/utkarsh/nucleus/fpga/tang_primer_25k/tang_primer_25k.cst))

| Direction | Board #0 (`ID=0`, `F10=GND`) | Jumper Wire | Board #1 (`ID=1`, `F10=3.3V`) | Function |
| :--- | :--- | :--- | :--- | :--- |
| `0 → 1` | `G11` (`hil_tx_clk_o`) | `----->` | `J11` (`hil_rx_clk_i`) | Forwarded nibble clock (`sys_clk/4`) |
| `0 → 1` | `G10` (`hil_tx_data_o[0]`) | `----->` | `J10` (`hil_rx_data_i[0]`) | Data nibble bit 0 |
| `0 → 1` | `D11` (`hil_tx_data_o[1]`) | `----->` | `A11` (`hil_rx_data_i[1]`) | Data nibble bit 1 |
| `0 → 1` | `D10` (`hil_tx_data_o[2]`) | `----->` | `A10` (`hil_rx_data_i[2]`) | Data nibble bit 2 |
| `0 → 1` | `B11` (`hil_tx_data_o[3]`) | `----->` | `C10` (`hil_rx_data_i[3]`) | Data nibble bit 3 |
| `0 → 1` | `B10` (`hil_tx_valid_o`) | `----->` | `E10` (`hil_rx_valid_i`) | Frame active strobe |
| `1 → 0` | `J11` (`hil_rx_clk_i`) | `<-----` | `G11` (`hil_tx_clk_o`) | Reverse clock |
| `1 → 0` | `J10/A11/A10/C10` (`rx_data`) | `<-----` | `G10/D11/D10/B11` (`tx_data`) | Reverse 4-bit data nibble |
| `1 → 0` | `E10` (`hil_rx_valid_i`) | `<-----` | `B10` (`hil_tx_valid_o`) | Reverse valid strobe |
| **Ref** | **`GND`** | `======` | **`GND`** | **MANDATORY COMMON REFERENCE ONLY** |

> [!CAUTION]
> **ELECTRICAL HAZARD GUARD:** Connect **common `GND` ONLY** between the two Tang Primer 25K boards! **NEVER connect the two `3.3V` rails together** when both docks are plugged into USB ports — regulator contention can permanently damage LDOs on the boards. Always cross-verify PMOD pin locations against `Tang_Primer_25K_Dock_60033_Schematic.pdf`.

### Step-by-Step Bring-Up Procedure & Serial Console
1. Connect both boards via USB-C and identify their serial UART devices (`/dev/ttyUSB0`, `/dev/ttyUSB1`, etc.).
2. Open two terminals at `115200 8N1`:
   ```bash
   picocom -b 115200 /dev/ttyUSB0   # or `tio /dev/ttyUSB0 -b 115200`
   ```
3. Flash firmware (`*.ms32x`) into external 8 MB SPI NOR Flash (`0x3020_0000` Primary, `0x3030_0000` Recovery):
   ```bash
   openFPGALoader -b tangprimer25k -f --offset 0x200000 build/fw/dual_board_hil_pingpong.ms32x
   ```
4. Press `S1` (`H11` Reset) on both boards and verify Stage-0 Boot ROM prints:
   - Board #0: `[NUCLEUS] MS32IMAB_Zfx SoC Stage-0 Boot ROM v1.1 Board=0x00`
   - Board #1: `[NUCLEUS] MS32IMAB_Zfx SoC Stage-0 Boot ROM v1.1 Board=0x01`
   - Followed by: `[NUCLEUS] Verified MS32X image -> Jumping to ITCM`!
