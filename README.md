<div align="center">

# Nucleus

**An open-source 32-bit CPU and system-on-chip with its own instruction set, [Manuscript-32](https://github.com/utkarsh-manoj-pandey/manuscript). Every instruction it executes is checked against that instruction set's reference model.**

[![Verification CI](https://github.com/utkarsh-manoj-pandey/nucleus/actions/workflows/ci.yml/badge.svg)](https://github.com/utkarsh-manoj-pandey/nucleus/actions/workflows/ci.yml)
[![ISA](https://img.shields.io/badge/ISA-Manuscript--32_v1.0.1-0A66C2.svg)](https://github.com/utkarsh-manoj-pandey/manuscript)
[![License](https://img.shields.io/badge/License-Apache--2.0_WITH_SHL--2.1-0066CC.svg)](./LICENSE)
[![Boards](https://img.shields.io/badge/Boards-Tang_Primer_25K_|_ULX3S_|_virtual-10B981.svg)](./docs/FPGA_BRINGUP_AND_HIL_GUIDE.md)

[Try it](#try-it-without-a-board) · [What is inside](#what-is-inside) · [How it is checked](#how-it-is-checked) · [On a board](#on-an-fpga-board) · [Limits](#what-is-not-done) · [Documents](#documents)

</div>

---

Nucleus is a complete microcontroller: a 5-stage CPU, memory protection, interrupts, on-chip RAM,
eleven peripherals including flash and SDRAM controllers, a boot ROM with secure boot, and a
debugger. It is not a RISC-V or ARM design. It runs **Manuscript-32 (MS32)**, an instruction set made for it, with 146 instructions
and 58 control registers.

You can run it on your PC today, with the open-source tools below and no hardware.

| Repository | What it is |
| :--- | :--- |
| [Manuscript](https://github.com/utkarsh-manoj-pandey/manuscript) | The instruction set: specification, assembler, linker, reference simulator |
| **Nucleus** (this one) | The hardware, its boot ROM, drivers, tools and tests |
| [Plasma](https://github.com/utkarsh-manoj-pandey/plasma) | A real-time operating system for Nucleus (in progress) |

## Try it without a board

You need the [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build/releases) on your `PATH`
and Python 3.10 or newer.

```bash
git clone https://github.com/utkarsh-manoj-pandey/manuscript
git clone https://github.com/utkarsh-manoj-pandey/nucleus && cd nucleus

make vboard                                   # the whole chip, simulated, behind a serial port
```

In a second terminal, use the same tools you would use with a real board:

```bash
make load  PORT=build/vboard/uart PROG=sw/examples/hello_serial.s     # run a program
make debug PORT=build/vboard/uart                                     # halt, step, breakpoints, memory
```

```text
[load] MS32X v1: load=0x10000000 entry=0x10000000 size=526 B crc=0xC71A60D1
[NUCLEUS] MS32 v1.0.1 SoC Stage-0 Boot ROM v3.0 Board=0x56
[NUCLEUS] SERIAL BOOT ready: [load] OK C71A60D1  (550 bytes, 2.3 KiB/s) - running
Hello from Nucleus - a 32-bit SoC running the Manuscript-32 ISA
```

`make help` lists everything else.

## What is inside

```text
+------------------------------ nucleus_soc_top -------------------------------+
|  ms32_core: 5-stage CPU                     ms32_mpu    8 regions, lockable  |
|    decoder generated from the ISA spec      ms32_clic   32 interrupts, timer |
|    DSP unit, divider, optional FPU          triggers    4 break/watchpoints  |
|                                             debug link  on the UART pins     |
+------------------------------------------------------------------------------+
|  bus: CPU fetch, CPU data, DMA. Every access is answered or times out        |
+------------------------------------------------------------------------------+
|  boot ROM  TCM        flash 8 MB    peripherals          expansion bus       |
|  16 KB     32-96 KB   SDRAM 32 MB   UART GPIO SPI I2C    Wishbone B4 or      |
|            1 cycle    4 KB I-cache  DMA PWM WDT CRC HIL  AXI4-Lite           |
+------------------------------------------------------------------------------+
```

| Part | What it does |
| :--- | :--- |
| **CPU** | In-order, 5 stages. Integer, multiply and divide, atomics, bit manipulation, and a DSP extension with saturating, Q-format and packed 16-bit arithmetic and a 64-bit accumulator. Optional single-precision FPU |
| **Memory protection** | 8 regions that can be locked until reset. Once the kernel switches it on, User programs reach only what they are given. A trap never runs on a stack that a User program controls |
| **Interrupts** | 32 lines with priorities and a 64-bit timer. An interrupt during a 34-cycle divide starts its handler after 3 cycles |
| **Constant time** | Integer and DSP instructions take the same time for every operand value, so timing does not reveal data |
| **Secure boot** | Optional. The boot ROM runs only programs signed with your key. The signature scheme (LMS, RFC 8554) is hash-based, so known quantum attacks do not break it. [Guide](./docs/SECURITY.md) |
| **Boot** | From flash with a recovery image, or over the USB serial port |
| **Debugger** | Breakpoints, watchpoints, stepping, memory and registers over the console's own serial port. No probe needed, and it can be locked. [Guide](./docs/VIRTUAL_BOARD_AND_DEBUGGING.md) |
| **Peripherals** | UART, GPIO, SPI, I²C, DMA, watchdog, PWM timer, CRC-32, a link between two boards, system control, SDRAM controller |
| **Your own hardware** | A Wishbone B4 or AXI4-Lite port |

## How it is checked

Results of 2026-12-23. The [verification report](./docs/VERIFICATION_AND_SIGNOFF.md#1-results) has the exact commands.

| Method | What it shows | Result |
| :--- | :--- | :--- |
| **Lockstep** (`make regress`, `make regress_variants`) | After every single instruction, the hardware and the reference model agree on the result, memory access and trap. Directed tests, demos and random programs, also while interrupts, debugger halts and bus delays are thrown in at random moments | 324 programs in 5 configurations, 0 differences |
| **Proofs** (`make formal`) | Properties that hold for every possible input: locked memory regions stay locked, masked interrupts are never taken, every bus access gets an answer | 6 of 6 |
| **Virtual board** (`tests/test_debug_link.py`, `test_secure_boot.py`) | The real loader, debugger and secure boot against the whole chip, including 16 kinds of forged image | 18 of 18 tests |
| **Benches** (`make sim_periph`, `sim_sdram`, `sim_hil`) | Peripherals, SDRAM timing, two chips talking to each other | pass |
| **FPGA builds** (`make oss_gowin`, `make ulx3s`) | It fits, routes and meets timing at 25 MHz | 26.0 and 28.6 MHz reached |

This work found and fixed **37 defects** in the design, its tools and its documents. All are listed, with cause, fix and test, in the
[verification report](./docs/VERIFICATION_AND_SIGNOFF.md#5-findings-log).

## On an FPGA board

| Board | FPGA | Clock | LUT4 used | Block RAM used | Build |
| :--- | :--- | ---: | ---: | ---: | :--- |
| **Sipeed Tang Primer 25K** with Dock | Gowin GW5A-25 | 25 MHz | 75% | 77% | `make oss_gowin` |
| **Radiona ULX3S** 85F | Lattice ECP5 | 25 MHz | 21% | 28% | `make ulx3s` |
| Any other | | | about 17 000 | 27 or more, 18 Kbit each | [Wrappers for Wishbone and AXI4-Lite](./docs/FPGA_BRINGUP_AND_HIL_GUIDE.md#9-another-fpga-board) |

Both bitstreams are built with open-source tools only and meet timing.

```bash
make flash                                                    # build, then load over USB
make load PORT=/dev/ttyUSB1 PROG=sw/examples/hello_serial.s   # the same command as above
```

The [FPGA guide](./docs/FPGA_BRINGUP_AND_HIL_GUIDE.md) has the pin map, booting from flash, SDRAM, what to check
when something does not work, and how to move Nucleus to another board.

## What is not done

* **No physical board has run this yet.** Everything above comes from simulation, proofs and
  bitstreams that meet timing.
* Security has not been reviewed by anyone outside the project.
* The FPU is checked in simulation only. It is off by default and its size on an FPGA is not known.
* There is no C compiler for MS32. Programs are written in assembly; the C drivers in `sw/drivers` are
  checked for syntax only.
* 50 MHz on the Tang Primer 25K is a goal, not a result.

Next steps are in [PROGRESS.md](./PROGRESS.md#4-remaining-work-and-roadmap).

## Memory map

| Address | Size | What | IRQ |
| :--- | :--- | :--- | :---: |
| `0x0000_0000` | 16 KB | Boot ROM, reset address | |
| `0x1000_0000` | 32 to 96 KB | TCM: code and data, 1 cycle | |
| `0x2000_0000` | 32 MB | SDRAM, or expansion bus | |
| `0x3000_0000` | 8 MB | SPI flash. Boot images at `+0x200000` and `+0x300000` | |
| `0xE000_0000` | 256 MB | Expansion bus | 10–31 |
| `0xF000_0000` | 4 KB each | UART0 | 2 |
| `0xF000_1000` | | GPIO | 3 |
| `0xF000_2000` | | SPI0, flash controller | 4 |
| `0xF000_3000` | | I²C0 | 5 |
| `0xF000_4000` | | DMA0 | 6 |
| `0xF000_5000` | | Watchdog | 8 |
| `0xF000_6000` | | Timer, PWM | 9 |
| `0xF000_7000` | | CRC-32, pseudo-random numbers | |
| `0xF000_8000` | | HIL-Link, board to board | 7 |
| `0xF000_F000` | | System control | |

The timer (IRQ 0) and the software interrupt (IRQ 1) are in the CPU's control registers.

## Build options

Parameters of [nucleus_soc_top](./rtl/soc/nucleus_soc_top.sv):

| Parameter | Default | Meaning |
| :--- | :--- | :--- |
| `CLK_FREQ_HZ` | 50 000 000 (both boards: 25 000 000) | Clock frequency. The boot ROM derives the baud rate from it |
| `TCM_KB` | 96 (Tang Primer 25K: 64) | On-chip RAM, a multiple of 32 |
| `ENABLE_ICACHE` | 1 | 4 KB instruction cache for flash, SDRAM and the expansion bus |
| `ENABLE_DEBUG` | 1 | Debug link on the UART pins |
| `ENABLE_FPU` | 0 | Single-precision floating point (`F` extension) |
| `ENABLE_SDRAM` | 0 | SDRAM controller at `0x2000_0000` |
| `MUL_FAST` | 0 (ULX3S: 1) | 2-cycle multiplier for tools that use hard multipliers; otherwise 5 cycles and much smaller |
| `EXT_BUS_AXI4LITE` | 0 | Expansion bus: 0 = Wishbone B4, 1 = AXI4-Lite |
| `BOOT_HEX_FILE` | none | Boot ROM image, for example one with your secure-boot key |

## Folders

```text
rtl/      the hardware: core, mem, bus, periph, debug, soc; include/ is generated from Manuscript
fpga/     tang_primer_25k, ulx3s, and wrappers for Wishbone and AXI4-Lite
sw/       boot ROM, drivers, examples, directed instruction tests
sim/      the virtual board
tb/       test benches           formal/   proofs           tests/    Python tests
scripts/  loader, debugger, signing tool, regression runner, FPGA and ISA helpers
docs/     the documents below
```

## Documents

| Document | Read it to |
| :--- | :--- |
| [Virtual board and debugger](./docs/VIRTUAL_BOARD_AND_DEBUGGING.md) | run and debug programs on your PC |
| [FPGA guide](./docs/FPGA_BRINGUP_AND_HIL_GUIDE.md) | build a bitstream, connect a board, move to another one |
| [Register reference](./docs/REGISTER_REFERENCE.md) | write programs: every address, register and exception |
| [Architecture](./docs/ARCHITECTURE_TRM.md) | understand or change the hardware |
| [Security guide](./docs/SECURITY.md) | switch on secure boot, and know what it does not cover |
| [Verification report](./docs/VERIFICATION_AND_SIGNOFF.md) | see what was tested, found and left open |
| [Progress](./PROGRESS.md) | follow the history and the roadmap |

## License and author

Hardware: Apache-2.0 WITH SHL-2.1 (Solderpad). Software and scripts: Apache-2.0. See
[LICENSE](./LICENSE) and [NOTICE](./NOTICE).

Nucleus, Manuscript and Plasma are an independent project by
[**Utkarsh Manoj Pandey**](https://github.com/utkarsh-manoj-pandey), who is 23 years old and designed the
instruction set, the processor and the operating system as one stack.
