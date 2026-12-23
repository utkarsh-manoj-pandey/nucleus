# Virtual board and debugger

**Applies to:** Nucleus v3.0 (2026-12-23)

You can run, load and debug programs on Nucleus without owning a board. The virtual board is
the same RTL and the same boot ROM as the FPGA build, simulated by Verilator, with an 8 MB SPI
flash and a serial port. The host tools cannot tell it from hardware.

## 1. Start it

You need the OSS CAD Suite on your `PATH`, Python 3.10 or newer, and the
[Manuscript](https://github.com/utkarsh-manoj-pandey/manuscript) repository next to this one.

```bash
make vboard                      # builds on first use, then runs until Ctrl-C
```

The serial port appears as `build/vboard/uart`. In a second terminal:

```bash
make load PORT=build/vboard/uart PROG=sw/examples/hello_serial.s
```
```text
[load] MS32X v1: load=0x10000000 entry=0x10000000 size=526 B crc=0xC71A60D1
[NUCLEUS] MS32 v1.0.1 SoC Stage-0 Boot ROM v3.0 Board=0x56
[NUCLEUS] SERIAL BOOT ready: [load] OK C71A60D1  (550 bytes, 2.3 KiB/s) - running
Hello from Nucleus - a 32-bit SoC running the Manuscript-32 ISA
```

Options go into `VBOARD_ARGS`, for example `make vboard VBOARD_ARGS="--flash app.ms32x@0x200000"`:

| Option | Effect |
| :--- | :--- |
| `--flash FILE@OFFSET` | Put a file into the SPI flash. `0x200000` is the primary boot slot, `0x300000` the recovery slot |
| `--save-flash FILE` | Write the flash contents to a file on exit |
| `--button` | Hold button S2, so the boot ROM waits for a program on the serial port |
| `--exit-on-halt` | Exit with the program's exit code when it executes `halt`: useful in scripts and CI |
| `--max-cycles N` | Stop after N clock cycles, with exit code 124 |

`VBOARD_ROM=FILE` selects another boot ROM, such as one with a secure-boot key
([SECURITY.md](SECURITY.md)). `kill -USR1 <pid>` presses the reset button.

**What it does not model:** the GPIO pins other than S2, the PWM, I²C and HIL-Link pins, the SDRAM
module, and real time. The simulated chip believes its clock is 1.84 MHz, so that a serial bit
takes 16 cycles. Use it to test programs, not to measure speed in seconds.

## 2. Debug a program

The debugger uses the console's serial port, so one USB cable is enough on a real board too. There
is no probe to buy.

```bash
make debug PORT=build/vboard/uart        # the virtual board
make debug PORT=/dev/ttyUSB1             # a real board
```

| Command | What it does |
| :--- | :--- |
| `halt`, `cont`, `step [n]` | Stop, continue, execute n instructions |
| `reset`, `run` | Reset and stop before the first instruction; reset and run |
| `regs`, `reg NAME [VALUE]`, `csr NAME [VALUE]` | Show or change registers |
| `x ADDR [WORDS]`, `w ADDR VALUE...` | Read or write memory and peripherals |
| `dis [ADDR] [N]` | Disassemble, by default at the PC |
| `b ADDR` | Software breakpoint (code in RAM), any number |
| `hb ADDR`, `watch ADDR [r\|w\|rw]` | Hardware breakpoint (also in ROM and flash) or watchpoint, 4 in total |
| `bl`, `del ID` | List and delete breakpoints |
| `load FILE` | Load a `.s`, `.ms32x` or `.bin` file and set the PC |
| `send TEXT` | Type text on the program's console |
| `detach`, `quit` | Let the program run on, or leave it as it is |

A session with the program from above:

```text
$ python3 scripts/nucleus_dbg.py build/vboard/uart -c "halt; csr isa_id; dis pc 4; hb pc; bl; step 3; reg sp; detach"
halted (halt request) at 0x10000078: andi t1, t1, 0x2
isa_id = 0x4D530101
=> 0x10000078: 2CC60002  andi t1, t1, 0x2
   0x1000007C: 83E607FE  beq t1, zero, 0x10000074
   0x10000080: 1CA0F000  movhi t0, 0xf000
   0x10000084: 30A50004  ori t0, t0, 0x4
  0: hardware break 0x10000078
halted (single step) at 0x10000078: andi t1, t1, 0x2
sp = 0x10010000
```

Good to know:

* Console output keeps arriving while you debug. While a session is open, use `send` to type,
  because the program does not see the line itself.
* The attach key (`NUCDBG` between two control characters) travels over the console line. A program
  that is reading the console at that moment will see those characters.
* The watchdog stands still while the core is halted.
* Interrupts are held off during `step`.
* If attaching fails, the firmware has locked the port, or the bitstream is older than v3.0.
  Secure boot always locks it.

## 3. How the debug link works

[nucleus_debug.sv](../rtl/debug/nucleus_debug.sv) listens on the UART's receive pin. Until it sees
the 8-byte attach key it does nothing. After that it owns the pin and answers 6-byte frames; its
replies go out between console characters. The frame format is at the top of that file.

It has no bus port and no register-file port. While the core is halted, the debugger feeds it
single MS32 instructions, and values travel through the `dscratch` register. That keeps the module
small and means the debugger sees exactly what a program would see, traps included.

`tests/test_debug_link.py` runs all of this against the virtual board: registers, memory, faults,
breakpoints, watchpoints, stepping, console traffic during a session, and the lock.
In addition, `run_regression.py` halts and resumes the core at random moments while random programs
run in lockstep with the golden model, and the results must not change.

## 4. Use it in your own tests

```bash
build/vboard/vboard +BOOT_HEX=build/fw/bootrom.word.hex \
    --flash app.ms32x@0x200000 --exit-on-halt --max-cycles 50000000
echo "exit code $?"
```
