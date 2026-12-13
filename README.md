<div align="center">

# Nucleus — Industrial-Grade Single-Chip 32-bit MS32 CPU SoC

**Open-Source Single-Chip Processor & Real-Time Microcontroller Architecture Built Natively on the Manuscript-32 (`MS32`) ISA**

[![Verification CI](https://github.com/utkarsh-manoj-pandey/nucleus/actions/workflows/ci.yml/badge.svg)](https://github.com/utkarsh-manoj-pandey/nucleus/actions/workflows/ci.yml)
[![Hardware License](https://img.shields.io/badge/Hardware_License-Apache--2.0_WITH_SHL--2.1-0066CC.svg)](./LICENSE)
[![ISA](https://img.shields.io/badge/ISA-Manuscript--32_v1.0.0_(146_Insns_%7C_58_CSRs)-0A66C2.svg)](https://github.com/utkarsh-manoj-pandey/manuscript)
[![FPGA Portability](https://img.shields.io/badge/FPGA-Wishbone_B4_%7C_AMBA_AXI4--Lite_%7C_2x_Tang_Primer_25K-10B981.svg)](./docs/FPGA_BRINGUP_AND_HIL_GUIDE.md)
[![Target OS](https://img.shields.io/badge/Target_RTOS-Plasma_RTOS-8B5CF6.svg)](https://github.com/utkarsh-manoj-pandey/plasma)

[About](#about-nucleus) · [Tri-Repo Ecosystem](#1-vertical-ecosystem-manuscript--nucleus--plasma) · [SoC Architecture](#2-single-chip-silicon-architecture) · [Memory & Peripherals](#3-global-memory-map--integrated-peripherals) · [Boot ROM & C99 HAL](#4-firmware-stack-stage-0-crc-32-boot-rom-bsp--c99-hal) · [FPGA & 2× Tang Primer 25K](#5-fpga-portability--2--sipeed-tang-primer-25k-bring-up) · [Verification](#6-verification--commands) · [Technical Manuals](#documentation-suite-technical-reference-manuals)

</div>

---

## About Nucleus

**Nucleus** ([/home/utkarsh/nucleus](file:///home/utkarsh/nucleus)) is a production-structured, open-source 32-bit CPU System-on-Chip written in clean synthesizable **SystemVerilog (`IEEE 1800-2017`)**. Instead of implementing an ad-hoc RISC-V clone or a toy classroom pipeline, Nucleus is co-designed across a clean vertical stack:

1. **ISA & Golden Model ([Manuscript](https://github.com/utkarsh-manoj-pandey/manuscript) / `/home/utkarsh/manuscript`):** Defines the `146`-instruction `MS32IMAB_Zfx` (+ optional IEEE-754 `F`) architecture, all `58` CSRs, all `12` synchronous exceptions, and automatically generates Nucleus's RTL decode package, reference decoder, formal SVA assertions, C headers, and linker layout.
2. **Single-Chip Silicon (`Nucleus`):** Integrates a deterministic `5`-stage scalar pipeline, hardware user/kernel stack shadowing (`AUTO_SP_SWAP`), `8`-region `LOCK`-capable MPU, `32`-line `PRIO_THRESH` CLIC + `64`-bit `TIMECMP`, `4` debug watchpoints, `16 KB` Boot ROM, `64/96 KB` True Dual-Port `ITCM/DTCM`, `3`-master crossbar with atomic `LR/SC` DMA snoop & bus timeout watchdog, **and `11` on-chip peripherals** (`UART0`, `GPIO`, `SPI0`/8 MB XIP Flash, `I2C0`, `DMA0`, Windowed `WDT`, 4-Ch `TIMER_PWM`, Hardware IEEE 802.3 `CRC_TRNG`, Dual-Board PMOD `HIL_LINK`, `SYSCTRL`, and optional `16`-bit `SDRAM`) cleanly on one chip.
3. **Real-Time OS Target ([Plasma RTOS](/home/utkarsh/plasma)):** Engineered to boot directly into preemptive hard-real-time scheduling (`clz` `O(1)` ready-bitmap lookup, single-cycle `AUTO_SP_SWAP`, canonical `144`-byte context frames, `WFI` low-power sleep, `LOCK`-protected kernel regions, and dual-board IPC over `HIL_LINK`).
4. **Universal FPGA Portability + 2 × Sipeed Tang Primer 25K Bring-Up:** Separates vendor-agnostic SoC IP from thin board wrappers supporting **Wishbone B4** (`Lattice/AMD/Intel/LiteX`), **AMBA AXI4-Lite** (`Vivado/Quartus/Propel`), and ready-to-build **Gowin EDA (`gw_sh`) + Open-Source (`yosys` + `nextpnr-himbaechel`)** flows for **2 × Sipeed Tang Primer 25K Dock (`GW5A-LV25MG121NES`)**.

> **GitHub Repository About Summary:** `Nucleus: Industrial-grade single-chip 32-bit MS32 CPU SoC — 5-stage core, 8-region MPU, 32-line CLIC, 11 peripherals, Wishbone B4/AXI4-Lite & Dual Tang Primer 25K HIL`

---

## Documentation Suite (Technical Reference Manuals)

| Manual | Audience & Engineering Coverage |
| :--- | :--- |
| [docs/ARCHITECTURE_TRM.md](file:///home/utkarsh/nucleus/docs/ARCHITECTURE_TRM.md) | **Silicon Architecture TRM:** `IF→ID→EX→MEM→WB` stage breakdown, hazard/forwarding/stall table, `2-cycle 4×18×18` DSP & `Zfx`, `32-cycle` constant-time divider, optional `FPU`, `AUTO_SP_SWAP`, `8`-region MPU priority algorithm, CLIC preemption, `LR/SC` + `DMA0` coherency, crossbar watchdog, and Plasma ABI contract |
| [docs/REGISTER_REFERENCE.md](file:///home/utkarsh/nucleus/docs/REGISTER_REFERENCE.md) | **Complete CSR & MMIO Register Reference:** Global address map, all `12` synchronous exception vectors, all **58 CSRs** (`0x000..0x7B2`), and bit-by-bit (`[31:0]`) reset & R/W/W1C definitions across all **11 peripheral blocks** |
| [docs/FPGA_BRINGUP_AND_HIL_GUIDE.md](file:///home/utkarsh/nucleus/docs/FPGA_BRINGUP_AND_HIL_GUIDE.md) | **FPGA Porting & 2 × Tang Primer 25K Guide:** Wishbone B4 / AXI4-Lite wrapper porting, `GW5A-25A` resource budgets, `.sdc` timing closure, `gw_sh` & open-source `yosys`+`nextpnr-himbaechel` synthesis flows, 8 MB Flash partitioning, and dual-board PMOD wiring safety |
| [docs/VERIFICATION_AND_SIGNOFF.md](file:///home/utkarsh/nucleus/docs/VERIFICATION_AND_SIGNOFF.md) | **5-Tier Industrial DV & Formal Plan:** Contract sync, SymbiYosys + Z3 formal properties (`Decoder`, `8-region MPU`, `CLIC`, `Crossbar`), standalone peripheral suite (`tb_periph_suite.sv`), differential `CommitRecord` cosim (`tb_nucleus_soc.sv`), and GitHub CI |
| [PROGRESS.md](file:///home/utkarsh/nucleus/PROGRESS.md) | **WBS Engineering Status & Roadmap:** Module-by-module build dashboard, resolved hardware/ISS bugs changelog, honest verification coverage boundary, and Phase B.6 → B.7 → Phase C checklist |

---

## 1. Vertical Ecosystem: Manuscript ↔ Nucleus ↔ Plasma

```text
  [1] /home/utkarsh/manuscript  (ISA Spec & Golden Verification — Apache-2.0)
      spec/ms32_isa.json (146 Insns, 0 Collisions, 58 CSRs, 12 Exceptions)
       │
       ├──► make sync (scripts/sync_manuscript.py)
       │     ├──► rtl/include/{ms32_isa_pkg.sv, ms32_decoder_ref.sv, ms32_decoder_sva.svh}
       │     └──► sw/include/{ms32_csr.h, ms32_abi.h, ms32_intrinsics.h, nucleus_tang_primer_25k.ld}
       │
       ▼
  [2] /home/utkarsh/nucleus     (Single-Chip CPU SoC Silicon — Apache-2.0 WITH SHL-2.1)
      ms32_core (IF->ID->EX->MEM->WB) + 8-Region MPU + 32-Line CLIC + 11 Peripherals
      + Wishbone B4 / AMBA AXI4-Lite Bridges + CRC-32 Boot ROM + C99 HAL + 2x Tang Primer 25K HIL
       │
       ├──► wb_* Trace Port ──► scripts/run_cosim.py ◄──► Manuscript Golden ISS (Diff Cosim)
       └──► MS32X Boot Contract / 144-byte CLIC Trap Frame / Strict C99 Peripheral Drivers
       │
       ▼
  [3] /home/utkarsh/plasma      (Preemptive Real-Time OS — Apache-2.0)
      O(1) CLZ Priority Scheduler, 64-bit TIMECMP Ticks, WFI Idle, MPU Tasks, HIL IPC
```

### Deep Architectural Coupling Between `/home/utkarsh/manuscript` & `/home/utkarsh/nucleus`

1. **Contract-Driven RTL Decode & SVA Assertions:** [sync_manuscript.py](file:///home/utkarsh/nucleus/scripts/sync_manuscript.py) exports `ms32_isa_pkg.sv`, `ms32_decoder_ref.sv`, and `ms32_decoder_sva.svh` directly from `ms32_isa.json`. [ms32_core.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_core.sv) instantiates `ms32_decoder_ref` directly in Stage `ID` alongside explicit `OP_DSP_R` fixed-field guards and `ms32_decoder_sva.svh` formal invariants — eliminating spec-to-RTL drift by construction.
2. **Orthogonal Fixed 32-Bit Encoding:** Because every `MS32` instruction (`R/I/S/B/U/J`) is strictly 32 bits wide and word-aligned, Nucleus requires zero compressed-instruction split-fetch parcel alignment buffers, achieving single-cycle `ITCM` Port A instruction supply with minimal LUT area.
3. **FPGA DSP & Bitmanip Mapping:**
   - [ms32_mul_dsp.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_mul_dsp.sv) implements `M` (`mul/mulh/mulhsu/mulhu`) plus all `20` `Zfx` DSP instructions (`qadd*`, `qsub*`, `q15mul`, `q31mul`, `add16`, `sub16`, `qadd16`, `qsub16`, `dot16`, `macc*`, `msub*`, `clracc`, `mfacclo/hi`, `mtacclo/hi`) backed by a `64-bit ACC` on a **2-cycle `4 × 18×18` DSP engine** (`~14%` of `GW5A-LV25`'s `28` DSP blocks).
   - [ms32_alu_shift.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_alu_shift.sv) executes base `I` ALU/barrel shifts and all `B` bitmanip operations (`clz`, `ctz`, `popcnt`, `rev`, `bitrev`, `sext.*`, `zext.h`, `rol`, `ror*`, `andn`, `orn`, `xnor`, `min/max*`, `bset*/bclr*/binv*/bext*`, `bfextu/s`) combinatorially in 1 cycle — directly powering Plasma RTOS `O(1)` scheduler lookups (`clz`).
4. **Silicon-Assisted RTOS Preemption, Security & Coherency:**
   - **Hardware `AUTO_SP_SWAP` ([ms32_regfile.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_regfile.sv)):** Atomic single-cycle `r2` (`sp`) shadow swap across `USP`/`KSP` on `M ↔ U` traps/returns.
   - **8-Region MPU ([ms32_mpu.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_mpu.sv)):** `256 B` Base+Limit protection with lowest-index priority (`Region 0` overrides `1..7`), irreversible `LOCK` bits, and non-speculative WB fault capture.
   - **32-Line CLIC + 64-Bit `TIMECMP` + `WFI` ([ms32_clic.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_clic.sv)):** Dynamic `4`-bit priorities (`PRIO_THRESH`), writable `IRQ_SW`, deterministic tickless wakeup, and Vectored Mode-1 jump slots (`vtbase + (16+irq)*4`).
   - **DMA-Coherent Atomics:** `DMA0` writes snoop `ms32_core` (`snoop_wr_valid_o`) to clear `LR.W` reservations; locked `AMO*.W` asserts `dmem_lock_i` to hold off `DMA0`.

---

## 2. Single-Chip Silicon Architecture

```text
+=====================================================================================================+
|                                nucleus_soc_top (Single-Chip SoC)                                    |
|                                                                                                     |
|  +------------------------------------------------------------+    +-----------------------------+  |
|  |       ms32_core (5-Stage IF -> ID -> EX -> MEM -> WB)      |    | Control, Safety & Debug     |  |
|  | - 2R1W Distributed S-SRAM Regfile + r2 AUTO_SP_SWAP        |===>| - ms32_mpu (8x 256B + LOCK) |  |
|  | - ms32_decoder_ref + OP_DSP_R Fixed Guard + Formal SVA     |    | - ms32_clic (32 IRQ + 64b)  |  |
|  | - ms32_alu_shift (Full I + B Bitmanip, 1-cycle)            |    | - ms32_triggers (4 HW Watch)|  |
|  | - ms32_mul_dsp (M + 20 Zfx, 64b ACC, 2-cyc 4x 18x18 DSP)   |    | - DCSR.STEP + wb_* Cosim    |  |
|  | - ms32_divider (Constant-Time 32-cycle, /0 & INT_MIN safe) |    +-----------------------------+  |
|  | - ms32_fpu (Optional ENABLE_FPU=1 IEEE-754 + 32x32 FPR)    |                                     |
|  +-----------------------------+------------------------------+                                     |
|                                | IMEM + DMEM (+ dmem_lock_o)                                        |
|                                v                                                                    |
|  +-----------------------------------------------------------------------------------------------+  |
|  |      nucleus_interconnect (3-Master Crossbar: IF > DMEM > DMA0 + Bus Timeout Watchdog)        |  |
|  +-----+-------------+-------------+----------------+---------------------------+----------------+  |
|        |             |             |                |                           |                   |
|        v             v             v                v                           v                   |
|   [BOOT_ROM]    [ITCM/DTCM]    [SDR SDRAM]     [SPI0 / XIP]             [On-Chip MMIO Fabric]       |
|    16 KB         64/96 KB      32 MB Opt.      8 MB NOR                - UART0     (0x0000, IRQ2)  |
|    8x18Kb        48x18Kb TDP   (0x2000_0000)   (0x3000_0000)            - GPIO      (0x1000, IRQ3)  |
|    IEEE CRC32    Zero-Wait                                              - SPI0      (0x2000, IRQ4)  |
|                                                                         - I2C0      (0x3000, IRQ5)  |
|  +------------------------------------------------------------------+   - DMA0      (0x4000, IRQ6)  |
|  | FPGA-Agnostic External Expansion (0xE000_0000 & 0xF001_0000+)    |   - WDT       (0x5000, IRQ8)  |
|  | -> Wishbone B4 Master (EXT_BUS_AXI4LITE=0)                       |   - TIMER_PWM (0x6000, IRQ9)  |
|  | -> AMBA AXI4-Lite Master (EXT_BUS_AXI4LITE=1)                    |   - CRC_TRNG  (0x7000, HW)    |
|  +------------------------------------------------------------------+   - HIL_LINK  (0x8000, IRQ7)  |
|                                                                         - SYSCTRL   (0xF000+EXIT)   |
+=====================================================================================================+
```

### Parameterizable Silicon Options (`nucleus_soc_top`)

| Parameter | Default | Options | Hardware Impact |
| :--- | :--- | :--- | :--- |
| `CLK_FREQ_HZ` | `50_000_000` | Any integer Hz | Feeds `SYSCTRL.CLK_FREQ_HZ`, dynamic Boot ROM `BAUD_DIV`, `I2C` divider, `WDT` default timeout, and `UPTIME_US` |
| `TCM_KB` | `96` | `64`, `96` | True Dual-Port `ITCM/DTCM` size (`32` or `48 × 18 Kb` B-SRAM blocks) |
| `ENABLE_FPU` | `1'b0` | `0`, `1` | `0` strips `ms32_fpu` (`0` LUTs); `1` includes `32×32` FPR + all `22` IEEE-754 single-precision instructions |
| `ENABLE_SDRAM` | `1'b0` | `0`, `1` | Enables on-chip `16`-bit SDR SDRAM controller (`0x2000_0000`) vs forwarding externally |
| `EXT_BUS_AXI4LITE` | `1'b0` | `0`, `1` | Selects **Wishbone B4 Master** (`0`) or **AMBA AXI4-Lite Master** (`1`) |
| `EXT_XIP_OVERRIDE` | `1'b0` | `0`, `1` | Switches `0x3000_0000` between physical SPI NOR Flash (`0`) and cosimulation external RAM (`1`) |
| `BUS_TIMEOUT_CYCLES` | `65535` | `1..65535` | Hardware bus watchdog limit trapping hung external transactions (`EXC_BUS_TIMEOUT = 11`) |

---

## 3. Global Memory Map & Integrated Peripherals

| Address Range | Size | Block / Peripheral | CLIC IRQ | Industrial Feature Summary |
| :--- | :--- | :--- | :--- | :--- |
| `0x0000_0000` | `16 KB` (`64 KB` win) | `BOOT_ROM` | — | Stage-0 Boot ROM: `BOARD_ID` UART banner, dynamic `BAUD_DIV`, IEEE 802.3 CRC-32 + bounds verification, Recovery fallback |
| `0x1000_0000` | `64 KB` / `96 KB` | `ITCM` / `DTCM` | — | Zero-wait True Dual-Port B-SRAM (`IF` Port A; `MEM`/`DMA0` Port B w/ `be[3:0]`) |
| `0x2000_0000` | Up to `32 MB` | `EXT_SDRAM` | — | `CAS=2`, 16-bit 2-beat burst SDR SDRAM controller w/ `DQM` & `7.8 us` refresh |
| `0x3000_0000` | `8 MB` | `XIP_FLASH` | — | Transparent `0x03` SPI NOR Flash XIP (`0x3020_0000` Primary, `0x3030_0000` Recovery) |
| `0xE000_0000` | `256 MB` | Expansion Bus | `IRQ[31:10]` | Wishbone B4 or AMBA AXI4-Lite (`0xF001_0000+` user slots also routed here) |
| CSR `0x052..55` | — | `CLIC TIMECMP` / `IRQ_SW` | `IRQ0`, `IRQ1` | 64-bit monotonic RTOS tick comparator + software context-switch IRQ |
| `0xF000_0000` | `4 KB` | `UART0` + `SIM_EXIT` (`0x0FFC`) | `IRQ2` | `16`-deep TX/RX FIFOs, BIST loopback (`CTRL[2]`), `FIFO_LEVEL`, `SIM_FAST_UART` |
| `0xF000_1000` | `4 KB` | `GPIO` | `IRQ3` | 32-bit bidirectional I/O w/ `OE`, 2-FF input sync, rising-edge IRQ & W1C |
| `0xF000_2000` | `4 KB` | `SPI0` Master | `IRQ4` | SPI Mode `0..3` (`CPOL`/`CPHA`), `4× CS_N`, shared with XIP Flash engine |
| `0xF000_3000` | `4 KB` | `I2C0` Master | `IRQ5` | Open-drain `START`/`STOP`/`WRITE`/`READ`/`ACK` quarter-period FSM |
| `0xF000_4000` | `4 KB` | `DMA0` Bus Master | `IRQ6` | 32-bit word copy across TCM/SDRAM/XIP/MMIO w/ CPU `LR/SC` snoop & atomic lock |
| `0xF000_5000` | `4 KB` | `WDT` Watchdog | `IRQ8` | Keyed (`"UNLK"`/`"WDT1"`), windowed feed guard, half-timeout pre-warning, irreversible `LOCK`, hard reset |
| `0xF000_6000` | `4 KB` | `TIMER_PWM` | `IRQ9` | 32-bit prescaled edge/center-aligned timer + `4` independent `pwm_o[3:0]` channels |
| `0xF000_7000` | `4 KB` | `CRC_TRNG` | — | Single-cycle 8/32-bit IEEE 802.3 CRC-32 (`0xEDB88320`) + whitened 64-bit PRNG |
| `0xF000_8000` | `4 KB` | `HIL_LINK` PMOD | `IRQ7` | Dual-board source-sync 4-bit crossed PMOD transceiver w/ 2-FF CDC, `16`-deep FIFOs, `TX/RX/ERR` counters |
| `0xF000_F000` | `4 KB` | `SYSCTRL` | — | `BOARD_ID`, `CLK_FREQ_HZ`, `RESET_CAUSE` (POR/SOFT/WDT), `SOC_CAPABILITY`, `UPTIME_US`, warm `RESET_SCRATCH` |

---

## 4. Firmware Stack: Stage-0 CRC-32 Boot ROM, BSP & C99 HAL

- **Stage-0 IEEE CRC-32 Boot ROM (`v1.1`, [boot_rom_stage0.s](file:///home/utkarsh/nucleus/sw/bootrom/boot_rom_stage0.s)):** Fits comfortably under `16 KB`; initializes `KSP`/`sp` (`0x1001_8000`), sets `UART0_BAUD_DIV = CLK_FREQ_HZ / 115200` (`434` @ `50 MHz`), prints `BOARD_ID`, verifies Primary (`0x3020_0000`) & Recovery (`0x3030_0000`) `MS32X` headers (`"MS32"` LE magic `0x3233534D`, overflow-checked ITCM bounds, 4-byte aligned entry, **full IEEE 802.3 CRC-32 digest**), relocates verified code into ITCM, fences, and jumps.
- **Startup & Vectored CLIC Frame ([crt0.s](file:///home/utkarsh/nucleus/sw/bsp/crt0.s), [trap_vector.s](file:///home/utkarsh/nucleus/sw/bsp/trap_vector.s)):** Mode-1 vectored slots (`IRQ0..IRQ15+`) + canonical `144`-byte Plasma context frame.
- **Strict C99 Peripheral HAL ([nucleus_mmap.h](file:///home/utkarsh/nucleus/sw/bsp/nucleus_mmap.h), [nucleus_hal.h](file:///home/utkarsh/nucleus/sw/drivers/nucleus_hal.h), [sw/drivers/*.c](file:///home/utkarsh/nucleus/sw/drivers/nucleus_uart.c)):** Clean C99 drivers verified zero-warning under `gcc -std=c99 -Wall -Wextra -Werror`.
- **Self-Checking ISA & Trap Diagnostic ([soc_isa_diag.s](file:///home/utkarsh/nucleus/sw/tests/soc_isa_diag.s)):** Verifies `M`, `B`, `Zfx`, `LR.W/SC.W/AMOADD.W`, User↔Kernel `AUTO_SP_SWAP`, `SYSCALL`, and hardware `EXC_MPU_FAULT` trapping against Manuscript's Golden ISS.

---

## 5. FPGA Portability & 2 × Sipeed Tang Primer 25K Bring-Up

### Portable Across Any FPGA Vendor
- **Wishbone B4 Boards (`Lattice ECP5/iCE40`, `AMD Artix-7 LiteX`, `Intel Cyclone`):** Use [top_generic_wb.sv](file:///home/utkarsh/nucleus/fpga/generic_wishbone/top_generic_wb.sv).
- **AMBA AXI4-Lite Boards (`AMD Vivado / Zynq`, `Intel Platform Designer`, `Lattice Propel`):** Use [top_generic_axi.sv](file:///home/utkarsh/nucleus/fpga/generic_axi4lite/top_generic_axi.sv).

### Primary Hardware: 2 × Sipeed Tang Primer 25K Dock (`GW5A-LV25MG121NES`)
With `TCM_KB=96, ENABLE_FPU=0`, Nucleus allocates `8` B-SRAMs (`BOOT_ROM`) + `48` B-SRAMs (`ITCM/DTCM`) = `56/56` B-SRAMs and `4/28` DSPs (drop `TCM_KB=64` to keep `16` B-SRAMs free for custom accelerators).

| Signal Group | Tang Primer 25K Balls (`LVCMOS33`) | Dual-Board / Constraint Notes |
| :--- | :--- | :--- |
| Clock (`50 MHz`) & Buttons | `clk_50m_i=E2`, `btn_s1_i=H11` (RST), `btn_s2_i=H10` | `20.000 ns` SDC period (`0.35 ns` setup / `0.15 ns` hold uncertainty) |
| USB-C BL616 `UART0` | `uart_rx_i=B3`, `uart_tx_o=C3` | `115200 8N1` host terminal |
| LEDs (`Heartbeat`, `Halted`) | `E8`, `C11` | `E8` = heartbeat XOR `pwm_o[0]` |
| On-Board `8 MB` SPI Flash | `cs_n=K10`, `sck=L10`, `mosi=M9`, `miso=K9` | Gowin Dual-Purpose SPI/DONE/READY enabled as GPIO |
| `HIL_LINK` TX → Peer RX | `clk=G11`, `dat=B11,D10,D11,G10`, `val=B10` | Cross-wire Board A TX → Board B RX (`J11,C10,A10,A11,J10,E10`) |
| `board_id_strap_i` | `F10` (`PULL_MODE=DOWN`) | Board #0 = `GND`, Board #1 = `3.3V` |

> [!CAUTION]
> **Critical Hardware Safety Warning:** Cross-wiring 2 × Tang Primer 25K Dock boards on PMOD1 `HIL_LINK` requires **common `GND` ONLY** — **NEVER connect the two `3.3V` power pins together** while both boards have separate USB power. Verify pins against `Tang_Primer_25K_Dock_60033_Schematic.pdf`.

---

## 6. Verification & Commands

```bash
make sync          # Sync Manuscript SV/C/LD headers & assemble Boot ROM + examples
pytest -v          # Contract sync, Boot ROM CRC-32 + fallback, ISS diag, C99 HAL & hygiene
make hal_check     # gcc -std=c99 -Wall -Wextra -Werror check on all C drivers
make lint          # Verilator --lint-only -Wall across all 28 RTL modules
make sim_periph    # Standalone SV verification (CRC-32 KAT, UART BIST, PWM, WDT, HIL)
make cosim         # Differential CommitRecord cosim vs Manuscript Golden ISS (5 CRTG seeds)
make sim_hil       # Dual-board async clock (50.0 MHz vs 49.5 MHz) PMOD ping-pong testbench
make formal        # SymbiYosys + Z3 formal proof (Decoder, 8-region MPU, CLIC, Crossbar)
make gowin         # Synthesize Tang Primer 25K bitstream (gw_sh)
make oss_gowin     # Open-source Yosys + nextpnr-himbaechel + gowin_pack GW5A build
python3 push_to_github.py --dry-run    # Preview staged files & run full pytest gate
python3 push_to_github.py --wait-ci    # Commit, push to GitHub, update About metadata & watch CI
```

*(Coverage Transparency: On hosts without `verilator`, `iverilog`/`vvp`, `sby`, or `gw_sh`, `pytest -v` executes the `10` static, contract, C99 HAL, and ISS Boot ROM tests and cleanly skips the `2` EDA-tool tests; GitHub Actions [ci.yml](file:///home/utkarsh/nucleus/.github/workflows/ci.yml) runs Verilator lint and `make sim_periph` on Linux CI runners.)*

---

## 7. Open-Source Licensing (`SHL-2.1` + `Apache-2.0`)

Following Manuscript's [LICENSING_STRATEGY.md](file:///home/utkarsh/manuscript/docs/LICENSING_STRATEGY.md):
- **Nucleus (`/home/utkarsh/nucleus`) → `Apache-2.0 WITH SHL-2.1` ([LICENSE](file:///home/utkarsh/nucleus/LICENSE), [NOTICE](file:///home/utkarsh/nucleus/NOTICE)):** Solderpad Hardware License v2.1 explicitly extends Apache-2.0 to SystemVerilog RTL, synthesis netlists, FPGA bitstreams, and fabricated chips with full commercial and patent clarity.
- **Manuscript & Plasma → `Apache-2.0`:** Maximizes reuse for toolchain compilers, golden simulators, SDK headers, and Plasma RTOS kernel/drivers.
