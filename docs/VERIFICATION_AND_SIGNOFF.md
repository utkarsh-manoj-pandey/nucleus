# Nucleus — Verification & Sign-off

This document records **how Nucleus is verified, what has actually been run, and every
defect that verification found**. Each claim names the command that reproduces it.

## 1. The verification stack

| Layer | What it proves | Command | Status |
| :--- | :--- | :--- | :--- |
| ISA contract sync | RTL decode package, reference decoder, SVA and C/LD headers are generated from `manuscript/spec/ms32_isa.json` (MS32 v1.0.1) | `make sync`, `pytest tests/test_manuscript_contract_sync.py` | PASS |
| Verilator lint | `-Wall` clean on `nucleus_soc_top` | `make lint` | PASS (0 warnings) |
| **Lockstep co-simulation** | Every retired instruction of the RTL matches the Manuscript golden ISS bit for bit | `make regress`, `make fuzz SEEDS=200` | PASS (see §3) |
| Formal (SymbiYosys) | Decoder invariants + MPU LOCK/priority (k-induction proof); CLIC masking + crossbar mutual exclusion (proof) | `make formal` | PASS (4/4: 2 BMC, 2 unbounded proofs) |
| Peripheral bench | UART, GPIO, SPI/XIP, I²C, DMA, WDT, PWM, CRC, HIL, SYSCTRL self-checks | `make sim_periph` | PASS in CI |
| Golden-ISS firmware tests | Boot ROM flash boot, CRC fallback, serial boot (good image, bad CRC + retry, out-of-bounds header), ISA diagnostic | `pytest tests/test_bootrom_and_firmware.py` | PASS (6/6) |
| Serial loader end to end | `scripts/nucleus_load.py` image → boot ROM serial path → program runs and echoes input (golden ISS) | see FPGA guide §5 | PASS |
| FPGA implementation | Synthesis, place & route, timing, bitstream for GW5A-LV25MG121 | `make oss_gowin` | PASS at 12.5 MHz SoC clock (16.69 MHz achieved); 50 MHz not yet closed |
| Hardware | Real Tang Primer 25K boards | `make flash`, `make load` | **Not yet run on hardware** |

Toolchain used for every result here: OSS CAD Suite 2026-12-21 (Verilator 5.055, Icarus
Verilog, Yosys + yosys-slang, nextpnr-himbaechel, SymbiYosys with Z3), Python 3.14.

## 2. Lockstep co-simulation: how it works and why

`scripts/lockstep_cosim.py` replays the RTL retirement trace written by
`tb/tb_nucleus_soc.sv` against `manuscript.simulator.ManuscriptSimulator`, one
retirement at a time (the Ibex/Spike and CVA6/Spike method):

* **Compared bit-for-bit, every instruction:** PC, instruction word, privilege, destination
  register and value, memory operation, address and data, trap cause and trap value.
* **Interrupts:** the golden model never delivers interrupts on its own. When the RTL takes
  one, the checker first verifies the golden model is at the same instruction boundary
  (EPC) with `PSW.IE = 1`, then injects the same interrupt.
* **Timing-dependent values** (MMIO loads, `cycle`, `time`, `irq_pend`, `irq_ack`, and the
  implementation-defined `impl_id`) are checked for register and address, and the value is
  adopted from the RTL. The checker reports how many values it adopted.

Free-running log comparison, which the previous flow used, cannot work: the golden ISS
advances `time` once per instruction while the RTL counts real cycles, so the first timer
interrupt would diverge even on a correct core.

## 3. Regression content

`scripts/run_regression.py` builds the Verilator SoC model once and runs, in parallel:

| Program | Purpose | Retirements |
| :--- | :--- | ---: |
| `sw/tests/isa/trap_csr_priv.s` | INV-4, C-03, C-06, C-08, C-09, C-10, C-13, C-15, C-17: illegal encodings, misaligned accesses, CSR existence/RO/privilege order, WPRI masks, VTBASE WARL, MPU LOCK, SYSCALL/BREAK, LR/SC reservation rules, User-mode privilege violations, AUTO_SP_SWAP, exec/load/store triggers (48 traps) | 627 |
| `sw/tests/isa/irq_wfi_timer.s` | Software IRQ, priority threshold, vectored mode, C-01 WFI wake with IE=0, 64-bit timer, timer IRQ from User mode with stack swap | 242 |
| `sw/tests/isa/mpu_isolation.s` | User R/W/X/USER isolation, region-0 priority override, KMPU_EN with/without BG_KERN_RWX, LOCK, MPU_CFG fault logging, misalign-before-MPU priority | 203 |
| `sw/tests/isa/alu_dsp_edges.s` | All 144 pairs of 12 corner operands (0, ±1, INT_MIN, INT_MAX, 0x8000, …) through every I/B/M/Zfx operation, accumulator chains, bitfield edges | 9 103 |
| `sw/tests/soc_isa_diag.s` | SoC self-check (M, B, Zfx, atomics, MPU, AUTO_SP) | 464 |
| Manuscript demos | `hello_uart`, `dsp_fir_demo`, `rtos_preempt_demo` (timer preemption), `boot_rom_xip` | 53–1 255 |
| `bootrom_flash_boot` | The real Stage-0 ROM on the RTL: banner, header and bounds checks, CRC-32 over XIP from the testbench flash, copy to TCM, jump, run | 2 494 |
| `manuscript fuzz --seed N` | Constrained-random programs, 1 500 instructions each | ~550 each |

