# Nucleus: progress, history and roadmap

**Current revision:** v3.0 · **Updated:** 2026-12-23 · **ISA:** Manuscript-32 v1.0.1
**Stack:** [Manuscript](https://github.com/utkarsh-manoj-pandey/manuscript) (instruction set and reference model) → **Nucleus** (hardware) → [Plasma](https://github.com/utkarsh-manoj-pandey/plasma) (operating system)

## 1. Status

| Part | Status | Evidence |
| :--- | :--- | :--- |
| ISA connection: decoder, CSRs, headers and register tables generated from the Manuscript specification | ✅ Done | `make sync`, `tests/test_manuscript_contract_sync.py` |
| CPU, all MS32 v1.0.1 rules C-01 to C-17 | ✅ Checked in simulation | `make regress` |
| Optional FPU | ✅ Checked in simulation, not yet built for an FPGA | `run_regression.py --fpu` |
| Memories, cache, bus, 11 peripherals | ✅ Checked in simulation and by proofs | `make sim_periph`, `make formal` |
| SDRAM controller | ✅ Checked in simulation against data sheet timing | `make sim_sdram`, `run_regression.py --sdram` |
| Boot ROM v3.0 with secure boot | ✅ Checked in simulation | `tests/test_secure_boot.py` |
| Debugger over the UART | ✅ Checked on the virtual board | `tests/test_debug_link.py` |
| Virtual board | ✅ Done | `make vboard` |
| Tang Primer 25K bitstream, 25 MHz | ✅ Builds and meets timing | `make oss_gowin` |
| ULX3S bitstream, 25 MHz | ✅ Builds and meets timing | `make ulx3s` |
| **Running on a physical board** | ⏳ **Next** | Needs a board on the bench |
| Plasma on Nucleus | ⏳ Planned | |

## 2. Release history

### v3.0 — 2026-12-23: faster, debuggable, and it checks who wrote the program

**New**
- **Twice the clock on the Tang Primer 25K**: 25 MHz instead of 12.5 MHz, with open-source tools.
- **4 KB instruction cache** for programs in flash and SDRAM.
- **Debugger over the console's serial port**: halt, step, breakpoints, watchpoints, memory and registers,
  with a lock for finished products.
- **Secure boot** with hash-based LMS signatures (RFC 8554), a minimum security version, and a
  signing tool.
- **Virtual board**: the complete chip behind a serial port on your PC. The loader and the debugger
  work with it exactly as with hardware.
- **Second board**: Radiona ULX3S (Lattice ECP5).
- Interrupts no longer wait for a divide to finish: 3 cycles instead of 57.
- Every bus access is answered or ends in a trap. This is proved for all cases, not only tested.

**Found and fixed: 17 defects** ([list](docs/VERIFICATION_AND_SIGNOFF.md#5-findings-log), F-21 onward). The serious ones:
- A value loaded from slow memory and used by the very next multiply or divide was wrong, silently (F-22).
- The FPU failed 12 of 22 groups of tests against exact arithmetic (F-28).
- A jump to a dead bus hung the CPU (F-21).
- The boot ROM checked an image in flash and then read it a second time to run it (F-25), and a too
  large image overwrote the ROM's own stack (F-26).
- The SDRAM controller had never been simulated or built. It lost requests and read data late, two of the
  memory's pins were not connected on the Tang Dock, and its clock pin could not be routed (F-32 to F-36).

**New ways of testing**
- *Storms*: random interrupts, debugger halts and bus delays during random programs. The results must not change.
- An exact arithmetic reference for floating point, because the ISA's model uses the PC's own.
- A memory model that checks SDRAM timing, a cycle-count test for constant-time instructions, and
  tests that drive the virtual board with the real tools.

**Documentation**
- New: security guide, virtual board and debugger guide. All others were rewritten.
- The exception and CSR chapters of the register reference are generated from the ISA
  specification, and a test fails when they differ.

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

## 3. FPGA results

Open-source tools, `TCM_KB=64` on the Tang Primer 25K and 96 on the ULX3S.

| | Tang Primer 25K | Tang Primer 25K, `SDRAM=1` | ULX3S 85F |
| :--- | ---: | ---: | ---: |
| LUT4 | 17 274 (75%) | 17 456 (76%) | 17 722 (21%) |
| Flip-flops | 5 959 | 6 150 | 5 533 |
| Block RAM, 18 Kbit | 43 of 56 | 43 of 56 | 59 of 208 |
| Clock needed | 25 MHz | 25 MHz | 25 MHz |
| **Clock reached** | **26.0 MHz** | **26.2 MHz** | **28.6 MHz** |
| v2.0 for comparison | 16.7 MHz reached, 12.5 MHz needed | not built | not built |

## 4. Remaining work and roadmap

In this order:

1. **Bring-up on real boards.** Two Tang Primer 25K Docks: serial boot, flash boot, debugger, SDRAM,
   the board-to-board link, then PWM, I²C and GPIO. Until then, everything is a simulation result.
2. **Plasma** on Nucleus: traps, memory protection and timer are ready for it.
3. **50 MHz on the Tang Primer 25K.** The core's control path is still the limit, and a faster core probably needs
   another pipeline stage.
4. **Hard multipliers in the open-source flow** for the GW5A. This gives 2-cycle multiplies and frees logic.
5. **FPU on an FPGA**: measure its size and speed. It may only fit on the ULX3S.
6. **SDRAM on the ULX3S**, which has the chip on the board.
7. **A C compiler for MS32.** Today programs are written in assembly.
8. **A source of real random numbers.** `RNG_DATA` is a pseudo-random generator and not good for keys.
9. For Manuscript: say in the text that `bfexts` clips its field at bit 31, and define floating-point
   rounding, flags and NaN results exactly in the reference model.
