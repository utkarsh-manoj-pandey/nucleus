# Nucleus security guide

**Applies to:** Nucleus v3.0 (2026-12-23), boot ROM v3.0

What Nucleus protects, how to switch it on, and what it does not protect. Nothing here has
been reviewed by an outside security team, and nothing has been tested on a physical board
yet. Every property below names the test that checks it.

## 1. Summary

| Threat | Protection | On by default? | Checked by |
| :--- | :--- | :---: | :--- |
| A modified or foreign program in the flash image slots, or sent over the UART | **Secure boot**: the ROM runs only images signed with your key | No: needs your key | `tests/test_secure_boot.py` |
| Old, vulnerable firmware put back | Minimum security version in the ROM | With secure boot | `tests/test_secure_boot.py` |
| An image that changes between the check and the jump | The image is copied to on-chip RAM first and checked there | Yes | `tests/test_secure_boot.py`, `tests/test_bootrom_and_firmware.py` |
| A debugger on the serial port | **Debug lock**: closes the port until the next power-on or reset button | With secure boot, or one store from your firmware | `tests/test_debug_link.py`, `tests/test_secure_boot.py` |
| A User task reading or writing outside its memory | **Memory protection unit**, 8 regions with `LOCK` bits | No: the kernel switches it on | `mpu_isolation.s` in lockstep, `make formal` |
| A User task running privileged instructions | Kernel/User privilege, traps | Yes | `trap_csr_priv.s` in lockstep |
| A trap handler running on a stack the task controls | Hardware stack switch (`AUTO_SP`) | Yes | `irq_wfi_timer.s` in lockstep |
| Secrets leaking through instruction timing | Every instruction takes the same time for every operand value | Yes | `constant_time.s`: 24 integer and DSP instructions, 144 operand pairs each, measured in cycles |
| One task finishing another task's atomic update | Reservation cleared on every trap and `eret` | Yes | `trap_csr_priv.s` in lockstep |
| Hung firmware or a dead bus | Windowed watchdog; bus timeouts that trap | Watchdog: no. Timeouts: yes | `make sim_periph`, `make formal`, `tests/test_debug_link.py` |

## 2. Secure boot

### How it works

With a public key in its key slot, the boot ROM:

1. closes the debug port, in its first instructions;
2. copies a candidate image to TCM: primary flash slot, then recovery slot, then the UART;
3. checks the header bounds and the CRC-32, then the signature and the security version, all
   on the copy;
4. jumps only if everything passed. Otherwise it tries the next source, and ends up waiting on
   the UART for a signed image (`ERR 03` = signature or version refused).

The signature is **LMS** (RFC 8554, `LMS_SHA256_M32_H10` with `LMOTS_SHA256_N32_W4`), a
hash-based scheme. Its security rests only on SHA-256, so it is not broken by the quantum
algorithms that break RSA and elliptic curves. Checking needs no big-number arithmetic: it is
software in the ROM and costs no FPGA logic. It covers the security version, the header and
the payload.

| Cost at 25 MHz | 1 KB image | 32 KB image |
| :--- | ---: | ---: |
| Flash boot, secure boot off | 3 ms | 0.14 s |
| Flash boot, secure boot on | 0.10 s | 0.33 s |

(Cycle counts from the virtual board, converted to 25 MHz. They leave out about 10 ms of
banner text at 115200 baud.) A signed image is 2 516 bytes longer, and the largest image is
4 KB smaller because the ROM needs the top of the TCM while it checks.

### Set it up

```bash
make sync                                                        # builds build/fw/bootrom.word.hex
mkdir -p ~/keys
python3 scripts/nucleus_sign.py keygen ~/keys/boot.lmskey        # once; also writes boot.lmskey.pub
python3 scripts/nucleus_sign.py rom ~/keys/boot.lmskey.pub build/fw/bootrom.word.hex \
        --min-svn 1 -o build/fw/bootrom_secure.word.hex

# Try it on the virtual board first
make vboard VBOARD_ROM=build/fw/bootrom_secure.word.hex

# Then build the bitstream with that ROM
BOOT_HEX=build/fw/bootrom_secure.word.hex ./fpga/tang_primer_25k/build_oss_gw5a.sh --flash
```

