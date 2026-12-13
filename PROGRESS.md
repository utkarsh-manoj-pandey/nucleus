# Nucleus CPU SoC — Industrial Work Breakdown Structure & Progress (`PROGRESS.md`)

**Revision:** `v1.1` | **Last Updated:** `2026-12-13`
**Ecosystem Stack:** [manuscript](file:///home/utkarsh/manuscript) (`MS32 v1.0.0`) → **Nucleus** (`/home/utkarsh/nucleus`) → [plasma](file:///home/utkarsh/plasma) (`Plasma RTOS`)

---

## 1. Executive WBS Progress Matrix

| WBS | Package | Key Deliverables | Status | Verification Proof & Next Step |
| :--- | :--- | :--- | :--- | :--- |
| **WBS 1** | Ecosystem Licensing, Governance & GitHub Automation | [LICENSE](file:///home/utkarsh/nucleus/LICENSE) (`SHL-2.1`), [NOTICE](file:///home/utkarsh/nucleus/NOTICE), [.gitignore](file:///home/utkarsh/nucleus/.gitignore), [push_to_github.py](file:///home/utkarsh/nucleus/push_to_github.py), [Makefile](file:///home/utkarsh/nucleus/Makefile), [ci.yml](file:///home/utkarsh/nucleus/.github/workflows/ci.yml) | `[x]` Done | Verified via `pytest` governance tests + `python3 push_to_github.py --dry-run` (`80` source files cleanly staged, `0` build artifacts leaked) |
| **WBS 2** | Manuscript ↔ Nucleus ISA Contract Sync | [sync_manuscript.py](file:///home/utkarsh/nucleus/scripts/sync_manuscript.py), [ms32_isa_pkg.sv](file:///home/utkarsh/nucleus/rtl/include/ms32_isa_pkg.sv), [ms32_decoder_ref.sv](file:///home/utkarsh/nucleus/rtl/include/ms32_decoder_ref.sv), [ms32_decoder_sva.svh](file:///home/utkarsh/nucleus/rtl/include/ms32_decoder_sva.svh), `sw/include/*` | `[x]` Done | Rebuilt headers + firmware (`make sync` exit `0`); contract equivalence passes in `test_manuscript_contract_sync.py` |
| **WBS 3** | `MS32IMAB_Zfx` (+ `F`) CPU Core Silicon | `9` RTL modules in [rtl/core/](file:///home/utkarsh/nucleus/rtl/core/ms32_core.sv) implementing `146` insns, `58` CSRs, `12` exceptions | `[x]` RTL Built | Static block balance + all `58` CSRs verified in RTL; **pending live Verilator/Icarus differential cosim** |
| **WBS 4** | Memories, Crossbar & FPGA-Neutral Bus Bridges | `BOOT_ROM` (`16 KB`), `ITCM/DTCM` (`64/96 KB` TDP), `nucleus_interconnect`, `nucleus_wb_bridge`, `nucleus_axi4lite_bridge` | `[x]` RTL Built | Structural checks pass + SymbiYosys formal bridge written; **pending `sby`/sim execution** |
| **WBS 5** | Integrated Single-Chip Peripherals (`11` blocks) | `UART0`, `GPIO`, `SPI0/XIP`, `I2C0`, `DMA0`, `WDT`, `TIMER_PWM`, `CRC_TRNG`, `HIL_LINK`, `SYSCTRL`, `SDRAM`, [nucleus_soc_top.sv](file:///home/utkarsh/nucleus/rtl/soc/nucleus_soc_top.sv) | `[x]` RTL Built | Structural checks pass + [tb_periph_suite.sv](file:///home/utkarsh/nucleus/tb/tb_periph_suite.sv) written; **pending `iverilog` + `vvp` run** |
| **WBS 6** | Generic FPGA Wrappers & 2 × Tang Primer 25K Flows | [top_generic_wb.sv](file:///home/utkarsh/nucleus/fpga/generic_wishbone/top_generic_wb.sv), [top_generic_axi.sv](file:///home/utkarsh/nucleus/fpga/generic_axi4lite/top_generic_axi.sv), [top_tang_primer_25k.sv](file:///home/utkarsh/nucleus/fpga/tang_primer_25k/top_tang_primer_25k.sv), `.cst`, `.sdc`, `build_gowin.tcl`, `build_oss_gw5a.sh` | `[x]` Ready | All `.cst` `IO_LOC` pins & `build_gowin.tcl` files match `top_tang_primer_25k` via pytest; **pending `gw_sh` / `yosys` bitstream build** |
| **WBS 7** | Stage-0 Boot ROM (CRC-32), BSP & C99 HAL Drivers | [boot_rom_stage0.s](file:///home/utkarsh/nucleus/sw/bootrom/boot_rom_stage0.s), [crt0.s](file:///home/utkarsh/nucleus/sw/bsp/crt0.s), [trap_vector.s](file:///home/utkarsh/nucleus/sw/bsp/trap_vector.s), [nucleus_mmap.h](file:///home/utkarsh/nucleus/sw/bsp/nucleus_mmap.h), `6` C99 drivers, [soc_isa_diag.s](file:///home/utkarsh/nucleus/sw/tests/soc_isa_diag.s) | `[x]` Done | Boot ROM CRC-32 primary + corrupt fallback + `soc_isa_diag.s` PASS on Golden ISS; C99 HAL passes `gcc -Wall -Wextra -Werror` |
| **WBS 8** | Formal Harnesses, Simulation Benches & Industrial Docs | `2` SymbiYosys formal decks, `3` SV testbenches, `4` TRM manuals in `docs/`, `README.md`, `PROGRESS.md` | `[x]` Built | Structurally checked in `pytest`; **pending `sby` / `verilator` / `iverilog` runs** |
| **WBS 9** | Physical 2-Board Silicon Bring-Up & Plasma RTOS | Hardware flash on `2 × Tang Primer 25K Dock` + `/home/utkarsh/plasma` port (`Phase C`) | `[ ]` Open | Next major phase after EDA simulation & bitstream generation |

---

## 2. Detailed RTL, Firmware & Verification Inventory

### 2.1 Processor Core Modules (`rtl/core/`)

| File | Function | Key Features Implemented |
| :--- | :--- | :--- |
| [ms32_core.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_core.sv) | 5-Stage Scalar Pipeline Top | `IF->ID->EX->MEM->WB`, fetch skid buffer, `ms32_decoder_ref` + SVA include, `OP_DSP_R` fixed guard, EX→EX & MEM→EX forwarding, load-use interlock, `a0` halt shadow, drained `wb_irq_fire`, `LR.W/SC.W` + DMA write snoop, locked `AMO*.W` FSM, `WFI`, `wb_*` trace port |
| [ms32_regfile.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_regfile.sv) | `2R1W` `32×32` GPR File | Distributed S-SRAM inference, hardwired `r0=0`, write-first bypass, single-cycle `r2/sp` shadow (`KSP`/`USP`) for `AUTO_SP_SWAP` |
| [ms32_alu_shift.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_alu_shift.sv) | `I` + `B` Combinational Unit | All `I` ops + barrel shifter + `clz`, `ctz`, `popcnt`, `rev`, `bitrev`, `sext.*`, `zext.h`, `rol`, `ror*`, `andn`, `orn`, `xnor`, `min/max*`, `bset*/bclr*/binv*/bext*`, `bfextu/s` |
| [ms32_mul_dsp.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_mul_dsp.sv) | `M` + `20` `Zfx` DSP Unit | 2-cycle `4 × 18×18` multiplier + saturating/SIMD16 ops + 64-bit `ACC` (`macc*`, `msub*`, `clracc`, `mfacclo/hi`, `mtacclo/hi`) + `mem_stall_i` freeze |
| [ms32_divider.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_divider.sv) | Constant-Time Divider | Deterministic `32`-cycle radix-2 engine (`div`, `divu`, `rem`, `remu`) with `/0` & `INT_MIN/-1` hardware semantics + `mem_stall_i` hold |
| [ms32_fpu.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_fpu.sv) | Parameterized `F` Unit | `ENABLE_FPU`-gated IEEE-754 single-precision unit (all `22` `F` ops + `32×32` FPR + `FCSR` flags; `0` area when `ENABLE_FPU=0`) |
| [ms32_mpu.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_mpu.sv) | 8-Region Hardware MPU | `256 B` Base+Limit matching (`0x080..0x098`), `Region 0` lowest-index override, irreversible `LOCK` bits, WB fault capture |
| [ms32_clic.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_clic.sv) | 32-Line CLIC + 64-Bit Timer | `PRIO_THRESH` dynamic arbitration, `IRQ0` (`TIME>=TIMECMP`), `IRQ1` (`IRQ_SW`), `IRQ2..31` peripheral/ext lines, `WFI` wake |
| [ms32_triggers.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_triggers.sv) | Hardware Debug Triggers | `4` address watchpoints (`tselect`, `tdata1..3`) matching IF fetch & MEM load/store into `EXC_BREAKPOINT` or debug halt |

### 2.2 Peripherals, Memories, Crossbar & Bridges (`rtl/mem/`, `rtl/bus/`, `rtl/periph/`, `rtl/soc/`)

| Block | Module | Window / Size | Industrial Additions Beyond Baseline |
| :--- | :--- | :--- | :--- |
| On-chip ROM / TCM | `nucleus_boot_rom`, `nucleus_tcm_ram` | `16 KB` ROM / `64` or `96 KB` TDP | Power-of-2 B-SRAM inference for zero-wait dual-port access |
| Crossbar & Bridges | `nucleus_interconnect`, `nucleus_wb_bridge`, `nucleus_axi4lite_bridge` | `3`-Master Arbiter / WB B4 / AXI4-Lite | DMA `dmem_lock_i` atomic guard, `snoop_wr_valid`, slow-bus arb guard, `BUS_TIMEOUT_CYCLES` watchdog |
| Console / Debug Exit | [periph_uart.sv](file:///home/utkarsh/nucleus/rtl/periph/periph_uart.sv) | `0xF000_0000` (`IRQ2`) + `0x0FFC` | Added internal TX→RX `LOOPBACK_EN` BIST (`CTRL[2]`) and live `FIFO_LEVEL` (`0x14`) |
| Digital I/O & XIP/I2C | `periph_gpio`, `periph_spi_xip`, `periph_i2c` | `0xF000_1000`..`3000` (`IRQ3..5`) | 2-FF GPIO input sync, `0x03` 8 MB XIP Flash reader, open-drain I2C FSM |
| DMA Master | [periph_dma.sv](file:///home/utkarsh/nucleus/rtl/periph/periph_dma.sv) | `0xF000_4000` (`IRQ6`) | Coordinates `snoop_wr_valid` and `dmem_lock_i` cleanly across TCM/SDRAM/XIP |
| **Windowed Watchdog** | [periph_wdt.sv](file:///home/utkarsh/nucleus/rtl/periph/periph_wdt.sv) | `0xF000_5000` (`IRQ8`) | **New:** Key-protected (`"UNLK"`/`"WDT1"`), windowed guard, half-timeout pre-warning IRQ8, irreversible `LOCK`, hard reset |
| **4-Ch PWM Timer** | [periph_timer_pwm.sv](file:///home/utkarsh/nucleus/rtl/periph/periph_timer_pwm.sv) | `0xF000_6000` (`IRQ9`) | **New:** 16-bit prescaler, 32-bit edge/center-aligned counter, `4` independent `pwm_o[3:0]` channels w/ polarity & CC IRQs |
| **CRC-32 & Entropy RNG** | [periph_crc_trng.sv](file:///home/utkarsh/nucleus/rtl/periph/periph_crc_trng.sv) | `0xF000_7000` | **New:** Single-cycle 8/32-bit IEEE 802.3 CRC-32 (`0xEDB88320`) + whitened 64-bit PRNG/entropy sampler |
| **Dual-Board HIL** | [periph_hil_link.sv](file:///home/utkarsh/nucleus/rtl/periph/periph_hil_link.sv) | `0xF000_8000` (`IRQ7`) | Upgraded with `RX_PKT_CNT` (`0x14`), `ERR_CNT` (`0x18`), & bit-8 W1C `RX_OVERRUN` |
| **System Control & SDRAM** | [periph_sysctrl.sv](file:///home/utkarsh/nucleus/rtl/periph/periph_sysctrl.sv), `periph_sdram_ctrl` | `0xF000_F000` / `0x2000_0000` | Upgraded `SYSCTRL` w/ WDT reset cause (`2`), `SOC_CAPABILITY`, `UPTIME_US`, & warm-reset persistent `RESET_SCRATCH` |

---

## 3. Issues Caught & Engineering Fixes Applied

1. **Upstream Manuscript Identifier Space (`MMIO_UART0     _BASE`):** Intercepted inside [scripts/sync_manuscript.py](file:///home/utkarsh/nucleus/scripts/sync_manuscript.py) via `_sanitize_sv_pkg()` and guarded continuously by `pytest` without touching `/home/utkarsh/manuscript`.
2. **Multi-Cycle DSP & Divider Stall Hazard:** Fixed `ms32_mul_dsp` and `ms32_divider` state machines to freeze properly under downstream `mem_stall_i` backpressure.
3. **Boot ROM Little-Endian `"MS32"` Header (`0x4D533332` → `0x3233534D`):** Fixed word byte-order mismatch in [boot_rom_stage0.s](file:///home/utkarsh/nucleus/sw/bootrom/boot_rom_stage0.s) and confirmed runtime dynamic `BAUD_DIV = 434` (`50 MHz / 115200`) on `ManuscriptSimulator`.
4. **Boot ROM Unimplemented CRC-32 & Immediate Inversion Fix:** Upgraded [boot_rom_stage0.s](file:///home/utkarsh/nucleus/sw/bootrom/boot_rom_stage0.s) from magic+size check to full IEEE 802.3 CRC-32 digest + ITCM bounds + aligned entry validation, replacing invalid signed `xori -1` with single-cycle `nor t2, t2, zero`.
5. **`HIL_LINK` Status Bit Alignment:** Fixed bit-field packing in [periph_hil_link.sv](file:///home/utkarsh/nucleus/rtl/periph/periph_hil_link.sv) so `RX_OVERRUN` sits cleanly at bit `[8]` matching `HIL_STS_RX_OVERRUN` (`1 << 8`).
6. **`soc_isa_diag.s` Trap Privilege Drop (`0x10` → `0x11`):** Caught during Golden ISS validation that writing `0x10` to `psw` cleared `PSW.PRIV` one cycle before `eret`, trapping on `EXC_PRIV_VIOLATION (9)`. Fixed to `0x11` (`PRIV=1 | AUTO_SP_SWAP=1`) and verified `exit_code == 0`.
7. **Verilator `UNOPTFLAT` Combinational Loop & Lint Hygiene:** Fixed circular combinational feedback on `wb_redirect` → `id_valid` → `pipeline_drained_for_irq` → `wb_irq_fire` in [ms32_core.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_core.sv) by evaluating registered `id_has_buffered_op` directly; cleaned all `UNUSEDSIGNAL` and width warnings across core, memories, interconnect, and peripherals, and added `@mkdir -p build` to [Makefile](file:///home/utkarsh/nucleus/Makefile) for CI simulation targets.
8. **GitHub Auto-Identity & Repository About Sync ([push_to_github.py](file:///home/utkarsh/nucleus/push_to_github.py)):** Added `gh api user` automatic local `user.name`/`user.email` resolution, unborn-branch `symbolic-ref` handling, deterministic `owner/repo` lookup, and `gh repo edit` + topic sync populating GitHub's About sidebar (`description`, `homepage`, `topics`).
9. **WDT Self-Reset Async Glitch & Icarus Simulation Verification ([periph_sysctrl.sv](file:///home/utkarsh/nucleus/rtl/periph/periph_sysctrl.sv)):** Caught via live CI `iverilog`/`vvp` simulation of [tb_periph_suite.sv](file:///home/utkarsh/nucleus/tb/tb_periph_suite.sv) that combinational `soft_reset_req_o || wdt_reset_req_i` cleared `periph_wdt` asymmetrically before `u_sysctrl` sampled the reset cause. Fixed `soft_reset_req_o` to originate strictly from POR-domain `soft_rst_cnt_q` loaded on `wdt_reset_req_i` rising edge.

---

## 4. Honest Verification Coverage Boundary

### Directly Executed & Passing on Current Host (`2026-12-13`)
- `python3 scripts/sync_manuscript.py --with-firmware` → **Exited `0`** (headers + Boot ROM + `6` Manuscript examples + linked `rtos_kernel_stack`).
- `make hal_check` (`gcc -std=c99 -Wall -Wextra -Werror`) → **Exited `0`** across all `6` C99 peripheral drivers & BSP headers.
- `pytest -v` → **`10 passed, 2 skipped` (`0` failed)**:
  - Boot ROM CRC-32 primary flash boot + corrupt-CRC recovery fallback + empty flash `halt(1)` on Golden ISS
  - `soc_isa_diag.s` full ISA (`M/B/Zfx/Atomics/MPU/AUTO_SP_SWAP/SYSCALL/EXC_MPU_FAULT`) on Golden ISS
  - Manuscript `ms32_isa.json` contract equivalence across SV package & C/LD headers
  - Structural SV hygiene (`36` modules balanced, all `58` CSRs present, Tang Primer 25K `.cst`/`.tcl` match, C99 HAL compile check, TRM docs + `push_to_github.py --dry-run`)
- `python3 push_to_github.py --dry-run` → **Exited `0`** (`80` source files cleanly verified against `.gitignore`).

### Skipped / Remaining (Pending EDA Tools & Physical Silicon)
- **`test_rtl_cosim_when_simulator_installed` (SKIPPED)** & **`test_formal_decoder_and_mpu_when_sby_installed` (SKIPPED):** Neither `verilator`/`iverilog`+`vvp` nor `sby`+`z3` is installed on this host. Live SystemVerilog compilation (`make lint`, `make sim_periph`, `make cosim`, `make sim_hil`) and SymbiYosys formal proofs (`make formal`) have **not yet been executed**.
- **Physical 2 × Tang Primer 25K Bring-Up (`make gowin` / `make oss_gowin`):** Pending Gowin EDA (`gw_sh`) or OSS CAD Suite (`yosys`+`nextpnr-himbaechel`+`gowin_pack`) + physical bench testing.

---

## 5. Remaining Release Checklist (Phase B.6 → Phase B.7 → Phase C)

1. **Install Simulation & Formal Toolchain (Linux):**
   ```bash
   sudo pacman -S verilator iverilog yosys z3   # + OSS CAD Suite for sby & nextpnr-himbaechel
   ```
2. **Execute EDA Verification Gate:**
   ```bash
   make lint && make sim_periph && make cosim && make sim_hil && make formal && pytest -v
   ```
3. **Synthesize & Verify Timing on Tang Primer 25K (`20.000 ns` @ `50 MHz`):**
   ```bash
   make gowin   # or make oss_gowin
   ```
4. **Flash Both Tang Primer 25K Boards & Verify Dual-Board HIL:**
   - Program `.fs` bitstream via `openFPGALoader -b tangprimer25k ...`
   - Flash primary `.ms32x` image at SPI offset `0x200000` (and recovery image at `0x300000`)
   - Connect USB-C UART (`115200 8N1`) to verify Stage-0 Boot ROM v1.1 banner & CRC-32 validation
   - Strap Board #0 (`F10=GND`), Board #1 (`F10=3.3V`), cross-wire PMOD1 `HIL_LINK` (**common `GND` ONLY — never connect `3.3V`**), and run `dual_board_hil_pingpong`
5. **Phase C — Plasma RTOS (`/home/utkarsh/plasma`):** Build `O(1)` `clz` preemptive kernel scheduler, MPU task sandboxes (`LOCK` kernel guard), lazy FPU switching, and dual-board `HIL_LINK` IPC on top of Nucleus C99 drivers and [trap_vector.s](file:///home/utkarsh/nucleus/sw/bsp/trap_vector.s).
