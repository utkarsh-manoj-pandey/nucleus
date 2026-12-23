# Nucleus verification report

**Applies to:** Nucleus v3.0 (2026-12-23)

How Nucleus is tested, what was run on this revision, every defect that testing found, and what
is still untested. Each result names the command that reproduces it.

**Nothing in this report was run on a physical board.** The results are simulation, formal proof
and FPGA builds that meet timing.

## 1. Results

All of these ran on 2026-12-23 on the sources of this revision, with no failure.

| Check | Command | Result |
| :--- | :--- | :--- |
| Lockstep, default options | `run_regression.py --fuzz-seeds 100 --storm-seeds 40` | 154 of 154 programs |
| Lockstep, 2-cycle multiplier | `run_regression.py --mul-fast` | 46 of 46 |
| Lockstep, AXI4-Lite bus | `run_regression.py --axi` | 46 of 46 |
| Lockstep, programs in SDRAM | `run_regression.py --sdram` | 46 of 46 |
| Lockstep, FPU against exact arithmetic | `run_regression.py --fpu` | 32 of 32 |
| Proofs | `make formal` | 6 of 6 |
| Virtual board: loader, debugger, bus errors | `pytest tests/test_debug_link.py` | 9 of 9 tests |
| Virtual board: secure boot, 16 kinds of forged image refused | `pytest tests/test_secure_boot.py` | 9 of 9 tests |
| Boot ROM on the golden model, ISA contract, structure, C syntax | `pytest` on the other three files | 14 of 14 tests |
| SDRAM controller, 3 clocks and 3 clock delays | `make sim_sdram` | 9 of 9 |
| Peripherals and bus bridges | `make sim_periph` | pass |
| Two SoCs over the HIL-Link | `make sim_hil` | pass |
| Lint, Verilator `-Wall` | `make lint` | no warnings |
| Tang Primer 25K bitstream | `make oss_gowin` | 25 MHz met: 26.0 MHz reached |
| The same with the SDRAM controller | `SDRAM=1 build_oss_gw5a.sh` | 25 MHz met: 26.2 MHz reached |
| ULX3S 85F bitstream | `make ulx3s` | 25 MHz met: 28.6 MHz reached |


Tools: OSS CAD Suite 2026-12-21 (Verilator 5.055, Icarus Verilog, Yosys with yosys-slang,
nextpnr, SymbiYosys with Z3 and Bitwuzla), Python 3.14.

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

### Storms

A correct program must give the same result however often it is disturbed. For the storm runs the
testbench adds, at random moments, interrupts, debugger halts and resumes, and wait states on the
expansion bus. The program and the golden model are unchanged, and every retired instruction must still
match. This is what found F-22 and F-23.

### Floating point

The golden model computes `F` instructions with the host's floating point. It ignores the
rounding mode, does not set the inexact and underflow flags for ordinary operations, and copies
the host's NaN bit patterns. It is therefore no reference for an FPU. With `--fpu`, the checker
takes the results from [fp_reference.py](../scripts/fp_reference.py) instead, which computes every
operation exactly with rational numbers and rounds once, as IEEE 754 defines it. That reference
agreed with the host's hardware on 268 980 cases in the default rounding mode.

## 3. Regression content

`scripts/run_regression.py` builds the SoC once and runs, in parallel:

| Program | Purpose |
| :--- | :--- |
| `trap_csr_priv.s` | Illegal encodings, misaligned accesses, CSR existence, access and privilege order, reserved fields, MPU lock, `syscall`/`break`, reservation rules, User-mode violations, stack switch, triggers (48 traps) |
| `fetch_misalign.s` | `EXC_INSTR_MISALIGN` for every unaligned offset; `jalr` alignment |
| `irq_wfi_timer.s` | Software interrupt, priority threshold, vectored mode, `wfi` with interrupts off, 64-bit timer, timer interrupt from User mode |
| `mpu_isolation.s` | User isolation, region priority, Kernel enforcement, lock, fault logging |
| `alu_dsp_edges.s` | All 144 pairs of 12 corner operands through every I, B, M and Zfx operation |
| `constant_time.s` | 24 operations take the same number of cycles for all 144 operand pairs |
| `slow_load_use.s` | A value loaded from slow memory, used at once by every multi-cycle unit |
| `fencei_smc.s` | Self-modifying code in cached memory with `fence.i` |
| `soc_isa_diag.s` | Self-check of the whole SoC |
| Manuscript demos | `hello_uart`, `dsp_fir_demo`, `rtos_preempt_demo`, `boot_rom_xip` |
| `bootrom_flash_boot` | The real boot ROM boots an image from flash |
| `manuscript fuzz --seed N` | Constrained-random programs |
| storms | Random programs under interrupts, debug halts and bus wait states |

