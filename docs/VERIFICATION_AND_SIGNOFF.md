# Nucleus 32-bit CPU SoC — Five-Tier Industrial Verification & Signoff Methodology

**Document ID:** `NUCLEUS-DV-PLAN-1.1`
**Regression Commands:** `pytest -v`, `make hal_check`, `make lint`, `make sim_periph`, `make cosim`, `make sim_hil`, `make formal`

---

## 1. Five-Tier Verification Strategy

| Tier | Methodology | Coverage Scope | Automated Target | Host Status |
| :--- | :--- | :--- | :--- | :--- |
| **Tier 1** | Static Structural & ABI Equivalence | All `36` SV modules balanced (`module`/`generate`/`case`), all `58` CSRs present in RTL, Tang Primer 25K `.cst`/`.tcl` port alignment, `ms32_isa.json` contract equality, C99 HAL strict `-Wall -Wextra -Werror`, git hygiene | `pytest -v` + `make hal_check` | **PASSING** |
| **Tier 2** | Golden ISS Boot ROM & Diagnostic Execution | Stage-0 Boot ROM (`<= 16 KB`) primary flash boot, dynamic `BAUD_DIV=434`, **corrupt-CRC32 primary fallback**, missing-slot `halt(1)`, and `soc_isa_diag.s` (`M/B/Zfx/Atomics/MPU/AUTO_SP_SWAP/SYSCALL`) | `pytest -v` | **PASSING** |
| **Tier 3** | Formal BMC & Unbounded Proof (`sby` + `z3`) | Decoder `valid ^ illegal`, all `8` MPU region `LOCK` invariance & `Region 0` override, CLIC `IE` gating, Crossbar `dmem_gnt` vs `dma_gnt` exclusion & `dmem_lock_i` atomic protection | `make formal` | **Ready (Needs `sby` + `z3`)** |
| **Tier 4** | Cycle-Exact RTL Simulation & Differential Cosim | `tb_periph_suite.sv` (`UART0` BIST, `GPIO` IRQ, `CRC32=="123456789"`, `TRNG`, `PWM`, `WDT` reset + scratch retention, `HIL_LINK`) + `tb_nucleus_soc.sv` differential `CommitRecord` comparison against Manuscript ISS (`demos` + `5` CRTG fuzzer seeds) | `make sim_periph` / `make cosim` | **Ready (Needs `verilator` / `iverilog`)** |
| **Tier 5** | Dual-Board Async Clock & Hardware Bring-Up | `tb_dual_board_hil.sv` (`50.0 MHz` vs `49.5 MHz` crossed PMOD ping-pong) + physical `gw_sh`/`oss_gowin` PnR + UART/XIP/HIL bring-up on `2 × Tang Primer 25K` | `make sim_hil` / `make gowin` | **Pending EDA & Hardware** |

---

## 2. Detailed Formal Property Inventory (`formal/`)

### 2.1 Decoder & 8-Region MPU ([ms32_formal_top.sv](file:///home/utkarsh/nucleus/formal/ms32_formal_top.sv), [nucleus_decoder.sby](file:///home/utkarsh/nucleus/formal/nucleus_decoder.sby))
- Includes `ms32_decoder_sva.svh` auto-exported by Manuscript.
- **Total Encoding Safety:** `assert (valid_o ^ illegal_o)` across arbitrary `32`-bit inputs and `fpu_enabled_i` states.
- **All-Region Lock Permanence:** For `r in 0..7`: if `$past(u_mpu.mpu_base_q[r][MPU_ATTR_LOCK])`, both `u_mpu.mpu_base_q[r]` and `u_mpu.mpu_limit_q[r]` remain invariant under arbitrary CSR writes until reset.
- **Lowest-Index Region 0 Precedence:** Confirms matching Region 0 dictates allow/fault outcome and reports `mem_fault_region_o == 4'd0` regardless of overlapping Region `1..7` descriptors.

### 2.2 CLIC & Crossbar Safety ([nucleus_clic_interconnect_formal.sv](file:///home/utkarsh/nucleus/formal/nucleus_clic_interconnect_formal.sv), [nucleus_clic_interconnect.sby](file:///home/utkarsh/nucleus/formal/nucleus_clic_interconnect.sby))
- **Global Interrupt Masking:** `if (!psw_ie_i) assert (!irq_req)`.
- **Single-Master Data Bus Ownership:** `assert (!(dmem_gnt && dma_gnt))`.
- **Atomic RMW Lock Guard:** `if (dmem_lock_i) assert (!dma_gnt && !snoop_valid)`.

---

## 3. Standalone Peripheral Regression Suite ([tb_periph_suite.sv](file:///home/utkarsh/nucleus/tb/tb_periph_suite.sv))

1. **IEEE 802.3 Hardware CRC-32 KAT:** Feeds ASCII `"123456789"` into `CRC_DATA8` after `0xFFFF_FFFF` initialization -> asserts `CRC_RESULT === 32'hCBF4_3926`.
2. **Entropy PRNG Progression:** Reads sequential samples -> asserts `rng1 != rng2`.
3. **UART0 Internal BIST Loopback:** Enables `IRQ_CTRL[2]` (`LOOPBACK_EN`) and `RX_IRQ_EN`, transmits `0xA5` -> asserts `IRQ2` + `RX_DATA[7:0] === 8'hA5`.
4. **GPIO Rising-Edge IRQ & W1C:** Raises `gpio_in[0]` -> asserts `IRQ3`, writes W1C `0x1` to `IRQ_PEND` -> verifies deassertion.
5. **4-Channel PWM Duty Verification:** Programs `ARR=7`, `CCR0=2`, enables `CH0` -> verifies non-stuck dynamic PWM switching waveform.
6. **HIL_LINK Loopback:** Enables `CTRL[0]` (`LOOPBACK_EN`), transmits `0xCAFE_BABE` -> verifies exact readback.
7. **WDT Reset + SYSCTRL Retention:** Writes `0x1234_5678` to `SYSCTRL_SCRATCH`, unlocks `WDT` with `0x554E_4C4B`, lets `WDT_COUNT=10` expire -> verifies `SYSCTRL.RESET_CAUSE == 2` (`WDT_RESET`) AND `RESET_SCRATCH === 32'h1234_5678`.

---

## 4. Differential Co-Simulation Protocol ([run_cosim.py](file:///home/utkarsh/nucleus/scripts/run_cosim.py) & [tb_nucleus_soc.sv](file:///home/utkarsh/nucleus/tb/tb_nucleus_soc.sv))

`tb_nucleus_soc` records one `CommitRecord` JSON line per retired instruction (`wb_commit_valid_o`) or precise trap (`wb_trap_valid_o`):
- Fields: `cycle`, `pc`, `word`, `priv`, `rd`, `rd_val`, `mem_op` (`R8/R16/R32/W8/W16/W32`), `mem_addr`, `mem_val`, `trap`, `trap_cause`, `trap_tval`.
- `python3 -m manuscript cosim <golden.jsonl> <rtl.jsonl>` compares architectural commits one-by-one across `hello_uart`, `rtos_preempt_demo`, `dsp_fir_demo`, `boot_rom_xip`, and CRTG randomized fuzz streams (`2026..2030`).
