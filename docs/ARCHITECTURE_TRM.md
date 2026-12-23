# Nucleus architecture manual

**Applies to:** Nucleus v3.0 (2026-12-23) · **ISA:** Manuscript-32 v1.0.1 (`isa_id = 0x4D530101`)
· **Profile:** `MS32IMAB_Zfx`, optional `F` · little-endian · Kernel and User mode

How the hardware works inside: pipeline, privilege, memory protection, interrupts, bus, caches,
debug. For register layouts see [REGISTER_REFERENCE.md](REGISTER_REFERENCE.md), for what has been
tested [VERIFICATION_AND_SIGNOFF.md](VERIFICATION_AND_SIGNOFF.md).

---

## 1. Overview

Nucleus is a microcontroller-class SoC around `ms32_core`, an in-order CPU that implements
Manuscript-32. The decoder, the constants and the C headers are generated from the ISA
specification, so hardware and software cannot disagree about an encoding.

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
|  [Nucleus]    The hardware (nucleus_soc_top)                                         |
|               ms32_core + MPU + CLIC + Boot ROM + TCM + I-cache + peripherals        |
|       │       Wishbone B4 / AXI4-Lite, debug link, secure boot, lockstep trace port  |
|       │                                                                              |
|       ▼                                                                              |
|  [Plasma]     Real-Time OS (CRT0, 144B Trap Frame, CLIC Mode-1, CLZ O(1) Scheduler)  |
+======================================================================================+
```

---

## 2. Five-Stage Pipeline Microarchitecture ([ms32_core.sv](../rtl/core/ms32_core.sv))

Single-issue, in-order, five stages: `IF -> ID -> EX -> MEM -> WB`. Register-to-register code in
TCM runs at one instruction per cycle.

### 2.1 Stage Responsibilities & Critical Paths

```text
   +--------+     +--------+     +--------+     +--------+     +--------+
   |   IF   | --> |   ID   | --> |   EX   | --> |  MEM   | --> |   WB   |
   +--------+     +--------+     +--------+     +--------+     +--------+
   | PC Gen |     |Ref Dec |     |I/B ALU |     |dmem_req|     |Commit  |
   |2-entry |     |Checks  |     |4x DSP  |     |Byte Mux|     |GPR/FPR |
   |buffer  |     |Reg Read|     |32c DIV |     |Data MPU|     |CSR/ACC |
   |MPU,Trig|     |Hazard  |     |Opt FPU |     |Triggers|     |CLIC IRQ|
   |        |     |Forward |     |Br Tgt  |     |LR/AMO  |     |AUTO_SP |
   +--------+     +--------+     +--------+     +--------+     +--------+
       ^                                                           |
       +---------------- Flush & Redirect (Trap/ERET/Br) ----------+
