<div align="center">

# Nucleus

**An open-source 32-bit CPU System-on-Chip built on its own instruction set, [Manuscript-32](https://github.com/utkarsh-manoj-pandey/manuscript), verified instruction-by-instruction against that ISA's golden model, and built for the Sipeed Tang Primer 25K.**

[![Verification CI](https://github.com/utkarsh-manoj-pandey/nucleus/actions/workflows/ci.yml/badge.svg)](https://github.com/utkarsh-manoj-pandey/nucleus/actions/workflows/ci.yml)
[![ISA](https://img.shields.io/badge/ISA-Manuscript--32_v1.0.1-0A66C2.svg)](https://github.com/utkarsh-manoj-pandey/manuscript)
[![License](https://img.shields.io/badge/License-Apache--2.0_WITH_SHL--2.1-0066CC.svg)](./LICENSE)
[![Board](https://img.shields.io/badge/Board-Tang_Primer_25K_(GW5A--25)-10B981.svg)](./docs/FPGA_BRINGUP_AND_HIL_GUIDE.md)

[Quick start](#quick-start) · [What's inside](#whats-inside) · [How it is verified](#how-it-is-verified) · [Memory map](#memory-map) · [Run it on the board](#run-it-on-the-board) · [Docs](#documentation)

</div>

---

Nucleus is a complete microcontroller-class SoC written in synthesizable SystemVerilog:
a 5-stage pipelined CPU, memory protection, interrupts, debug triggers, boot ROM, on-chip
RAM, and eleven peripherals. Its CPU does not implement RISC-V or ARM. It implements
**Manuscript-32 (MS32)**, an instruction set designed alongside it, with 146 instructions,
58 control registers, a DSP extension and a privileged architecture for real-time
operating systems.

Three repositories form one stack:

| Repository | Role |
| :--- | :--- |
| [Manuscript](https://github.com/utkarsh-manoj-pandey/manuscript) | The ISA: machine-readable specification (`spec/ms32_isa.json`), assembler, linker, golden instruction-set simulator, random program generator, and generators for Nucleus's decoder, assertions and C headers |
| **Nucleus** (this repo) | The hardware: CPU core, SoC, peripherals, boot ROM, drivers, FPGA flows and the verification that ties it to Manuscript |
| [Plasma](https://github.com/utkarsh-manoj-pandey/plasma) | The real-time OS that targets Nucleus (in progress) |

## Quick start

```bash
git clone https://github.com/utkarsh-manoj-pandey/manuscript
git clone https://github.com/utkarsh-manoj-pandey/nucleus && cd nucleus
# put the OSS CAD Suite (github.com/YosysHQ/oss-cad-suite-build) bin/ on your PATH, then:
make regress       # simulate the SoC and check every instruction against the golden model
make formal        # formal proofs
make oss_gowin     # build the Tang Primer 25K bitstream with open-source tools (~15 min)
make flash         # program the board over USB
make load PORT=/dev/ttyUSB1 PROG=sw/examples/hello_serial.s   # run a program over the UART
```

No board? `make regress` runs the whole SoC in Verilator; `make fuzz SEEDS=500` throws 500
random programs at it.

## What's inside

```text
+----------------------------------------------------------------------------------+
|                               nucleus_soc_top                                    |
|  +-----------------------------------------+   +------------------------------+  |
|  | ms32_core: IF -> ID -> EX -> MEM -> WB   |   | ms32_mpu    8 regions, LOCK  |  |
|  |  decoder generated from the ISA spec     |   | ms32_clic   32 IRQs, 64-bit  |  |
|  |  ALU + bit-manipulation (shared datapath)|   |             timer, WFI       |  |
|  |  multiplier + DSP unit, 64-bit acc       |   | ms32_triggers 4 watchpoints  |  |
|  |  constant-time 32-cycle divider          |   +------------------------------+  |
|  |  optional IEEE-754 FPU                   |                                     |
|  +-------------------+---------------------+                                      |
|                      | instruction + data ports                                   |
|  +-------------------v-------------------------------------------------------+   |
|  | interconnect: CPU fetch, CPU data, DMA; bus-timeout watchdog                |   |
|  +---+------------+-------------+-------------+-------------------------+----+   |
|      |            |             |             |                         |        |
|   Boot ROM   Banked TCM     SDR SDRAM    SPI flash (XIP)       Peripherals:      |
|   16 KB      64/96 KB       optional     8 MB                  UART, GPIO, SPI,  |
|                                                                I2C, DMA, WDT,    |
|  Wishbone B4 or AXI4-Lite expansion port for your own IP       PWM timer, CRC,   |
|                                                                HIL-Link, SYSCTRL |
+----------------------------------------------------------------------------------+
```

**CPU (`ms32_core`).** In-order 5-stage pipeline with full forwarding, a one-cycle
load-use interlock and precise traps. Supported profile is `MS32IMAB_Zfx`: integer,
multiply/divide, atomics (LR/SC and AMOs), bit manipulation and the Zfx DSP extension
(saturating and Q-format arithmetic, packed 16-bit SIMD, a 64-bit multiply-accumulator).
The optional `F` extension adds an IEEE-754 single-precision FPU (`ENABLE_FPU=1`).

**Built for safety and determinism.**
* Kernel/User privilege with **hardware stack switching** (`AUTO_SP_SWAP`): a trap from
  User mode never runs on the user's stack.
* **8-region memory protection unit** with lowest-index priority and irreversible `LOCK`
  bits, enforceable in User and Kernel mode.
* **Every instruction has a fixed latency** that does not depend on its operands (the
  divider always takes 32 cycles), so timing does not leak data.
* LR/SC reservations are cleared on every trap and `ERET`, so one task can never
  complete another task's atomic sequence.
* A **bus-timeout watchdog**, a windowed key-protected **hardware watchdog**, and a boot
  ROM that **verifies a CRC-32 and the memory bounds of every image** before running it.

**Boot ROM v2.0.** Boots from SPI flash (primary image, then a recovery image) or,
if you hold S2 or a host is talking, **over the UART**: no flash programming needed to
try a program.

**Peripherals.** UART with FIFOs, 32-bit GPIO with edge interrupts, SPI master with
memory-mapped flash (XIP), I²C master, DMA engine (coherent with the CPU's atomics), windowed
watchdog, 4-channel PWM timer, CRC-32 accelerator with a PRNG, a board-to-board link
(HIL-Link) for connecting two boards, and system control (board ID, reset cause, uptime).

## How it is verified

| Method | What it proves | Result |
| :--- | :--- | :--- |
| **Lockstep co-simulation** | Every retired instruction (PC, result, memory access, trap) matches the Manuscript golden simulator, with interrupts injected at the exact cycle the hardware took them | Directed tests + demos + boot ROM + 60 random programs: **70/70**; 200 further random programs: **200/200** |
| **Directed ISA tests** | Every trap cause, CSR rule, privilege check, MPU rule, interrupt path and v1.0.1 clarification (C-01…C-17); 144 corner-value operand pairs through every arithmetic instruction | pass |
| **Formal proofs (SymbiYosys)** | Decoder invariants, MPU lock and priority, interrupt masking, bus arbitration mutual exclusion; unbounded k-induction proofs | 4/4 pass |
| **Lint** | Verilator `-Wall` on the whole SoC | 0 warnings |
| **FPGA implementation** | Full open-source bitstream for the GW5A-25: synthesis, place & route, timing | **Builds; 16.7 MHz achieved for a 12.5 MHz SoC clock** (72% LUT, 40/56 BRAM) |

Bringing this verification up found and fixed **20 defects**, among them a security hole
that let User code execute privileged instructions, a broken hardware stack swap, and a
board reset wired with the wrong polarity. Each is listed with its fix and its test in
[docs/VERIFICATION_AND_SIGNOFF.md](./docs/VERIFICATION_AND_SIGNOFF.md#5-findings-log).

## Memory map

| Address | Size | Region | IRQ |
| :--- | :--- | :--- | :---: |
| `0x0000_0000` | 16 KB | Boot ROM (reset vector) | |
| `0x1000_0000` | 64 KB (96 KB option) | TCM: instructions and data, 1-cycle | |
| `0x2000_0000` | up to 32 MB | SDR SDRAM (optional controller) or expansion bus | |
| `0x3000_0000` | 8 MB | SPI NOR flash, memory-mapped (images at `+0x200000` / `+0x300000`) | |
| `0xE000_0000` | 256 MB | Expansion bus (Wishbone B4 or AXI4-Lite) | 10–31 |
| `0xF000_0000` | | UART0 (`0xF000_0FFC`: simulation exit) | 2 |
| `0xF000_1000` | | GPIO | 3 |
| `0xF000_2000` | | SPI0 / flash controller | 4 |
| `0xF000_3000` | | I²C0 | 5 |
| `0xF000_4000` | | DMA0 | 6 |
| `0xF000_5000` | | Watchdog | 8 |
| `0xF000_6000` | | Timer / PWM | 9 |
| `0xF000_7000` | | CRC-32 + PRNG | |
| `0xF000_8000` | | HIL-Link (board-to-board) | 7 |
| `0xF000_F000` | | System control | |

The timer (IRQ 0) and software interrupt (IRQ 1) live in CSRs. Every register is in
[docs/REGISTER_REFERENCE.md](./docs/REGISTER_REFERENCE.md).

## Run it on the board

The main target is the **Sipeed Tang Primer 25K with the Dock** (Gowin GW5A-LV25). Every
pin is checked against Sipeed's and LiteX's board definitions.

```bash
make flash                                                   # build + load the bitstream
make load PORT=/dev/ttyUSB1 PROG=sw/examples/hello_serial.s  # press S1 when asked
```
```text
[NUCLEUS] MS32 v1.0.1 SoC Stage-0 Boot ROM v2.0 Board=0x00
[NUCLEUS] SERIAL BOOT ready: send MS32X image
OK C71A60D1
Hello from Nucleus - a 32-bit SoC running the Manuscript-32 ISA
  ISA_ID   = 0x4D530101
```
(That transcript comes from the golden simulator running the real boot ROM and loader
byte stream; it has not yet been captured from a physical board.)

Other FPGAs: use the Wishbone or AXI4-Lite wrapper in [fpga/](./fpga) and see
[porting](./docs/FPGA_BRINGUP_AND_HIL_GUIDE.md#9-porting-to-another-fpga).

## Configuration

| `nucleus_soc_top` parameter | Default | Meaning |
| :--- | :--- | :--- |
| `CLK_FREQ_HZ` | 50 000 000 (board top: 12 500 000) | Clock frequency (the boot ROM derives the UART baud rate from it) |
| `TCM_KB` | 96 (board top: 64) | TCM size, multiple of 32 KB |
| `MUL_FAST` | 0 | 1: 2-cycle multiplier for tools with hard DSP blocks; 0: compact 5-cycle |
| `ENABLE_FPU` | 0 | IEEE-754 single-precision FPU (`F` extension) |
| `ENABLE_SDRAM` | 0 | On-chip SDR SDRAM controller at `0x2000_0000` |
| `EXT_BUS_AXI4LITE` | 0 | Expansion port: 0 = Wishbone B4, 1 = AXI4-Lite |

## Repository layout

```text
rtl/        core/ (CPU), mem/, bus/, periph/, soc/, include/ (generated from Manuscript)
fpga/       tang_primer_25k/ (top, pins, timing, build scripts), generic_wishbone/, generic_axi4lite/
tb/         SoC testbench with retirement trace, peripheral bench, dual-board bench
formal/     SymbiYosys proofs
sw/         bootrom/, bsp/, drivers/ (C99 HAL), include/, examples/, tests/isa/ (directed tests)
scripts/    lockstep_cosim.py, run_regression.py, nucleus_load.py, sync_manuscript.py
docs/       architecture, registers, FPGA bring-up, verification
```

## Documentation

| Document | Contents |
| :--- | :--- |
| [ARCHITECTURE_TRM.md](./docs/ARCHITECTURE_TRM.md) | Pipeline, hazards and forwarding, privilege, MPU, interrupts, interconnect, TCM |
| [REGISTER_REFERENCE.md](./docs/REGISTER_REFERENCE.md) | Every CSR and peripheral register, bit by bit |
| [FPGA_BRINGUP_AND_HIL_GUIDE.md](./docs/FPGA_BRINGUP_AND_HIL_GUIDE.md) | Building, programming, pin map, serial boot, two-board link, porting |
| [VERIFICATION_AND_SIGNOFF.md](./docs/VERIFICATION_AND_SIGNOFF.md) | How Nucleus is verified, results, and the log of every defect found |
| [PROGRESS.md](./PROGRESS.md) | Project history, status and roadmap |

## License

Hardware (RTL, netlists, bitstreams): Apache-2.0 WITH SHL-2.1 (Solderpad Hardware License).
Software and scripts: Apache-2.0. See [LICENSE](./LICENSE) and [NOTICE](./NOTICE).

Nucleus, Manuscript and Plasma are designed and built by **Utkarsh Manoj Pandey**.