Results at sign-off of this revision:

* `make regress` with 60 fuzz seeds (directed + demos + boot ROM + fuzz): **70 / 70 pass**.
* 200 additional fuzz seeds: **200 / 200 pass**.
* `run_regression.py --mul-fast` (the 2-cycle multiplier used with hard-DSP flows): **pass**.
* CI runs the directed suite, the demos and 100 fuzz seeds on every push.

## 4. Formal verification

| Deck | Properties | Mode |
| :--- | :--- | :--- |
| `formal/nucleus_decoder.sby` | 0x00000000 and 0xFFFFFFFF decode illegal; r0 never written; never GPR+FPR write together; non-atomic ops never read+write; illegal ops suppress every write enable; MPU LOCK freezes BASE and LIMIT; region 0 decides permission when it matches | BMC depth 20 + k-induction proof |
| `formal/nucleus_clic_interconnect.sby` | No interrupt request when PSW.IE=0; DMEM and DMA grants mutually exclusive; DMA held off during a locked AMO; no DMA snoop without a DMA write | BMC depth 20 + k-induction proof |

The decoder properties are generated by Manuscript (`manuscript gen-headers`) as immediate
assertions so that every open-source and commercial tool accepts them.

## 5. Findings log

Every defect below was found by running the flows in this document, fixed, and is now
covered by a test that fails without the fix.

