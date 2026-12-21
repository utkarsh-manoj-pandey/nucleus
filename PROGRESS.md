# Nucleus — Progress, History & Roadmap

**Current revision:** `v2.0` · **Updated:** 2026-12-21 · **ISA:** Manuscript-32 `v1.0.1`
**Stack:** [Manuscript](https://github.com/utkarsh-manoj-pandey/manuscript) (ISA + golden model) → **Nucleus** (SoC) → [Plasma](https://github.com/utkarsh-manoj-pandey/plasma) (RTOS)

---

## 1. Status at a glance

| Work package | Status | Evidence |
| :--- | :--- | :--- |
| ISA contract: Nucleus generated from and synced to MS32 v1.0.1 | ✅ Done | `make sync`; contract tests in `tests/test_manuscript_contract_sync.py` |
| CPU core, `MS32IMAB_Zfx`, all v1.0.1 clarifications C-01…C-17 | ✅ Verified in simulation | Lockstep co-simulation, directed tests per clause ([verification](docs/VERIFICATION_AND_SIGNOFF.md)) |
| SoC: memories, interconnect, 11 peripherals | ✅ Verified in simulation | Lockstep (CPU-visible behaviour), `make sim_periph` |
| Formal proofs | ✅ 4/4 pass | `make formal` |
| Boot ROM v2.0 (flash + serial boot) | ✅ Verified | Golden-ISS tests (6) + real ROM booting on the RTL in lockstep |
| Open-source FPGA flow for Tang Primer 25K | ✅ Bitstream builds and meets timing at a 12.5 MHz SoC clock (16.7 MHz achieved) | `make oss_gowin` |
| Physical bring-up on Tang Primer 25K | ⏳ Next | Needs a board on the bench: `make flash`, `make load` |
| `F` extension in lockstep | ⏳ Planned | Golden FP model must first be shown bit-exact |
| Plasma RTOS port | ⏳ Planned | Builds on the verified trap/MPU/timer behaviour |

## 2. Release history

### v2.0 — 2026-12-21: "verified, and fits the board"

v1.1 had all the RTL written, but the core had **never been simulated** and no bitstream had
ever been built (see the honest coverage boundary of v1.1 below). v2.0 closes that gap.

**Verification infrastructure (new)**
- `scripts/lockstep_cosim.py`: lockstep co-simulation of the RTL against the Manuscript golden
  ISS on every retired instruction, with interrupt injection and timing-dependent value
  adoption (the method used by Ibex/CVA6 with Spike).
- `scripts/run_regression.py`: parallel regression (directed tests, Manuscript demos, the real
  boot ROM booting from flash, constrained-random programs); also verifies the `MUL_FAST=1`
  multiplier.
- Directed tests in `sw/tests/isa/`: traps/CSR rules/privilege, interrupts/WFI/timer, MPU
  isolation, arithmetic corner cases.
- Formal decks repaired and passing (they could not run before).
- CI now runs lint, the peripheral bench, the lockstep regression with 100 random programs,
  formal proofs, and the full FPGA build.

**Defects found and fixed: 20** (full table in
[VERIFICATION_AND_SIGNOFF.md](docs/VERIFICATION_AND_SIGNOFF.md#5-findings-log)). Highlights:
- **Security:** illegal and privileged instructions executed in User mode were silently
  ignored instead of trapping (F-02).
- **Security:** the hardware stack swap stored the wrong stack pointer on every
  User↔Kernel transition (F-03).
- **Board:** the reset button was wired with inverted polarity: on real hardware the SoC would
  have stayed in reset forever (F-10). Flash pins and several others were wrong (F-11).
- Atomics, DSP accumulator forwarding, CSR read addressing, `halt`, and the MS32 v1.0.1
  rules C-03, C-13 and C-17 (F-01, F-04…F-09).
- One ambiguity in the MS32 spec text (`bfexts` past bit 31) and one bug in Manuscript's
  random program generator (F-12, F-17).

**Fitting the Tang Primer 25K (new)**
- The design did not fit: 72 of 56 block RAMs and about 6 000 LUTs of soft multipliers.
- Open-source bitstream builds and **meets timing** (12.5 MHz SoC clock, 16.7 MHz achieved).
- Banked single-port TCM (half the block RAM), compact iterative multiplier (`MUL_FAST=0`),
  shared ALU datapath, MPU with a single evaluator and fetch-page cache, LUT4-only mapping
  with Booth multipliers: **16 121 logic cells (70%) and 40/56 block RAMs** at 64 KB TCM.
- Open-source flow rebuilt around yosys-slang (the old flow could not parse the RTL), with
  hard failure on any synthesis, placement, routing or timing problem.

**Board support (new)**
- Every pin re-derived from Sipeed's examples and the LiteX board files; active-low buttons,
  power-on reset stretcher, READY/DONE LEDs, on-module flash on its real MSPI pins, PMOD
  J4/J5 HIL-Link with a pin-for-pin cable map, J6 for I²C/GPIO/PWM/board ID.

**Software (new)**
- Boot ROM v2.0: UART serial boot (bounds checked before any write, CRC-32 verified,
  `OK`/`ERR` replies), TCM size read from hardware, serial-boot fallback instead of `halt`.
- `scripts/nucleus_load.py` (`make load`): run any `.s` program on the board over USB.
- `sw/examples/hello_serial.s`: first program for the board.

**Manuscript changes made alongside** (in the Manuscript repo): generated decoder assertions
are now immediate assertions (they work with open-source formal tools); the random program
generator no longer produces non-terminating programs; the generated linker script matches
the 64 KB TCM default. Manuscript's 340 tests pass.

### v1.1 — 2026-12-13: first public release
All RTL modules, peripherals, boot ROM v1.1, C99 HAL, documentation, and CI with Verilator
lint and the peripheral bench. Honest coverage boundary at the time: the core had not been
simulated, formal had not run, and no bitstream had been built. Fixes in that release
included the WDT self-reset glitch in `periph_sysctrl`, boot ROM CRC-32 support, and the
Verilator `UNOPTFLAT` loop.

## 3. Work breakdown

| WBS | Package | Status |
| :--- | :--- | :--- |
| 1 | Licensing, governance, CI, release scripts | ✅ |
| 2 | Manuscript ↔ Nucleus contract sync | ✅ v1.0.1 |
| 3 | CPU core | ✅ lockstep-verified |
| 4 | Memories, interconnect, bridges | ✅ banked TCM, bank-conflict arbitration |
| 5 | Peripherals (11) | ✅ bench + CPU-visible lockstep |
| 6 | FPGA wrappers and Tang Primer 25K flows | ✅ open flow builds; Gowin IDE script updated |
| 7 | Boot ROM, BSP, HAL | ✅ v2.0 with serial boot |
| 8 | Formal, simulation benches, documentation | ✅ |
| 9 | Physical two-board bring-up + Plasma RTOS | ⏳ next |

## 4. FPGA results (open-source flow, `TCM_KB=64`)

| Metric | Value |
| :--- | :--- |
| Logic (LUT4 + ALU) | 16 121 / 23 040 (70%) |
| Flip-flops | 5 196 / 23 040 |
| Block RAM | 40 / 56 |
| LUT4 after packing / ALU / FF | 16 674 (72%) / 2 704 / 5 610 |
| Placement and routing | `--placer-heap-beta 0.6 --router router2 --router2-alt-weights`; seeds 2 and 3 route with zero conflicts |
| Timing | SoC clock 12.5 MHz (50 MHz ÷ 4, hard `CLKDIV`): **16.69 MHz achieved, PASS**, no hold violations |

## 5. Remaining work & roadmap

1. **50 MHz timing closure in the open flow**: pipeline the core's control chain (interrupt
   → WB redirect → MPU → bus arbitration → stall → fetch request), which today limits the
   open-source build to ~16.7 MHz.
2. **Hardware bring-up** on two Tang Primer 25K Docks: serial boot, flash boot, HIL-Link
   ping-pong, PWM/I²C/GPIO on PMOD J6.
3. **Hard DSP multipliers** in the open flow (nextpnr already knows the GW5A `MULTALU27X18`
   sites) to restore 2-cycle multiplies at lower LUT cost.
4. **F extension** in lockstep once the golden FP model is bit-exact; FPU variant for larger
   FPGAs.
5. **Debug transport** (UART debug bridge or JTAG DTM) driving the existing halt/resume and
   trigger logic, with `manuscript gdbserver` on the host.
6. **Plasma RTOS** port on the verified trap, MPU and timer behaviour.
7. Authenticated boot (a hash in hardware plus a signature check in the ROM) on top of the
   existing CRC and bounds checks.
