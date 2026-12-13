# Nucleus — Industrial-Grade Single-Chip 32-bit MS32 CPU SoC

[![Hardware License](https://img.shields.io/badge/Hardware_License-Apache--2.0_WITH_SHL--2.1-blue.svg)](./LICENSE)
[![ISA](https://img.shields.io/badge/ISA-Manuscript--32_v1.0.0_(146_Insns_%7C_58_CSRs)-0A66C2.svg)](../manuscript)
[![FPGA Portability](https://img.shields.io/badge/FPGA-Wishbone_B4_%7C_AMBA_AXI4--Lite_%7C_2x_Tang_Primer_25K-10B981.svg)](./docs/FPGA_BRINGUP_AND_HIL_GUIDE.md)
[![Target OS](https://img.shields.io/badge/Target_RTOS-Plasma_RTOS-8B5CF6.svg)](../plasma)

**Nucleus** (`/home/utkarsh/nucleus`) is an industrial-grade, open-source, single-chip 32-bit System-on-Chip written in pure synthesizable **SystemVerilog (`IEEE 1800-2017`)** on top of the custom **Manuscript-32 (`MS32`)** Instruction Set Architecture ([/home/utkarsh/manuscript](file:///home/utkarsh/manuscript)), engineered to host **Plasma RTOS** ([/home/utkarsh/plasma](file:///home/utkarsh/plasma)).

Every aspect of the silicon is structured like a commercial semiconductor IP & MCU SoC product — not a bare-minimum academic softcore:
- **Zero-Drift Machine-Generated ISA Contract:** Opcodes, `funct11`/`funct6` fields, all `58` CSRs, `12` synchronous exception IDs, SVA formal decoder properties, linker memory maps, and C/ASM headers are auto-synchronized directly from Manuscript's canonical `spec/ms32_isa.json`.
- **Single-Chip Microcontroller + Real-Time Core:** Integrates a `5`-stage scalar `MS32IMAB_Zfx` (+ optional IEEE-754 `F`) processor core, hardware stack bank-swap (`AUTO_SP_SWAP`), `8`-region `LOCK`-capable MPU, `32`-line `PRIO_THRESH` CLIC + `64`-bit `TIMECMP`, `4` hardware debug triggers, `16 KB` CRC-32 Stage-0 Boot ROM, `64/96 KB` True Dual-Port `ITCM/DTCM`, `3`-master crossbar with atomic lock & DMA coherency snooping, **and `11` integrated peripheral/memory engines** (`UART0`, `GPIO`, `SPI0`/8 MB XIP Flash, `I2C0`, `DMA0`, Windowed `WDT`, 4-Ch `TIMER_PWM`, Hardware IEEE 802.3 `CRC_TRNG`, Dual-Board PMOD `HIL_LINK`, `SYSCTRL`, and optional `16`-bit `SDRAM`).
- **Any-FPGA Portability + 2 × Sipeed Tang Primer 25K HIL:** Vendor-agnostic RTL exports standard **Wishbone B4 Master** or **AMBA AXI4-Lite Master** expansion buses via isolated wrappers (`fpga/generic_wishbone`, `fpga/generic_axi4lite`), while shipping production pin/timing/Gowin/Open-Source Synthesis flows (`gw_sh` and `yosys` + `nextpnr-himbaechel`) tuned for **2 × Sipeed Tang Primer 25K Dock (`GW5A-LV25MG121NES`)** linked over physical PMOD cables.
- **Production Firmware BSP & C99 HAL:** Includes an IEEE 802.3 CRC-32 verifying Stage-0 Boot ROM (`Primary` @ `0x3020_0000` with automatic `Recovery` @ `0x3030_0000` fallback), Vectored Mode-1 startup & `144`-byte Plasma RTOS context switch trampoline (`crt0.s`, `trap_vector.s`), strict `-Wall -Wextra -Werror` C99 drivers for every peripheral, and self-checking assembly diagnostics.

---

## Documentation Index (Technical Reference Manuals)

| Manual | Audience & Scope |
| :--- | :--- |
| [docs/ARCHITECTURE_TRM.md](file:///home/utkarsh/nucleus/docs/ARCHITECTURE_TRM.md) | **Silicon Architecture TRM:** Pipeline hazard & forwarding matrix, `2`-cycle `4×18×18` DSP & `Zfx` datapath, `32`-cycle constant-time divider, optional IEEE-754 FPU, `AUTO_SP_SWAP`, `8`-region MPU & CLIC arbitration, `LR/SC` + `DMA0` coherency, crossbar FSMs, and exact Plasma RTOS hardware-software ABI contract |
| [docs/REGISTER_REFERENCE.md](file:///home/utkarsh/nucleus/docs/REGISTER_REFERENCE.md) | **Complete CSR & MMIO Register Reference:** Bit-by-bit (`[31:0]`), reset value, R/W/RO/WO/W1C access semantics across all **58 CSRs** (`0x000..0x7B2`), global address space (`0x0000_0000`–`0xFFFF_FFFF`), and **all 11 peripheral blocks** (`0xF000_0000`–`0xF000_F018`) |
| [docs/FPGA_BRINGUP_AND_HIL_GUIDE.md](file:///home/utkarsh/nucleus/docs/FPGA_BRINGUP_AND_HIL_GUIDE.md) | **FPGA Porting & 2 × Tang Primer 25K Hardware Manual:** Wishbone B4 & AXI4-Lite wrapper porting, `GW5A-25A` LUT/BSRAM/DSP allocation, `.sdc` timing closure, `gw_sh` + `yosys`/`nextpnr-himbaechel` build steps, 8 MB Flash partitioning, SDRAM expansion, and dual-board PMOD electrical safety wiring |
| [docs/VERIFICATION_AND_SIGNOFF.md](file:///home/utkarsh/nucleus/docs/VERIFICATION_AND_SIGNOFF.md) | **5-Tier Verification & Signoff Plan:** Contract equivalence, SymbiYosys + Z3 formal proofs (`Decoder`, `8-region MPU LOCK/Priority`, `CLIC`, `Crossbar`), differential `CommitRecord` cosim (`tb_nucleus_soc.sv`), standalone peripheral suite (`tb_periph_suite.sv`), Dual-Board HIL sim (`tb_dual_board_hil.sv`), and GitHub Actions CI |
| [PROGRESS.md](file:///home/utkarsh/nucleus/PROGRESS.md) | **WBS Engineering Status & Roadmap:** Per-module progress dashboard, issue/fix changelog, explicit host verification boundary (`pytest` passed vs pending EDA/silicon bring-up), and step-by-step release runbook |

---

## 1. Tri-Repository Architecture: Manuscript ↔ Nucleus ↔ Plasma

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
      + Wishbone B4 / AMBA AXI4-Lite Bridges + Boot ROM + C99 HAL/BSP + Tang Primer 25K HIL
       │
       ├──► wb_* Trace Port ──► scripts/run_cosim.py ◄──► Manuscript Golden ISS (Diff Cosim)
       └──► Boot ROM / MS32X Container / 144-byte CLIC Trap Frame / C99 Drivers
       │
       ▼
  [3] /home/utkarsh/plasma      (Preemptive Real-Time OS — Apache-2.0)
      O(1) CLZ Priority Scheduler, 64-bit TIMECMP Ticks, WFI Idle, MPU Tasks, HIL IPC
```

### Deep Technical Connection Between `/home/utkarsh/manuscript` and `/home/utkarsh/nucleus`

1. **Zero-Drift Generated RTL Decoder & SVA Contract ([sync_manuscript.py](file:///home/utkarsh/nucleus/scripts/sync_manuscript.py)):**
   Nucleus never hand-maintains duplicated opcode tables or CSR numbers. `scripts/sync_manuscript.py` executes `python3 -m manuscript gen-headers` and exports `ms32_isa_pkg.sv`, `ms32_decoder_ref.sv`, and formal assertion include `ms32_decoder_sva.svh` directly into [rtl/include/](file:///home/utkarsh/nucleus/rtl/include). [ms32_core.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_core.sv) instantiates `ms32_decoder_ref` inside the `ID` stage and enforces `OP_DSP_R` fixed-field constraints. *(Includes an isolated sanitizer in `_sanitize_sv_pkg()` fixing an upstream identifier space emitted in `manuscript/codegen.py` for `MMIO_*_BASE`, verified continuously by [test_manuscript_contract_sync.py](file:///home/utkarsh/nucleus/tests/test_manuscript_contract_sync.py).)*

2. **Orthogonal 32-Bit 4-Slot Encoding → Low-LUT Zero-Wait Fetch:**
   Every `MS32` instruction (`R/I/S/B/U/J`) is strictly fixed `32-bit` word-aligned with canonical field slices (`rd`, `rs1`, `rs2`). That removes compressed-instruction parcel aligners and unaligned-fetch finite state machines from `IF`, allowing zero-wait 1-cycle instruction supply straight out of `ITCM` Port A on small FPGA fabrics.

3. **Hardware `Zfx` Fixed-Point DSP & `B` Bitmanip Mapped to FPGA Primitives:**
   - **DSP Block Conservation ([ms32_mul_dsp.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_mul_dsp.sv)):** Implements `M` (`mul/mulh/mulhsu/mulhu`) plus all **20** `Zfx` DSP operations (`qadd`, `qsub`, `qaddu`, `qsubu`, `q15mul`, `q31mul`, `add16`, `sub16`, `qadd16`, `qsub16`, `dot16`, `macc`, `maccu`, `msub`, `msubu`, `clracc`, `mfacclo`, `mfacchi`, `mtacclo`, `mtacchi`) backed by a `64-bit` architectural accumulator (`ACC`) using a compact **2-cycle `4 × 18×18` multiplier** (`~14%` of Tang Primer 25K's `28` DSPs).
   - **Combinational `B` Extension ([ms32_alu_shift.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_alu_shift.sv)):** Single-cycle barrel/funnel shifts plus `clz`, `ctz`, `popcnt`, `rev`, `bitrev`, `sext.b/h`, `zext.h`, `rol`, `ror`, `rori`, `andn`, `orn`, `xnor`, `min/max/minu/maxu`, `bset*/bclr*/binv*/bext*`, and arbitrary bitfield extraction (`bfextu`, `bfexts`) — directly accelerating Plasma RTOS's `O(1)` `clz` scheduler ready-bitmap scan.

4. **Silicon Primitives Designed for Real-Time OS Determinism (`Plasma` Contract):**
   - **Single-Cycle Hardware `AUTO_SP_SWAP` ([ms32_regfile.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_regfile.sv)):** Shadow banks `r2` (`sp`) across `KSP` (`0x016`) and `USP` (`0x017`) automatically on trap entry (`U→K`) and `ERET` (`K→U`) when `PSW.AUTO_SP == 1`, preventing untrusted user stack pointers from corrupting kernel trap handlers.
   - **8-Region Hardware MPU with `LOCK` ([ms32_mpu.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_mpu.sv)):** Enforces `256 B` Base+Limit protection regions (`CSR 0x081..0x088`, `0x091..0x098`) with **lowest-index priority** (`Region 0` always overrides `1..7`), irreversible per-region `LOCK` bits until reset, and non-speculative writeback fault logging in `MPU_CFG[11:4]`.
   - **32-Line CLIC + 64-Bit `TIMECMP` + `WFI` ([ms32_clic.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_clic.sv)):** Dynamic `4`-bit priority arbitration (`prio(id) > PSW.PRIO_THRESH`), software interrupt `IRQ_SW` (`IRQ1`), monotonic 64-bit `TIME` vs `TIMECMP` (`IRQ0`), Vectored Mode-1 jumps (`vtbase_aligned + (16 + irq_id) * 4`), and low-power `WFI` idle sleep.
   - **Canonical 144-Byte Context Frame (`sw/include/ms32_abi.h` + [trap_vector.s](file:///home/utkarsh/nucleus/sw/bsp/trap_vector.s)):** Saves `EPC`, `EPSW`, `RA`, `USP`, `GP..T9`, and `64`-bit `ACC_LO/ACC_HI` (`36 × 4 = 144` bytes, `16`-byte stack-aligned).
   - **DMA-Coherent Atomics (`LR.W`/`SC.W`/`AMO*.W`):** Interconnect write snoop (`snoop_wr_valid_o`) invalidates core `LR/SC` reservations whenever `DMA0` writes to RAM, while `AMO*.W` asserts `dmem_lock_i` to stall `DMA0` until RMW completion.

5. **Cycle-Exact Co-Simulation Port:**
   Every retired instruction or precise trap emits structured commit metadata (`wb_commit_valid_o`, `wb_trap_valid_o`, `wb_pc_o`, `wb_instr_o`, `wb_priv_o`, `wb_rd_addr_o`, `wb_rd_wdata_o`, `wb_mem_*`, `wb_trap_*`) directly into [tb_nucleus_soc.sv](file:///home/utkarsh/nucleus/tb/tb_nucleus_soc.sv) for `CommitRecord` JSONL comparison via [scripts/run_cosim.py](file:///home/utkarsh/nucleus/scripts/run_cosim.py).

---

## 2. Single-Chip SoC Block Diagram & Core Specifications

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
|    16 KB         64/96 KB       32 MB Opt.      8 MB NOR                - UART0     (0x0000, IRQ2)  |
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

### Key Synthesis & SoC Parameters (`nucleus_soc_top`)

| Parameter | Default | Options | Hardware Effect |
| :--- | :--- | :--- | :--- |
| `CLK_FREQ_HZ` | `50_000_000` | Any frequency (Hz) | Propagated to `SYSCTRL.CLK_FREQ_HZ`, Boot ROM dynamic `BAUD_DIV`, `I2C` divider, `WDT` default timeout, and `UPTIME_US` |
| `DEFAULT_BAUD` | `115_200` | Standard UART baud | Initial reset baud divisor before software overrides `UART0_BAUD_DIV` |
| `TCM_KB` | `96` | `64`, `96` | Configures True Dual-Port `ITCM/DTCM` size (`32` or `48 × 18 Kb` B-SRAMs) |
| `ENABLE_FPU` | `1'b0` | `0`, `1` | `0` strips IEEE-754 `ms32_fpu` + `32×32` FPR (`0` LUT cost); `1` includes all `22` single-precision `F` instructions + `FCSR` |
| `ENABLE_SDRAM` | `1'b0` | `0`, `1` | `1` activates on-chip `16`-bit SDR SDRAM controller (`0x2000_0000`); `0` forwards window to WB/AXI4-Lite |
| `EXT_BUS_AXI4LITE` | `1'b0` | `0`, `1` | `0` selects **Wishbone B4 Master**; `1` selects **AMBA AXI4-Lite Master** |
| `EXT_XIP_OVERRIDE` | `1'b0` | `0`, `1` | `0` uses physical SPI NOR XIP flash; `1` maps `0x3000_0000` to external simulation RAM |
| `SIM_FAST_UART` | `1'b0` | `0`, `1` | Non-synthesis simulation speedup printing `UART0_TX_DATA` directly via `$write("%c")` |
| `BUS_TIMEOUT_CYCLES` | `65535` | `1..65535` | Crossbar watchdog counter firing `EXC_BUS_TIMEOUT` (`11`) if an external slave hangs |

---

## 3. Global Address Space, Interrupt Map & Integrated Peripherals

### 3.1 Physical Address Map (`nucleus_interconnect.sv`)

| Address Range | Size | Target / Window | Latency / Ordering Rules |
| :--- | :--- | :--- | :--- |
| `0x0000_0000`–`0x0000_FFFF` | `16 KB` (in `64 KB` decode) | `BOOT_ROM` | 1-cycle sync B-SRAM read; stores raise `EXC_STORE_FAULT` (`7`) |
| `0x1000_0000`–`0x1001_7FFF` | `64 KB` / `96 KB` | `ITCM` / `DTCM` | Zero-wait True Dual-Port: `IF` on Port A, `MEM`/`DMA0` on Port B (with byte enables `be[3:0]`) |
| `0x2000_0000`–`0x23FF_FFFF` | Up to `64 MB` (`32 MB` module) | `EXT_SDRAM` | `CAS=2` 16-bit SDR SDRAM controller (`7.8 us` auto-refresh, 2-beat 32-bit R/W w/ `DQM`) |
| `0x3000_0000`–`0x307F_FFFF` | `8 MB` | `XIP_FLASH` | Memory-mapped `0x03` SPI NOR read (`0x3020_0000` Primary slot, `0x3030_0000` Recovery slot) |
| `0xE000_0000`–`0xEFFF_FFFF` | `256 MB` | `EXT_EXPANSION` | Wishbone B4 or AMBA AXI4-Lite expansion port (covered by bus timeout watchdog) |
| `0xF000_0000`–`0xF000_FFFF` | `64 KB` | Integrated SoC MMIO | Strictly non-speculative, uncached, strongly ordered post-branch access |
| `0xF001_0000`–`0xFFFF_FFFF` | Remaining MMIO | `EXT_USER_MMIO` | Routed to Wishbone B4 / AMBA AXI4-Lite for board-custom IP blocks |

### 3.2 Complete CLIC Interrupt & Integrated Peripheral Inventory

| CLIC Line | Source | Base Address | Key Hardware Features |
| :--- | :--- | :--- | :--- |
| `IRQ0` | `TIMECMP` | CSR `0x052..0x055` | 64-bit monotonic deterministic timer tick & RTOS tickless wakeup (`time_q >= timecmp_q`) |
| `IRQ1` | `IRQ_SW` | CSR `0x031[1]` | Software-triggered interrupt for deferred Plasma context switches |
| `IRQ2` | `UART0` | `0xF000_0000` | `16`-deep TX & RX FIFOs, `16`-bit `BAUD_DIV`, internal loopback BIST (`CTRL[2]`), RX overrun W1C, `FIFO_LEVEL` readout, `SIM_EXIT` (`0x0FFC`) |
| `IRQ3` | `GPIO` | `0xF000_1000` | `32`-bit bidirectional pins w/ `OE`, 2-FF input synchronizer, per-pin rising-edge detection, W1C `IRQ_PEND` |
| `IRQ4` | `SPI0` / `XIP` | `0xF000_2000` | SPI Mode `0..3` (`CPOL`/`CPHA`), `4× CS_N`, programmable divider + shared `0x03` 8 MB Flash XIP read FSM |
| `IRQ5` | `I2C0` | `0xF000_3000` | Open-drain SCL/SDA quarter-period master FSM supporting `START`, `STOP`, `WRITE`, `READ`, and `ACK/NACK` |
| `IRQ6` | `DMA0` | `0xF000_4000` | 32-bit bus-master scatter/gather word mover across TCM/SDRAM/XIP/MMIO; emits `LR/SC` invalidation snoop; blocked safely by `dmem_lock_i` |
| `IRQ7` | `HIL_LINK` | `0xF000_8000` | Dual-board source-synchronous 4-bit crossed PMOD transceiver (`sys_clk/4`), 2-FF CDC sync, `16`-deep TX/RX FIFOs, loopback, `SEQ_NUM`/`RX_PKT_CNT`/`ERR_CNT`, RX overrun W1C |
| `IRQ8` | `WDT` | `0xF000_5000` | Unlock-keyed (`"UNLK"`=`0x554E_4C4B` / `"WDT1"`=`0x5744_5431`), optional windowed kick protection, half-timeout pre-warning IRQ8, irreversible `LOCK` until reset, hard reset request to `SYSCTRL` |
| `IRQ9` | `TIMER_PWM` | `0xF000_6000` | `32`-bit prescaled edge/center-aligned timer driving `4` independent `pwm_o[3:0]` channels w/ configurable polarity + per-channel compare IRQs |
| — | `CRC_TRNG` | `0xF000_7000` | Single-cycle IEEE 802.3 CRC-32 (`0xEDB88320`, auto-inverted readback matching `zlib.crc32`) + free-running whitened `64`-bit entropy PRNG |
| — | `SYSCTRL` | `0xF000_F000` | `BOARD_ID`, `CLK_FREQ_HZ`, `RESET_CAUSE` (`0=POR`, `1=SOFT`, `2=WDT`), `SOFT_RESET` (`"RST1"`), `SOC_CAPABILITY`, `UPTIME_US`, and warm-reset persistent `RESET_SCRATCH` |
| `IRQ[31:10]` | External | `irq_ext_i[31:8]` | Exported external FPGA accelerator interrupts (`IRQ8`/`IRQ9` cleanly OR-composable with internal `WDT`/`PWM`) |

---

## 4. Production Firmware, Stage-0 CRC-32 Boot ROM & C99 HAL/BSP

Nucleus ships a complete software bring-up and OS enablement stack under [sw/](file:///home/utkarsh/nucleus/sw):

1. **Stage-0 IEEE CRC-32 Boot ROM (`v1.1`, [boot_rom_stage0.s](file:///home/utkarsh/nucleus/sw/bootrom/boot_rom_stage0.s)):**
   - Fits comfortably inside the `16 KB` Boot ROM (`<= 8 × 18 Kb` B-SRAMs).
   - Initializes `sp` & `KSP` to `0x1001_8000` (`ITCM_END`), computes `UART0_BAUD_DIV = CLK_FREQ_HZ / 115200` (`434` @ `50 MHz`), and prints `[NUCLEUS] MS32IMAB_Zfx SoC Stage-0 Boot ROM v1.1 Board=0x<hex>`.
   - Validates `MS32X` 24-byte image headers in Primary Flash (`0x3020_0000`) and automatically falls back to Golden Recovery (`0x3030_0000`) unless ALL checks pass:
     1. Little-endian `"MS32"` magic == `0x3233534D`
     2. `0 < payload_size <= 0x0001_8000` (`96 KB`)
     3. Overflow-checked RAM bounds: `0x1000_0000 <= load_addr` and `load_addr + payload_size <= 0x1001_8000`
     4. 4-byte aligned `entry_addr` contained inside `[load_addr, load_addr + payload_size)`
     5. Full software **IEEE 802.3 CRC-32 (`0xEDB88320`)** matching header field `[0x14]` bit-for-bit
   - Relocates verified payload to `load_addr`, issues `fence iorw, iorw` + `fence.i`, and jumps (`jalr ra, 0(entry_addr)`).

2. **Vectored CLIC Startup & C99 Peripheral Drivers ([sw/bsp/](file:///home/utkarsh/nucleus/sw/bsp/nucleus_mmap.h), [sw/drivers/](file:///home/utkarsh/nucleus/sw/drivers/nucleus_hal.h)):**
   - [crt0.s](file:///home/utkarsh/nucleus/sw/bsp/crt0.s): Installs Mode-1 `vtbase`, enables `PSW.AUTO_SP`, zeroes `.bss`, calls `main(hart_id)`.
   - [trap_vector.s](file:///home/utkarsh/nucleus/sw/bsp/trap_vector.s): Implements Mode-1 `IRQ0..IRQ15+` vector slots and exact `144`-byte (`36`-word) context save/restore prologue/epilogue (`EPC`, `EPSW`, `RA`, `USP`, `r3..r31`, `ACC_LO`, `ACC_HI`).
   - Strict `-std=c99 -Wall -Wextra -Werror` drivers: [nucleus_uart.c](file:///home/utkarsh/nucleus/sw/drivers/nucleus_uart.c), [nucleus_gpio.c](file:///home/utkarsh/nucleus/sw/drivers/nucleus_gpio.c), [nucleus_spi_i2c.c](file:///home/utkarsh/nucleus/sw/drivers/nucleus_spi_i2c.c), [nucleus_dma.c](file:///home/utkarsh/nucleus/sw/drivers/nucleus_dma.c), [nucleus_timer_wdt.c](file:///home/utkarsh/nucleus/sw/drivers/nucleus_timer_wdt.c), and [nucleus_crc_hil.c](file:///home/utkarsh/nucleus/sw/drivers/nucleus_crc_hil.c).
   - **Example Hardware Integrity Usage:**
     ```c
     #include "nucleus_hal.h"

     uint32_t check_firmware_slot(const void *buf, size_t bytes) {
         nucleus_wdt_configure(50000000u, 0u, true, true, false); // 1.0s WDT + prewarn IRQ8
         uint32_t crc = nucleus_crc32_hw(buf, bytes);               // 4 bytes/cycle HW CRC32
         nucleus_wdt_kick();
         return crc;
     }
     ```

3. **Self-Checking ISA & Privilege Diagnostic ([soc_isa_diag.s](file:///home/utkarsh/nucleus/sw/tests/soc_isa_diag.s)):**
   Executes natively against `ManuscriptSimulator` proving `M` edge cases (`/0`, `INT_MIN/-1`), `B` bitmanip (`clz/ctz/popcnt/bfextu`), `Zfx` DSP (`macc/msub/qadd/dot16`), `A` atomics (`lr.w/sc.w/amoadd.w`), `8`-region MPU protection, `AUTO_SP_SWAP`, `SYSCALL`, and `EXC_MPU_FAULT` trapping.

---

## 5. FPGA Portability & Dual Tang Primer 25K Bring-Up

### Porting to Any FPGA Vendor Board
- **Wishbone B4 Systems (Lattice ECP5/iCE40, AMD Artix-7 LiteX/FuseSoC, Intel Cyclone):** Instantiate [top_generic_wb.sv](file:///home/utkarsh/nucleus/fpga/generic_wishbone/top_generic_wb.sv) exposing `wb_cyc_o/stb_o/we_o/adr_o/sel_o/dat_o/lock_o/ack_i/err_i/dat_i` + `pwm_o[3:0]`.
- **AMBA AXI4-Lite Systems (AMD Vivado/Zynq, Intel Platform Designer, Lattice Propel):** Instantiate [top_generic_axi.sv](file:///home/utkarsh/nucleus/fpga/generic_axi4lite/top_generic_axi.sv) exposing full `AW/W/B/AR/R` channels (`m_axi_*`) + `pwm_o[3:0]`.

### Sipeed Tang Primer 25K Dock (`GW5A-LV25MG121NES`) Hardware Map
`GW5A-LV25` silicon inventory: **`23,040` LUT4s · `56 × 18 Kb` B-SRAMs · `28 × MULT18X18` DSP blocks**.
With `TCM_KB=96`, Nucleus uses `8` B-SRAMs (`BOOT_ROM`) + `48` B-SRAMs (`ITCM/DTCM`) = `56/56` B-SRAMs and `4/28` DSPs (`ENABLE_FPU=0`). With `TCM_KB=64`, `16` B-SRAMs remain free for external Wishbone/AXI IP or FIFOs.

| Signal Group | Tang Primer 25K Pins (`LVCMOS33`) | Dual-Board / Constraint Rule |
| :--- | :--- | :--- |
| Clock (`50 MHz`) & Buttons | `clk_50m_i=E2`, `btn_s1_i=H11` (Reset), `btn_s2_i=H10` (`GPIO[0]`) | `20.000 ns` SDC period (`0.35 ns` setup / `0.15 ns` hold uncertainty) |
| USB-C BL616 Console (`115200`) | `uart_rx_i=B3`, `uart_tx_o=C3` | Auto baud divisor from `SYSCTRL.CLK_FREQ_HZ` |
| Status LEDs | `led_heartbeat_o=E8` (`~1.5 Hz ^ pwm[0]`), `led_halted_o=C11` | Visual heart + halt state |
| On-board `8 MB` SPI Flash | `cs_n=K10`, `sck=L10`, `mosi=M9`, `miso=K9` | Gowin Dual-Purpose `MSPI/SSPI/DONE/READY` enabled as GPIO |
| `HIL_LINK` TX (→ Peer RX) | `clk=G11`, `dat[3:0]=B11,D10,D11,G10`, `val=B10` | Connect Board A TX → Board B RX (`J11,C10,A10,A11,J10,E10`) |
| `HIL_LINK` RX (← Peer TX) | `clk=J11`, `dat[3:0]=C10,A10,A11,J10`, `val=E10` | Synchronized via 2-FF CDC inside `periph_hil_link` |
| `board_id_strap_i` | `F10` (`PULL_MODE=DOWN`) | Board #0 = `GND`, Board #1 = `3.3V` |

> [!CAUTION]
> **Critical Hardware Safety Warning:** When linking 2 × Tang Primer 25K Dock boards across PMOD1 `HIL_LINK`, connect **common `GND` ONLY** — **NEVER tie the two `3.3V` power pins together** while powered from separate USB hosts. Always verify every pin in [tang_primer_25k.cst](file:///home/utkarsh/nucleus/fpga/tang_primer_25k/tang_primer_25k.cst) against `Tang_Primer_25K_Dock_60033_Schematic.pdf`.

---

## 6. Build, Verification & GitHub Publishing Commands

```bash
# 1. Sync Manuscript SV/C/LD headers and compile Stage-0 CRC-32 Boot ROM + reference firmware
make sync

# 2. Run automated contract sync, Boot ROM CRC-32 + corruption recovery, ISS diag, C99 HAL & RTL hygiene
pytest -v

# 3. Verify all C99 HAL drivers strictly (-std=c99 -Wall -Wextra -Werror)
make hal_check

# 4. Run Verilator structural lint (requires verilator)
make lint

# 5. Simulate all integrated peripherals & WB/AXI bridges (requires iverilog + vvp)
make sim_periph

# 6. Differential RTL vs Manuscript Golden ISS cosim (5 CRTG fuzz seeds + demos)
make cosim

# 7. Dual-board asynchronous-clock HIL simulation (50.0 MHz vs 49.5 MHz)
make sim_hil

# 8. Formal BMC/Prove on Decoder, 8-region MPU LOCK/Priority, CLIC & Crossbar (requires sby + z3)
make formal

# 9. Synthesize Tang Primer 25K bitstream (Gowin CLI OR Open-Source Yosys + nextpnr-himbaechel)
make gowin          # Gowin gw_sh
make oss_gowin      # Open-source Yosys + nextpnr-himbaechel + gowin_pack

# 10. Pre-flight check and publish repository to GitHub (respecting .gitignore)
python3 push_to_github.py --dry-run
python3 push_to_github.py --visibility public
```

---

## 7. Repository Directory Structure (`80` Tracked Source Files)

```text
nucleus/
├── .github/workflows/ci.yml                 # Automated CI (pytest, C99 HAL, Verilator lint, periph sim)
├── .gitignore                               # Filters build/, obj_dir/, impl/, *.fs, *.vcd, *.vvp, *.mi, *.elf
├── LICENSE                                  # Solderpad Hardware License v2.1 (Apache-2.0 WITH SHL-2.1)
├── NOTICE                                   # Tri-repo attribution (Manuscript / Nucleus / Plasma)
├── README.md                                # Flagship datasheet & engineering overview (this file)
├── PROGRESS.md                              # WBS engineering status & honest verification matrix
├── Makefile                                 # Targets: sync, test, hal_check, lint, sim_periph, cosim, sim_hil, formal, gowin, oss_gowin
├── pyproject.toml                           # Project metadata & pytest configuration
├── push_to_github.py                        # Pre-flight validated GitHub uploader
├── docs/                                    # Deep Technical Reference Manuals (TRM, Registers, FPGA/HIL, DV)
├── rtl/
│   ├── include/                             # ms32_isa_pkg.sv, ms32_decoder_ref.sv, ms32_decoder_sva.svh
│   ├── core/                                # 9 CPU/MPU/CLIC/DSP/FPU/Divider/Trigger modules
│   ├── mem/                                 # nucleus_boot_rom.sv (16 KB), nucleus_tcm_ram.sv (64/96 KB TDP)
│   ├── bus/                                 # nucleus_interconnect.sv, nucleus_wb_bridge.sv, nucleus_axi4lite_bridge.sv
│   ├── periph/                              # 11 blocks: UART0, GPIO, SPI0/XIP, I2C0, DMA0, WDT, TIMER_PWM, CRC_TRNG, HIL_LINK, SYSCTRL, SDRAM
│   └── soc/                                 # nucleus_soc_top.sv single-chip top integration
├── fpga/
│   ├── common/rst_sync.sv                   # Asynchronous-assert / synchronous-deassert PLL reset sync
│   ├── tang_primer_25k/                     # GW5A-LV25 wrapper, .cst, .sdc, build_gowin.tcl, build_oss_gw5a.sh
│   ├── generic_wishbone/top_generic_wb.sv   # Generic Wishbone B4 FPGA wrapper
│   └── generic_axi4lite/top_generic_axi.sv  # Generic AMBA AXI4-Lite FPGA wrapper
├── sw/
│   ├── include/                             # Manuscript C headers & Tang Primer 25K linker script
│   ├── bootrom/boot_rom_stage0.s            # Production CRC-32 & bounds verified Boot ROM
│   ├── bsp/                                 # nucleus_mmap.h, crt0.s, trap_vector.s (144-byte CLIC frame)
│   ├── drivers/                             # nucleus_hal.h + 6 C99 drivers (UART, GPIO, SPI/I2C, DMA, TIM/WDT, CRC/HIL)
│   └── tests/soc_isa_diag.s                 # Self-checking M/B/Zfx/Atomics/MPU/AUTO_SP_SWAP ISS diagnostic
├── formal/                                  # ms32_formal_top.sv, nucleus_decoder.sby, nucleus_clic_interconnect*.{sv,sby}
├── sim/verilator/sim_main.cpp               # Cycle-exact Cosim JSONL C++ testbench driver
├── tb/                                      # tb_nucleus_soc.sv, tb_dual_board_hil.sv, tb_periph_suite.sv
├── scripts/                                 # sync_manuscript.py, run_cosim.py
└── tests/                                   # Contract sync, Boot ROM CRC-32, ISS diag, C99 HAL, SV & constraint hygiene tests
```

---

## 8. Open-Source Licensing Architecture (`SHL-2.1` + `Apache-2.0`)

Following Manuscript's [LICENSING_STRATEGY.md](file:///home/utkarsh/manuscript/docs/LICENSING_STRATEGY.md), open-source silicon spans source HDL, synthesized netlists, bitstreams, and fabricated ASICs/FPGAs:
- **Nucleus (`/home/utkarsh/nucleus`) → `Apache-2.0 WITH SHL-2.1` (Solderpad Hardware License v2.1):** Applies Apache-2.0 explicitly to hardware descriptions, schematic netlists, FPGA configuration images, and manufactured dies while safeguarding commercial adoption and mutual patent rights.
- **Manuscript (`/home/utkarsh/manuscript`) & Plasma (`/home/utkarsh/plasma`) → `Apache-2.0`:** Standard, maximally compatible open-source software licensing for the ISA tooling, C SDK, and Plasma RTOS kernel.