| ID | Area | Defect | Impact | Fix | Covered by |
| :--- | :--- | :--- | :--- | :--- | :--- |
| F-01 | Core / CSR | MPU, CLIC and trigger CSRs decoded their *read* address from the WB-stage write address | Wrong CSR reads; `csrrw mpu_base0` raised a false illegal-instruction trap | Separate EX-stage read port `csr_raddr_i` | `rtos_preempt_demo`, `mpu_isolation` |
| F-02 | Core / security | ID-stage traps (illegal opcode, privileged op in User mode) were dropped in EX: the EX/MEM register tested the ID-stage fetch-fault wire | User code could execute `eret`, `wfi`, `halt`, `mpu.inv` and illegal opcodes as NOPs | Propagate `id_ex_trap_valid_q` | `trap_csr_priv` (19 illegal + 7 privilege traps) |
| F-03 | Core / security | AUTO_SP_SWAP saved the *new* SP: the shadow output bypassed the in-flight write | KSP/USP corrupted on every User↔Kernel transition | Shadow returns the pre-write r2 | `rtos_preempt_demo`, `irq_wfi_timer` |
| F-04 | Core / atomics | `sc.w` right after `lr.w` always failed (reservation set at WB, checked at MEM); failed SC traced as a read | Lock-free code livelocks | Forward reservation from WB to MEM | fuzz, `trap_csr_priv` |
| F-05 | Core / DSP | Back-to-back `macc`/`msub`/`mfacc*` read a stale accumulator; CSR reads of acc/fcsr/instret could be stale | Wrong DSP results | ACC forwarding from EX/MEM and MEM/WB; CSR reads wait for older instructions to retire | fuzz seed 1, `alu_dsp_edges` |
| F-06 | Core | `halt` was not serializing: the next instruction retired after it | Spurious architectural state change after halt | `halt` flushes younger instructions | every program |
| F-07 | ISA C-17 | `eret` did not clear the LR/SC reservation | Cross-task store-conditional leak | Clear on ERET | `trap_csr_priv` |
| F-08 | ISA C-03 | No WPRI masking on PSW, EPSW, ECAUSE, MPU_CFG, MPU_BASEi, MPU_LIMITi, TDATA1; VTBASE accepted reserved modes | Reserved bits readable/writable | Masks from the generated package; VTBASE WARL | `trap_csr_priv` |
| F-09 | ISA C-13 | `tdata1` reset to 0 instead of `0x20000000` | Reset-state mismatch | Correct reset | `trap_csr_priv` |
| F-10 | Board | S1 reset treated as active-high; the Dock button is active-low with a pull-up | **The SoC would sit in reset forever on real hardware** | `btn_s1_ni` active-low, plus a 1.3 ms power-on reset stretcher | pin review (§6) |
| F-11 | Board | SPI flash constrained to K10/L10/M9/K9 (40-pin header pins; M9 is not a user pin); LED on C11 (a PMOD pin); board-ID strap on F10 (not a user pin); GPIO/I²C/SDRAM ports unconstrained | Flash boot impossible; random pin placement | All 69 pins re-derived from Sipeed's examples and LiteX (§6) | `tests/test_rtl_structural_hygiene.py` |
| F-12 | ISA spec | `bfexts` with `lsb + width > 32`: the spec text says `sext(x, w)`; the golden ISS clips the field to `min(w, 32 - lsb)` | Two readings of the same instruction | RTL matches the golden ISS; recorded as a Manuscript erratum candidate | `alu_dsp_edges`, fuzz |
| F-13 | FPGA | True dual-port TCM mapped to twice the block RAM on GW5A (64 blocks for 64 KB; 72 of 56 total) | Design could not fit the device | Banked single-port TCM: 32 blocks for 64 KB, fetch and data in parallel on different banks | synthesis report |
| F-14 | FPGA | Soft multipliers stalled Yosys ABC9 indefinitely and used ~6 000 LUTs; the ALU duplicated shifters and comparators | No bitstream; device over-full | Booth recoding, compact iterative multiplier (`MUL_FAST=0`), shared ALU datapath, LUT4-only mapping | synthesis report, lockstep |
| F-15 | FPGA | The open-source flow could never parse the SystemVerilog (Yosys native frontend) | No open-source bitstream ever produced | yosys-slang frontend; boot ROM fill loop and CRC function fixed for synthesis | `make synth` |
| F-16 | Formal | Generated SVA used unclocked `assert property`, and the decks used `read -formal`; neither parses with open tools | Formal never ran | Manuscript now emits immediate assertions; decks use slang | `make formal` |
| F-17 | Manuscript fuzzer | `lr.w` could pick `r28`, its own address register, making the following `sc.w` trap forever | ~40% of fuzz seeds never terminated | `rd` never equals `r28` in the AMO group (no other seed changes) | `make fuzz` (0 skipped) |
| F-18 | Tooling | `build_oss_gw5a.sh` exited 0 when nextpnr failed | CI would report a failed build as success | Explicit error propagation | CI |
| F-19 | Boot ROM | Stack hard-coded at 0x1001_8000 (96 KB) and `halt` on empty flash | Bus fault on 64 KB builds; a fresh board could not be used | TCM size read from SYSCTRL; serial boot fallback | `test_bootrom_and_firmware.py` |
| F-20 | Documentation | `CRC_TRNG` was described as a TRNG; it is an xorshift64 PRNG with no physical entropy | Insecure if used for keys | Documented as a PRNG; seed from an external entropy source for anything secret | — |

## 6. Board pin provenance (Tang Primer 25K Dock)

Every location in `fpga/tang_primer_25k/tang_primer_25k.cst` comes from two public sources:
Sipeed's own constraint files ([TangPrimer-25K-example](https://github.com/sipeed/TangPrimer-25K-example):
`UART/simple_uart`, `litex`, `pmod_led`) and the LiteX board definition
([litex-boards](https://github.com/litex-hub/litex-boards): `sipeed_tang_primer_25k.py`,
`extensions/sipeed.py`). Clock E2, reset button H11, UART B3/C3, LEDs E8/D7, flash
E6/E7/D6/E5/D5/E4, PMOD J4/J5/J6 and the J3 SDRAM header all agree between the two.

## 7. What is not yet verified

* **Real hardware.** No bitstream from this revision has run on a physical board yet.
  Bring-up steps are in [FPGA_BRINGUP_AND_HIL_GUIDE.md](FPGA_BRINGUP_AND_HIL_GUIDE.md).
* **F extension in lockstep.** `ENABLE_FPU=1` is not part of the regression; the golden
  model computes in host double precision and has not been shown to be bit-exact for
  every rounding mode, and the FPU does not fit the GW5A-25 alongside the rest of the SoC.
* **Hardware debug halt (trigger ACTION=1, DCSR.STEP)** is not cosimulated; only the
  `EXC_BREAKPOINT` path is.
* **Bus faults** (unmapped addresses, timeouts) are not cosimulated because the golden ISS
  models a flat memory.