Variants: `--mul-fast` (2-cycle multiplier), `--axi` (external memory over AXI4-Lite with random
delays and a protocol checker), `--sdram` (the SDRAM controller and a memory model, with programs
running from SDRAM), `--fpu` (random floating-point programs). `make regress_variants` runs all four.

### Outside the golden model

Some things the golden model cannot check, because it has a flat memory and no pins:

| Test | What it checks |
| :--- | :--- |
| `make sim_periph` | Each peripheral's registers and pins, and both bus bridges |
| `make sim_sdram` | The SDRAM controller at 12.5, 25 and 50 MHz against [sdram_model.sv](../tb/sdram_model.sv), which checks the command order and the timing values from the Winbond W9825G6KH-6 data sheet, with the memory's clock pin 0, 3 and 8 ns late |
| `make sim_hil` | Two SoCs with slightly different clocks talking over the HIL-Link |
| `tests/test_debug_link.py` | The real loader and debugger on the virtual board; bus errors and dead addresses, by load, store and fetch: the right trap each time, and never a hang |
| `tests/test_secure_boot.py` | Signed, unsigned and forged images on the virtual board; the LMS code against the RFC 8554 test vector |

## 4. Formal verification

`make formal` runs each deck as a bounded check and as an unbounded proof (k-induction).

| Deck | What it proves |
| :--- | :--- |
| `nucleus_decoder` | `0x00000000` and `0xFFFFFFFF` are illegal; `r0` is never written; an illegal instruction enables no write; a locked MPU region cannot change; the lowest matching region decides |
| `nucleus_clic` | No interrupt is requested with `PSW.IE = 0` or for a line that is not enabled and pending; its priority is above the threshold, and no other active line has a higher one |
| `nucleus_interconnect` | CPU data and DMA are never granted together; an atomic operation shuts DMA out; a cancelled access reaches no target; at most one peripheral is selected, and only one that exists; every access is answered within the timeout; no answer goes to a master that did not ask |

The interconnect proof uses a short timeout so that the solver can see one expire. The logic does
not depend on the value.

## 5. Findings log