Sign and install a program:

```bash
PYTHONPATH=../manuscript python3 -m manuscript asm app.s -o app.ms32x --base 0x10000000 --format ms32x
python3 scripts/nucleus_sign.py sign ~/keys/boot.lmskey app.ms32x --svn 1   # app.signed.ms32x
python3 scripts/nucleus_load.py /dev/ttyUSB1 app.signed.ms32x               # press S1 when asked
openFPGALoader -b tangprimer25k -f --offset 0x200000 app.signed.ms32x       # or into the flash slot
```

The loader cannot reset a secure board by itself, because the debug port is closed. Press S1.

### Look after the key file

> [!CAUTION]
> **The private key file changes with every signature, and an old copy of it is dangerous.**
> LMS keys are one-time keys, 1024 of them. Signing two different images with the same one lets
> an attacker forge a signature. The tool marks a one-time key as used on disk before it signs.
> Do not restore the file from a backup, do not copy it to a second machine, and do not commit it
> (`.gitignore` already excludes `*.lmskey`).

After 1024 signatures you need a new key, and with it a new ROM and bitstream. If you lose the
key file you can no longer sign for existing boards. A bitstream with a new key fixes that.

### Prevent a downgrade

`--svn N` gives an image a security version. The ROM refuses anything below the `--min-svn` it
was built with. Raising the minimum means building a new ROM and bitstream: the board has no
fuses or monotonic counter that software could advance.

## 3. The debug port

The debug link shares the UART pins and gives full control: halt, registers, all memory. It is
**open by default**, because that is what you want while developing. Before a product leaves
your hands, close it one of these ways:

* turn on secure boot, which closes it in the first instructions after reset;
* store 1 to `SYSCTRL.DEBUG_CTRL` early in your firmware (`SYSCTRL_DEBUG_CTRL = SYSCTRL_DBG_LOCK;`);
* build with `ENABLE_DEBUG = 0`, which removes the module.

The lock cannot be undone by software, a watchdog reset or a software reset. Power-on and the
reset button clear it, and then the secure ROM sets it again, long before the 8-byte attach key
could arrive (0.7 ms at 115200 baud).

## 4. What your kernel has to do

* **Switch the MPU on** (`PSW.MPU_EN`) before the first User task. After reset it is off and
  User code can reach everything. With it on, anything not covered by a region is denied.
* **`LOCK`** the regions that protect the kernel. Not even the kernel can change them until reset.
* **Keep DMA away from User tasks.** The MPU checks the CPU, not the DMA engine. A task that can
  write the DMA registers can copy any memory. The same goes for the flash controller, which can
  overwrite the boot images, and for `SYSCTRL`.
* **Do not use `RNG_DATA` for keys or nonces.** It is a pseudo-random generator with a fixed
  start value. The chip has no source of real randomness.

## 5. What Nucleus does not protect against

* **Someone who can replace the bitstream.** The FPGA loads the whole CPU, the boot ROM and your
  public key from the same SPI flash. A person with JTAG access or a flash programmer can load a
  different design, and so can privileged firmware that rewrites the start of the flash. Secure
  boot protects the program slots, not the FPGA configuration. Protecting that is up to the
  FPGA vendor's bitstream features, which Nucleus does not set up.
* **Reading your program.** Images are signed, not encrypted.
* **Fault injection and physical measurement**: voltage or clock glitches, power or
  electromagnetic analysis. There are no countermeasures.
* **Cache timing between tasks.** The instruction cache for flash and SDRAM is shared, so one task
  can learn from its own timing which of those cache lines another task evicted. Code in TCM is
  not cached. Keep code with secret-dependent paths there, or better, avoid such paths.
* **The other board.** Data from the HIL-Link and the expansion bus is not authenticated.
* **Timing of the optional FPU.** The constant-time measurement covers integer and DSP
  instructions, not floating point.

## 6. Report a problem

Please do not put the details of a security problem in a public issue. Use "Report a
vulnerability" on the repository's Security tab if it is there. Otherwise open an issue that
only asks for a private way to reach the maintainer.
