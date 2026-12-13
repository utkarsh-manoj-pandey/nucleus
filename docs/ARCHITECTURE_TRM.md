# Nucleus 32-bit CPU SoC — Silicon Architecture Technical Reference Manual (TRM)

**Document ID:** `NUCLEUS-TRM-ARCH-1.1`
**Architecture:** `MS32IMAB_Zfx` (+ Optional `F`) | **Endianness:** Little-Endian | **Privilege Levels:** Kernel (`M`, `1`), User (`U`, `0`)
**License:** Solderpad Hardware License v2.1 (`SPDX: Apache-2.0 WITH SHL-2.1`)

---

## 1. Executive Architecture & Design Philosophy

**Nucleus** implements a deterministic, single-chip 32-bit microcontroller and real-time System-on-Chip engineered directly from the **Manuscript-32 (`MS32 v1.0.0`)** ISA contract ([/home/utkarsh/manuscript](file:///home/utkarsh/manuscript)) for hosting **Plasma RTOS** ([/home/utkarsh/plasma](file:///home/utkarsh/plasma)). Every subsystem — pipeline decode, DSP datapath, interrupt controller, hardware memory protection, atomic coherency, crossbar watchdog, and integrated peripherals — is structured for deterministic cycle behavior and clean synthesis across FPGA vendors.

```text
+======================================================================================+
|                           ECOSYSTEM VERTICAL INTEGRATION                             |
|                                                                                      |
|  [Manuscript] ms32_isa.json (146 Insns, 0 Collisions, 58 CSRs, 12 Exceptions)       |
|       │                                                                              |
|       ├──► scripts/sync_manuscript.py ──► rtl/include/ms32_isa_pkg.sv                |
|       │                                   rtl/include/ms32_decoder_ref.sv            |
|       │                                   rtl/include/ms32_decoder_sva.svh           |
|       │                                   sw/include/{ms32_csr,abi,intrinsics}.h     |
|       │                                                                              |
|       ▼                                                                              |
|  [Nucleus]    Single-Chip SoC Silicon (nucleus_soc_top)                              |
|               ms32_core + MPU + CLIC + Boot ROM + ITCM/DTCM + 11 Peripherals         |
|       │       Wishbone B4 / AXI4-Lite + wb_* Cosim Port + Boot ROM MS32X Loader      |
|       │                                                                              |
|       ▼                                                                              |
|  [Plasma]     Real-Time OS (CRT0, 144B Trap Frame, CLIC Mode-1, CLZ O(1) Scheduler)  |
+======================================================================================+
```

---

## 2. Five-Stage Pipeline Microarchitecture ([ms32_core.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_core.sv))

Nucleus uses a single-issue, in-order `5`-stage scalar pipeline (`IF -> ID -> EX -> MEM -> WB`) designed to balance high `Fmax` on `GW5A`/Artix-7/ECP5 LUTs against `1.0` peak IPC across register-to-register and TCM workloads.

### 2.1 Stage Responsibilities & Critical Paths

```text
   +--------+     +--------+     +--------+     +--------+     +--------+
   |   IF   | --> |   ID   | --> |   EX   | --> |  MEM   | --> |   WB   |
   +--------+     +--------+     +--------+     +--------+     +--------+
   | PC Gen |     |Ref Dec |     |I/B ALU |     |dmem_req|     |Commit  |
   |Skid Buf|     |SVA Chk |     |4x DSP  |     |Byte Mux|     |GPR/FPR |
   |IF MPU  |     |Reg Read|     |32c DIV |     |Data MPU|     |CSR/ACC |
   |IF Trig |     |Hazard  |     |Opt FPU |     |Triggers|     |CLIC IRQ|
   |        |     |Forward |     |Br Tgt  |     |LR/AMO  |     |AUTO_SP |
   +--------+     +--------+     +--------+     +--------+     +--------+
       ^                                                           |
       +---------------- Flush & Redirect (Trap/ERET/Br) ----------+
```

1. **IF (Instruction Fetch):**
   - Drives `imem_req_o` / `imem_addr_o` targeting `BOOT_ROM`, zero-wait `ITCM` Port A, or slow `XIP`/`SDRAM` bridges.
   - Maintains a **1-entry fetch skid buffer** (`skid_valid_q`, `skid_instr_q`, `skid_pc_q`) so single-cycle backpressure from `ID` never drops an instruction returning from synchronous B-SRAM.
   - Tracks in-flight fetches during pipeline redirects (`imem_abort`), cleanly discarding stale instructions returning from flushed branches, traps, or `ERET`.
   - Evaluates `IF`-port hardware MPU checks (`access = X`) and instruction-fetch address watchpoints (`ms32_triggers`).

2. **ID (Decode & Hazard Detection):**
   - Instantiates Manuscript's auto-generated `ms32_decoder_ref` alongside `ms32_decoder_sva.svh` and an explicit hardware validation guard over `OP_DSP_R` fixed bits.
   - Reads the `2R1W` GPR register file ([ms32_regfile.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_regfile.sv)) with hardwired `r0 == 0` and same-cycle write-first bypass.
   - Qualifies privileged operations (`CSRs` with `PRIV=K`, `ERET`, `WFI`, `MPU.INV`, `HALT`) against current `PSW.PRIV`, flagging `EXC_PRIV_VIOLATION (9)` deterministically when executed in User Mode (`PRIV == 0`).

3. **EX (Execute & Branch Resolution):**
   - **I + B Combinational Unit ([ms32_alu_shift.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_alu_shift.sv)):** 1-cycle arithmetic, logic, comparisons, funnel shifter, and all `B` bitmanip instructions (`clz`, `ctz`, `popcnt`, `rev`, `bitrev`, `sext.*`, `zext.h`, `rol`, `ror*`, `andn`, `orn`, `xnor`, `min/max*`, `bset*/bclr*/binv*/bext*`, `bfextu/bfexts`).
   - **DSP Multiplier & `Zfx` Engine ([ms32_mul_dsp.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_mul_dsp.sv)):** Maps 32×32 multiplication onto a 2-cycle `4 × 18×18` multiplier structure plus single-cycle combinational saturating/SIMD16 ops and 64-bit `ACC` (`macc`, `maccu`, `msub`, `msubu`, `clracc`, `mfacclo`, `mfacchi`, `mtacclo`, `mtacchi`).
   - **Constant-Time Radix-2 Divider ([ms32_divider.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_divider.sv)):** Always executes `32` cycles regardless of operand magnitude (zero timing side channels) while obeying `x / 0 = -1` (`0xFFFFFFFF`) and `INT_MIN / -1 = INT_MIN` (`rem = 0`).
   - **Optional IEEE-754 FPU ([ms32_fpu.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_fpu.sv)):** Excluded (`0` LUTs, `0` registers) when `ENABLE_FPU=0`; instantiates `32 × 32`-bit FPR bank + IEEE-754 single-precision operations + sticky `FCSR` (`NV`, `DZ`, `OF`, `UF`, `NX`) when `ENABLE_FPU=1`.

4. **MEM (Memory & Atomic Ordering):**
   - Generates naturally aligned byte/halfword/word loads/stores (`dmem_be_o`), raising `EXC_LOAD_MISALIGN (4)` / `EXC_STORE_MISALIGN (6)` before issuing misaligned bus cycles.
   - Enforces strongly ordered MMIO serialization (`0xF000_0000+` accesses wait cleanly behind unresolved control-flow).
   - Evaluates **Data MPU** permissions (`ms32_mpu`) and Data Load/Store hardware triggers (`ms32_triggers`).
   - Executes **LR.W / SC.W** reservation tracking (cleared by conflicting CPU store OR snooped `DMA0` write) and locked **AMO*.W** read-modify-write sequences (`dmem_lock_o = 1`).

5. **WB (Architectural Writeback & Precise Trap Point):**
   - Single commit locus driving `wb_commit_valid_o` / `wb_trap_valid_o`.
   - Captures non-speculative `MPU_CFG[11:4]` fault attributes ONLY upon genuine retirement of a faulting instruction.
   - Latches `a0_shadow_q` into `exit_code_o` prior to asserting `halted_o` on `HALT`.
   - Drains active MEM transactions before dispatching pending CLIC interrupts (`wb_irq_fire`), keeping cosim commit ordering exact.

### 2.2 Pipeline Hazard, Forwarding & Stall Matrix

| Condition | Hardware Resolution | Cycle Penalty |
| :--- | :--- | :--- |
| `EX` ALU / `SHIFT` → next instruction `EX` | `EX → EX` bypass mux | `0` cycles |
| `MEM` load / result → consumer in `EX` | `MEM → EX` bypass mux (after 1-cycle load-use check) | `0` cycles (if separated by 1 insn) |
| Load (`EX`) → immediate dependent consumer (`ID`) | **1-cycle Load-Use Interlock** (`stall_if_id` injects bubble into `EX`) | `1` cycle |
| Multi-cycle `MUL/DSP` (`2` cyc), `DIV` (`32` cyc), or `FPU` | Upstream pipeline stall (`busy_o` holds `IF`/`ID` + `EX`; downstream `mem_stall_i` freezes multi-cycle state safely) | Unit latency `- 1` |
| Taken Branch (`EX`) or `JAL` / `JALR` (`EX`) | Flushes `IF`/`ID` (`2`-cycle taken branch/jump redirect penalty) | `2` cycles |
| Slow Bus Wait (`XIP` Flash, `SDR SDRAM`, Wishbone, AXI4-Lite) | Asserts `mem_stall_i`; stalls pipeline until `rvalid` or `BUS_TIMEOUT_CYCLES` (`EXC_BUS_TIMEOUT`) | Slave latency |
| Precise Exception or Drained `CLIC` Interrupt (`WB`) | Flushes `IF/ID/EX/MEM`, saves `EPSW/EPC/ECAUSE/ETVAL`, swaps `r2 <-> {USP/KSP}` if `AUTO_SP=1`, jumps to `VTBASE` | `3`–`4` cycles |

---

## 3. Privilege Architecture, `AUTO_SP_SWAP`, MPU & CLIC

### 3.1 `AUTO_SP_SWAP` Stack Switching State Transitions ([ms32_regfile.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_regfile.sv))

```text
   [User Mode: PRIV=0]                       [Kernel Mode: PRIV=1]
    r2  == User SP (active)                   r2  == Kernel SP (active)
    KSP == Saved Kernel SP                    USP == Saved User SP
           │                                         ▲
           │ Trap / IRQ (PSW.AUTO_SP == 1)           │ ERET (EPSW.PRIV==0 && EPSW.AUTO_SP==1)
           ├─────────────────────────────────────────┤
           │  Atomic Single-Cycle Swap at WB Commit: │
           │    USP_next <- r2    |   r2_next <- USP │
           │    r2_next  <- KSP   |   KSP_next <- r2 │
           ▼                                         │
```

### 3.2 8-Region Hardware MPU Algorithm ([ms32_mpu.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_mpu.sv))

1. Bypass check: If `!(priv_i ? psw_kmpu_en_i : psw_mpu_en_i)`, all accesses pass (`fault = 0`).
2. Priority scan `for r = 0 .. 7`: First region (`lowest index`) where:
   `mpu_base_q[r][MPU_ATTR_EN] && (addr >= {mpu_base_q[r][31:8], 8'h00}) && (addr <= {mpu_limit_q[r][31:8], 8'hFF})`
   is selected as `hit_region`.
3. If no region matches when MPU enforcement is enabled -> **default-deny fault** (`EXC_MPU_FAULT (10)`).
4. If matched: access passes **iff** `(priv_i || attr_USER)` AND permission for access type (`R`, `W`, or `X`) is `1`.
5. **Irreversible `LOCK`:** When `mpu_base_q[r][MPU_ATTR_LOCK] == 1`, hardware write strobes to BOTH `CSR_MPU_BASE[r]` AND `CSR_MPU_LIMIT[r]` are ignored until hard reset.

### 3.3 CLIC Priority & Mode-1 Vectored Dispatch ([ms32_clic.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_clic.sv))

- Priority scan across `irq_pend_w & irq_en_q`: selects line `i` maximizing `4-bit prio[i]` (lowest index breaks ties).
- Fires `irq_req_o = 1` iff `psw_ie_i && (winning_prio > psw_prio_thresh_i)`.
- Mode-1 target calculation in `ms32_core`:
  - Sync exception: `PC <- {vtbase_q[31:2], 2'b00}`
  - Interrupt `id` when `vtbase_q[1:0] == 2'b01`: `PC <- {vtbase_q[31:2], 2'b00} + ((16 + id) << 2)`

---

## 4. Interconnect Arbitration, Coherency & Timeout FSM ([nucleus_interconnect.sv](file:///home/utkarsh/nucleus/rtl/bus/nucleus_interconnect.sv))

```text
  CPU IF Port  ──┐
                 ├──► [ROM Arbitrator] (DMEM read wins over IF fetch) ──► BOOT_ROM
  CPU DMEM ──┐   │
             ├──► [Data Arbiter] (dmem_req > dma_req; dmem_lock_i freezes DMA)
  DMA0     ──┘   │
                 ├──► TCM Port B (Zero-Wait, Dual-Port independent from IF Port A)
                 ├──► MMIO Decode (UART0/GPIO/SPI0/I2C0/DMA0/WDT/PWM/CRC/HIL/SYSCTRL)
                 └──► Slow-Bus Arbiter (IF vs Data; mutual exclusion w/ Timeout Watchdog)
                       ├──► SDRAM Controller (0x2000_0000 when ENABLE_SDRAM=1)
                       ├──► SPI0 XIP Reader  (0x3000_0000 when EXT_XIP_OVERRIDE=0)
                       └──► External WB B4 / AXI4-Lite Bridge (0xE000_0000, 0xF001_0000+)
```

### Bus Watchdog & Coherency Rules
- **DMA Write Snoop:** Whenever `DMA0` is granted a write (`sel_dma && data_can_start && data_we`), `snoop_wr_valid_o` broadcasts `dma_addr_i` back to `ms32_core`, clearing any active `LR.W` reservation automatically.
- **Locked RMW Protection:** `AMO*.W` holds `dmem_lock_i = 1`, preventing `DMA0` arbitration until the atomic store commits.
- **Watchdog Timeout:** When an external slow transaction (`TGT_SDRAM`, `TGT_XIP`, `TGT_EXT`) exceeds `BUS_TIMEOUT_CYCLES` without response, the crossbar injects `dmem_err_o = 1` and `dmem_timeout_o = 1`, trapping to `EXC_BUS_TIMEOUT (11)` with `ETVAL = fault_addr`.

---

## 5. Plasma RTOS Hardware-Software Integration Contract

| OS Mechanism | Nucleus Hardware Feature | Link / Offset Reference |
| :--- | :--- | :--- |
| **O(1) Ready Bitmap Scan** | Combinational `clz rd, rs1` (`B` extension) | [ms32_alu_shift.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_alu_shift.sv) |
| **Zero-Overhead Kernel Stack Switch** | `PSW.AUTO_SP` (`bit 4`) + `KSP` (`0x016`) + `USP` (`0x017`) | [ms32_regfile.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_regfile.sv) |
| **144-Byte Preemption Frame** | `EPC`, `EPSW`, `RA`, `USP`, `GP..T9`, `ACC_LO`, `ACC_HI` (`36 × 4 = 144 B`) | [ms32_abi.h](file:///home/utkarsh/nucleus/sw/include/ms32_abi.h), [trap_vector.s](file:///home/utkarsh/nucleus/sw/bsp/trap_vector.s) |
| **Tickless / Periodic OS Tick** | 64-bit `TIME` (`0x052/0x053`) vs `TIMECMP` (`0x054/0x055`) -> `IRQ0` + `WFI` | [ms32_clic.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_clic.sv) |
| **Deferred Task Yield** | Writable `IRQ_PEND[1]` (`IRQ_SW` = `IRQ1`) | [ms32_clic.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_clic.sv) |
| **Kernel Memory Protection** | MPU Region `0` highest-priority + `LOCK` (`MPU_BASE0[6]`) | [ms32_mpu.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_mpu.sv) |
| **Lazy FPU Context Switch** | Toggle `PSW.FPU_EN` (`bit 2`) per task; traps on first FP insn (`ENABLE_FPU=1`) | [ms32_core.sv](file:///home/utkarsh/nucleus/rtl/core/ms32_core.sv) |
| **Multi-Board RTOS IPC** | Cross-board 4-bit PMOD `HIL_LINK` (`0xF000_8000`, `IRQ7`) | [periph_hil_link.sv](file:///home/utkarsh/nucleus/rtl/periph/periph_hil_link.sv) |