Every defect below was found by the flows in this document and fixed. F-01 to F-20 were fixed in
v2.0, the rest in v3.0.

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
| F-21 | Interconnect | A jump to an expansion bus that does not answer, or a second access to it after a timeout, waited forever | **The CPU hung** until reset | Every access is bounded; the bridges recover from a transfer that never ends | `make formal` (bounded response), `test_debug_link.py` |
| F-22 | Core | A value loaded from slow memory and used by the very next `mul`, `div` or `macc` was copied before it arrived | **Wrong results, silently.** TCM loads were not affected | Multi-cycle units wait for the load | `slow_load_use`, storms |
| F-23 | Core / debug | Halting and resuming at the wrong moment could corrupt a result | Debugging changed what a program did | New halt logic shared with interrupts | storms with debug halts |
| F-24 | Core | An interrupt during a divide waited for it to finish | 57 cycles of latency; clause C-02 allows much less | The operation is abandoned and run again: 3 cycles | storms with interrupts |
| F-25 | Boot ROM / security | The CRC was checked in flash, then the image was read from flash again to copy it | An image that changed in between would have run unchecked | Copy first, check the copy | `test_secure_boot.py`, `test_bootrom_and_firmware.py` |
| F-26 | Boot ROM / security | An image as large as the TCM overwrote the ROM's stack before it was checked | A rejected image could have taken control | The return address stays in a register | boot ROM tests |
| F-27 | FPU | A result used by the next FP instruction was read from the register file too early | Wrong results | Forwarding | `--fpu` |
| F-28 | FPU | `fsqrt` exponent, products of subnormals, `x - x` in the default mode, `fclass(+inf)`, all rounding modes but one, overflow and NaN flags | 12 of 22 test groups failed | Corrected against exact arithmetic | `--fpu` |
| F-29 | Formal | The interrupt priority property was described but never asserted | A proof was claimed that did not exist | Asserted and proved | `make formal` |
| F-30 | FPGA | nextpnr gives a wire next to the chip's global-reset cell to two nets, depending on the seed | Some seeds could not be routed | Two flip-flops without a reset are placed there | board builds |
| F-31 | Documentation | The register reference had wrong names, reset values and trap values | Misleading for programmers | Generated from the ISA specification | `test_manuscript_contract_sync.py` |
| F-32 | SDRAM controller | It accepted a request while still busy with the one before, and then forgot it | The CPU waited until the bus timeout | Accept only when idle | `make sim_sdram`, `--sdram` |
| F-33 | SDRAM controller | Read data was sampled a cycle late for the clock the board gives the memory | **Every read was wrong**: 745 of 745 in the bench | Sampled on the falling clock edge | `make sim_sdram`, `--sdram` |
| F-34 | Board / SDRAM | The memory's two byte-mask pins were not connected | Byte and halfword stores would have damaged their neighbours | Connected to L8 and L7 | `test_rtl_structural_hygiene.py`, pin review (§6) |
| F-35 | SDRAM controller | The power-up delay was 192 µs instead of 200 µs at 12.5 MHz | Below the data sheet's minimum | Calculated exactly | `make sim_sdram` |
| F-36 | Board / SDRAM | The memory's clock left the chip through ordinary logic, which the chip's clock divider cannot reach | With `SDRAM=1` the open-source flow never finished: the router repeated itself forever, with every seed | An output DDR cell (`ODDR`) drives the pin; the build script notices a stuck router | board build with `SDRAM=1` |
| F-37 | Tools | The serial loader lost console text that arrived together with the debugger's last reply | The first characters of the output were missing | All bytes are kept | `test_debug_link.py` |

## 6. Board pin provenance (Tang Primer 25K Dock)

Every location in `fpga/tang_primer_25k/tang_primer_25k.cst` comes from two public sources:
Sipeed's own constraint files ([TangPrimer-25K-example](https://github.com/sipeed/TangPrimer-25K-example):
`UART/simple_uart`, `litex`, `pmod_led`) and the LiteX board definition
([litex-boards](https://github.com/litex-hub/litex-boards): `sipeed_tang_primer_25k.py`,
`extensions/sipeed.py`). Clock E2, reset button H11, UART B3/C3, LEDs E8/D7, flash
E6/E7/D6/E5/D5/E4 and PMOD J4/J5/J6 agree between the two. The SDRAM pins on J3 come from the LiteX
file, whose module definition also gives the two byte-mask pins.

The ULX3S pins come from the board's own constraint file
([ulx3s_v20.lpf](https://github.com/emard/ulx3s)).

## 7. What is not verified

* **Physical boards.** No bitstream of any revision has run on a board as far as this report
  knows. Pins, clocks, reset, the flash and SDRAM modules, and the USB bridge are checked only
  against documentation. Bring-up steps are in
  [FPGA_BRINGUP_AND_HIL_GUIDE.md](FPGA_BRINGUP_AND_HIL_GUIDE.md).
* **The Gowin IDE flow.** `build_gowin.tcl` lists the right files but was not run, because the vendor tool is not
  installed here.
* **The FPU on an FPGA.** `ENABLE_FPU=1` is checked in simulation only. Its size and speed were not
  measured.
* **Bus errors in lockstep.** The golden model has a flat memory. They are covered by the proof and
  by a virtual-board test instead.
* **SDRAM on hardware.** The memory model was written for this project from data sheet values. It is not the
  vendor's, and delays on the real board are an assumption (0 to 8 ns).
* **Security by outsiders.** No independent review. See the limits in [SECURITY.md](SECURITY.md).
* **Coverage numbers.** Neither code coverage nor functional coverage is measured.

Open points for the Manuscript specification: the wording of `bfexts` for fields that run past bit
31 (F-12), and the floating-point semantics of the golden model (§2).