```

1. **IF (Instruction Fetch):**
   - Requests one word at a time from boot ROM, TCM, or, through the instruction cache (§5), slow memory.
   - A **2-entry fetch buffer** keeps instructions that arrive while `ID` is stalled, so a stall never loses a word or repeats a bus access.
   - After a branch, trap or `eret`, a fetch still in flight is marked wrong-path and its answer is dropped.
   - Checks execute permission through the MPU's **fetch-page cache** (one 256-byte page, see §3.2): a fetch into a new page waits one cycle for the shared evaluator; fetches within the page cost nothing. Instruction address triggers (`ms32_triggers`) are checked every cycle.
   - Priority of faults found at fetch: misaligned PC, then MPU, then trigger.

2. **ID (Decode & Hazard Detection):**
   - Uses the decoder Manuscript generates (`ms32_decoder_ref`). A nonzero value in any fixed field is an illegal instruction (C-10).
   - Reads the `2R1W` GPR register file ([ms32_regfile.sv](../rtl/core/ms32_regfile.sv)) with hardwired `r0 == 0` and same-cycle write-first bypass.
   - Qualifies privileged operations (Kernel CSRs, `eret`, `wfi`, `mpu.inv`, `halt`) against `PSW.PRIV`; in User mode they raise `EXC_PRIV_VIOLATION`.

3. **EX (Execute & Branch Resolution):**
   - **I + B Combinational Unit ([ms32_alu_shift.sv](../rtl/core/ms32_alu_shift.sv)):** 1-cycle arithmetic, logic, comparisons and all `B` bitmanip instructions on shared datapaths: one 33-bit adder/subtractor (add/sub/addi and every signed/unsigned compare, `min/max*`), one rotate-right unit with masks (all shifts, rotates, `bext*`, `bfextu/bfexts`), one one-hot decoder (`bset*/bclr*/binv*`), and one leading-zero counter (`clz`, and `ctz` as `clz(bitrev(x))`). `bfexts` clips a field that runs past bit 31 exactly like the golden ISS (sign = `rs1[min(lsb+w-1, 31)]`).
   - **DSP Multiplier & `Zfx` Engine ([ms32_mul_dsp.sv](../rtl/core/ms32_mul_dsp.sv)):** two interchangeable multiply engines selected by `MUL_FAST`:
     - `MUL_FAST=1`: four 18×18 products in one cycle plus recombination, **2-cycle** latency. Use with vendor flows that map `*` onto hard DSP blocks (Gowin IDE, Vivado, Quartus, Radiant).
     - `MUL_FAST=0` (default): an iterative engine with one 33×9 signed multiplier, 4 steps MSB-chunk first (`acc = (acc << 8) + A × chunk`), **5-cycle** latency and about one sixth of the LUTs. The top chunk is signed when B is signed, so no correction terms are needed; `dot16` runs the high and low halves through the same engine.
     - Both latencies are constant and independent of operand values (C-04/INV-5), and both feed the same saturation and accumulate logic; lockstep co-simulation verifies both.
     - Single-cycle `Zfx` ops share one 33-bit adder (`qadd/qsub/qaddu/qsubu`) and two 17-bit lanes (`add16/sub16/qadd16/qsub16`); `macc*/msub*` share one 64-bit adder.
   - **Constant-Time Radix-2 Divider ([ms32_divider.sv](../rtl/core/ms32_divider.sv)):** 32 iterations for every operand value, 34 cycles from one instruction to the next, and `x / 0 = -1` (`0xFFFFFFFF`) and `INT_MIN / -1 = INT_MIN` (`rem = 0`), as the ISA requires.
   - **Optional IEEE-754 FPU ([ms32_fpu.sv](../rtl/core/ms32_fpu.sv)):** `ENABLE_FPU=1` adds 32 single-precision registers and all 22 `F` instructions, with the five rounding modes of `fcsr.RM`, subnormals, and the sticky flags `NV DZ OF UF NX`. A result can be used by the next instruction. With `ENABLE_FPU=0`, the default on both boards, it costs nothing.

4. **MEM (Memory & Atomic Ordering):**
   - Generates naturally aligned byte/halfword/word loads/stores (`dmem_be_o`), raising `EXC_LOAD_MISALIGN (4)` / `EXC_STORE_MISALIGN (6)` before issuing misaligned bus cycles.
   - Enforces strongly ordered MMIO serialization (an access from `0xF000_0000` up is never issued speculatively).
   - Evaluates **Data MPU** permissions (`ms32_mpu`) and Data Load/Store hardware triggers (`ms32_triggers`).
   - Executes **LR.W / SC.W** reservation tracking (cleared by conflicting CPU store OR snooped `DMA0` write) and locked **AMO*.W** read-modify-write sequences (`dmem_lock_o = 1`).

5. **WB (Architectural Writeback & Precise Trap Point):**
   - Single commit locus driving `wb_commit_valid_o` / `wb_trap_valid_o`.
   - Captures non-speculative `MPU_CFG[11:4]` fault attributes ONLY upon genuine retirement of a faulting instruction.
   - Latches `a0_shadow_q` into `exit_code_o` prior to asserting `halted_o` on `HALT`.
   - Takes an interrupt once MEM and WB are empty (§3.3).

### 2.2 What instructions cost

Measured on the RTL with the cycle counter: 64 copies of each instruction in TCM, default
configuration.

| Case | Cycles | Why |
| :--- | ---: | :--- |
| ALU, bit manipulation, saturating (`qadd`) and packed operations, also when each uses the last result | 1 | Forwarding from MEM and WB |
| Load or store, data and code in different TCM banks | 1 | |
| Load whose result the next instruction uses | 2 | One wait cycle |
| Load or store in the same 32 KB TCM bank as the code | 2 | The bank has one port; data goes first |
| Load from a peripheral register | 2 | |
| Branch not taken | 1 | |
| Branch taken, `jal`, `jalr` | 3 | Resolved in EX, two younger instructions discarded |
| Multiply, `macc`, `dot16` | 5 (`MUL_FAST=1`: 2 by design) | Independent of the operands |
| `div`, `divu`, `rem`, `remu` | 34 | Independent of the operands |
| `csrr` | 3 | Waits for older instructions, so counters and flags are never stale |
| `csrw` | 5 | Also restarts the fetch, so the new state applies to the next instruction |
| Atomic memory operation | 4 | Read and write are locked together |
| `syscall` into a handler of 4 instructions (`csrr`, `addi`, `csrw`, `eret`) and back | 19 | |

`constant_time.s` checks the "independent of the operands" rows: 24 operations, 144 operand pairs
each, compared by cycle count.

Two more rules matter to anyone changing the pipeline:

* A multi-cycle unit copies its operands when it starts. It may not start while an older load in
  WB still waits for slow memory, or it would copy a stale value (finding F-22).
* An `sc.w` right behind its `lr.w`, and back-to-back accumulator operations, get their inputs by
  forwarding, at no cost.

---

## 3. Privilege Architecture, `AUTO_SP_SWAP`, MPU & CLIC

### 3.1 `AUTO_SP_SWAP` Stack Switching State Transitions ([ms32_regfile.sv](../rtl/core/ms32_regfile.sv))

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

### 3.2 8-Region Hardware MPU Algorithm ([ms32_mpu.sv](../rtl/core/ms32_mpu.sv))

The MPU has **one** region evaluator (8 regions × base/limit comparators). Data accesses in MEM use it whenever they need it; otherwise it evaluates the current instruction-fetch page and the verdict is cached (page, fault, region). The cache is dropped on every WB redirect (trap, ERET, CSR write, `mpu.inv`, `fence.i`, interrupt), which covers every way the MPU registers, `PSW.PRIV`, `MPU_EN` or `KMPU_EN` can change. With the MPU off for the current privilege, fetches are permitted immediately. This halves the comparator logic of a two-port MPU.

1. Bypass check: If `!(priv_i ? psw_kmpu_en_i : psw_mpu_en_i)`, all accesses pass (`fault = 0`).
2. Priority scan `for r = 0 .. 7`: First region (`lowest index`) where:
   `mpu_base_q[r][MPU_ATTR_EN] && (addr >= {mpu_base_q[r][31:8], 8'h00}) && (addr <= {mpu_limit_q[r][31:8], 8'hFF})`
   is selected as `hit_region`.
3. If no region matches when MPU enforcement is enabled -> **default-deny fault** (`EXC_MPU_FAULT (10)`).
4. If matched: access passes **iff** `(priv_i || attr_USER)` AND permission for access type (`R`, `W`, or `X`) is `1`.
5. **Irreversible `LOCK`:** When `mpu_base_q[r][MPU_ATTR_LOCK] == 1`, hardware write strobes to BOTH `CSR_MPU_BASE[r]` AND `CSR_MPU_LIMIT[r]` are ignored until hard reset.

### 3.3 CLIC Priority & Mode-1 Vectored Dispatch ([ms32_clic.sv](../rtl/core/ms32_clic.sv))

- Among the pending and enabled lines, the highest 4-bit priority wins; the lowest number breaks a tie. The winner is registered, which costs one cycle of latency and keeps the comparison out of the critical path. It is recomputed after every CSR write, so a disabled interrupt is never taken late.
- It is taken if `PSW.IE = 1` and its priority is above `PSW.PRIO_THRESH`. `make formal` proves both, for every state.
- Mode-1 target calculation in `ms32_core`:
  - Sync exception: `PC <- {vtbase_q[31:2], 2'b00}`
  - Interrupt `id` when `vtbase_q[1:0] == 2'b01`: `PC <- {vtbase_q[31:2], 2'b00} + ((16 + id) << 2)`

**Latency.** When an interrupt is pending the core stops issuing, abandons a multiply, divide or
FPU operation that is still computing (clause C-02; it runs again after `eret`), lets the load,
store or atomic in MEM and WB finish, and then enters the handler. An interrupt that arrives during
a divide is taken 3 cycles later (57 in v2.0). The one thing that can delay it for long is a load
or store to slow memory: that cannot be undone, so the wait is bounded by the bus timeout.

---

## 4. Interconnect ([nucleus_interconnect.sv](../rtl/bus/nucleus_interconnect.sv))

```text
  CPU IF Port (through the I-cache, §5) ──┐
                 ├──► [ROM Arbitrator] (DMEM read wins over IF fetch) ──► BOOT_ROM
  CPU DMEM ──┐   │
             ├──► [Data Arbiter] (dmem_req > dma_req; dmem_lock_i freezes DMA)
  DMA0     ──┘   │
                 ├──► Banked TCM (TCM_KB/32 single-port 32 KB banks: fetch and data in
                 │     parallel on different banks; same bank -> data first, fetch next cycle)
                 ├──► MMIO Decode (UART0/GPIO/SPI0/I2C0/DMA0/WDT/PWM/CRC/HIL/SYSCTRL)
                 └──► Slow-Bus Arbiter (IF vs Data; mutual exclusion w/ Timeout Watchdog)
                       ├──► SDRAM Controller (0x2000_0000 when ENABLE_SDRAM=1)
                       ├──► SPI0 XIP Reader  (0x3000_0000 when EXT_XIP_OVERRIDE=0)
                       └──► External WB B4 / AXI4-Lite Bridge (0xE000_0000, 0xF001_0000+)
```

### Rules

- **DMA and atomics.** A DMA write clears any `lr.w` reservation. An atomic operation holds the bus
  lock between its read and its write, and no DMA access is granted in between.
- **No access can hang the CPU.** Every access to SDRAM, flash or the expansion bus, by fetch, data
  or DMA, is answered within `BUS_TIMEOUT_CYCLES` (65 535). On a timeout the
  Wishbone bridge withdraws its request. AXI4-Lite does not allow that, so its bridge waits for the
  late answer, and until it comes further accesses to that bus fail at once.
- **A denied access never reaches the bus.** An MPU fault or trigger on a load or store cancels it
  before any memory or peripheral sees it.
- **Peripherals on and off the chip.** Page `n` of `0xF000_n000` belongs to the chip if bit `n` of
  `SYSCTRL.PERIPH_MAP` is set. Other pages go to the expansion bus, so your own peripherals can sit
  next to the built-in ones.

The formal deck `nucleus_interconnect` proves these rules for unconstrained masters and targets,
including targets that never answer or answer without being asked.

---

## 5. Instruction cache ([nucleus_icache.sv](../rtl/mem/nucleus_icache.sv))

4 KB, direct-mapped, 256 lines of 4 words, for instruction fetches from `0x2000_0000` to
`0x3FFF_FFFF` (SDRAM, flash). Boot ROM and TCM are as fast as the cache and bypass it. Data
accesses are never cached, so there is no coherency problem with DMA.

* A hit takes 2 cycles, so cached straight-line code runs at up to one instruction every 2 cycles.
* On a miss the word the CPU wants is fetched first; the rest of the line follows, unless the CPU
  wants something else by then. The flash controller keeps the flash selected between consecutive
  words, which halves their cost (32 SPI clocks instead of 64).
* An error or timeout is reported for the word that was asked for, and is never cached.
* `fence.i` empties the cache (256 cycles). Use it after writing code (clause C-11).
* The MPU checks every fetch in the core, before the cache, so a hit cannot bypass it.

`ENABLE_ICACHE=0` removes it. It costs about 420 LUTs and 3 block RAMs on the Tang Primer 25K.

## 6. Debug module ([nucleus_debug.sv](../rtl/debug/nucleus_debug.sv))

The debugger shares the console's UART pins. The module has no bus port and no register-file port:
while the core is halted it feeds single instructions into the pipeline, with Kernel rights and the
MPU off, and moves data through `dscratch`. Halt, resume, single step, four hardware triggers,
reset-and-halt and all memory are reached this way. A halted core freezes the watchdog, and a
halt keeps an `lr.w` reservation, so debugging does not change what a program does.

`SYSCTRL.DEBUG_CTRL` locks it until the next power-on reset. Use:
[VIRTUAL_BOARD_AND_DEBUGGING.md](VIRTUAL_BOARD_AND_DEBUGGING.md). Security:
[SECURITY.md](SECURITY.md).

## 7. Resets

| Source | Resets | Keeps |
| :--- | :--- | :--- |
| Power-on, button S1 | Everything | TCM contents (not guaranteed) |
| Software (`SYSCTRL.SOFT_RESET`), watchdog, debugger | CPU and peripherals | `RESET_CAUSE`, `RESET_SCRATCH`, `UPTIME_US`, the debug lock, an open debug session |

The internal reset comes from one flip-flop, so every part of the chip leaves reset on the same
clock edge.

---

## 8. What an operating system gets

| Need | Hardware | Where |
| :--- | :--- | :--- |
| **O(1) Ready Bitmap Scan** | Combinational `clz rd, rs1` (`B` extension) | [ms32_alu_shift.sv](../rtl/core/ms32_alu_shift.sv) |
| **Zero-Overhead Kernel Stack Switch** | `PSW.AUTO_SP` (`bit 4`) + `KSP` (`0x016`) + `USP` (`0x017`) | [ms32_regfile.sv](../rtl/core/ms32_regfile.sv) |
| **144-Byte Preemption Frame** | `EPC`, `EPSW`, `RA`, `USP`, `GP..T9`, `ACC_LO`, `ACC_HI` (`36 × 4 = 144 B`) | [ms32_abi.h](../sw/include/ms32_abi.h), [trap_vector.s](../sw/bsp/trap_vector.s) |
| **Tickless / Periodic OS Tick** | 64-bit `TIME` (`0x052/0x053`) vs `TIMECMP` (`0x054/0x055`) -> `IRQ0` + `WFI` | [ms32_clic.sv](../rtl/core/ms32_clic.sv) |
| **Deferred Task Yield** | Writable `IRQ_PEND[1]` (`IRQ_SW` = `IRQ1`) | [ms32_clic.sv](../rtl/core/ms32_clic.sv) |
| **Kernel Memory Protection** | MPU Region `0` highest-priority + `LOCK` (`MPU_BASE0[6]`) | [ms32_mpu.sv](../rtl/core/ms32_mpu.sv) |
| **Lazy FPU Context Switch** | Toggle `PSW.FPU_EN` (`bit 2`) per task; traps on first FP insn (`ENABLE_FPU=1`) | [ms32_core.sv](../rtl/core/ms32_core.sv) |
| **Two-board communication** | 4-bit PMOD `HIL_LINK` (`0xF000_8000`, `IRQ7`) | [periph_hil_link.sv](../rtl/periph/periph_hil_link.sv) |

---

## 9. Banked TCM ([nucleus_tcm_ram.sv](../rtl/mem/nucleus_tcm_ram.sv))

The TCM at `0x1000_0000` is `TCM_KB / 32` single-port banks of 32 KB. Bank select is address bits `[16:15]`. The instruction port and the data port are served in the same cycle whenever they target different banks; the interconnect never lets both ports hit the same bank in one cycle (data wins, the fetch is not granted and retries). Each bank therefore needs only a single-port block RAM, which on Gowin GW5A costs **half** the BSRAM of a true dual-port array (64 KB = 32 blocks instead of 64). Linking code low and data/stack high, as the generated linker script does, keeps fetch and data in different banks.

## 10. What changed

### v3.0 (2026-12-23)

| Area | v2.0 | v3.0 |
| :--- | :--- | :--- |
| Clock on the Tang Primer 25K | 12.5 MHz | **25 MHz**, open-source tools |
| Fetch | 1-entry skid buffer | 2-entry buffer, no lost or repeated accesses |
| Slow memory | Every fetch from flash or SDRAM waits for the memory | 4 KB instruction cache, streaming flash reads |
| Interrupt during `div` | Taken after 57 cycles | Taken after 3 cycles |
| Bus errors | Some timeouts hung the CPU | Every access is bounded; proved |
| Debugging | Halt and triggers inside the core, no way to reach them | Debug link on the UART, debugger, lock |
| Boot ROM | CRC-32 | CRC-32 and optional LMS signatures with a minimum version |
| SDRAM controller | Never simulated: lost requests, read data late, byte masks not connected | Corrected, checked against data sheet timing, programs run from it in lockstep |
| FPU | Never compared with a reference | Checked against exact arithmetic; rounding modes, flags and subnormals corrected |
| Boards | Tang Primer 25K | Tang Primer 25K, ULX3S, virtual board |

### v2.0 (2026-12-21)

| Area | v1.1 | v2.0 |
| :--- | :--- | :--- |
| ISA contract | MS32 v1.0.0 | MS32 v1.0.1 (C-01…C-17, WPRI masks, reset table) |
| Verification | Static checks only; core never simulated | Lockstep co-simulation against the golden ISS on every instruction, formal proofs, 20 defects fixed ([VERIFICATION_AND_SIGNOFF.md](VERIFICATION_AND_SIGNOFF.md)) |
| TCM | True dual-port, did not fit GW5A-25 | Banked single-port, 32 blocks for 64 KB |
| Multiplier | 4×18×18 only | `MUL_FAST` choice: compact 5-cycle (default) or 2-cycle |
| ALU | One unit per operation | Shared adder, rotator, decoder and LZC |
| MPU | Two full comparator sets (fetch + data) | One shared evaluator + fetch-page cache |
| Boot ROM | Flash only, halt on empty flash, 96 KB stack | Flash or **UART serial boot**, TCM size from SYSCTRL |
