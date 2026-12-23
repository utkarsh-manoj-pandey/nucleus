# Nucleus register reference

**Applies to:** Nucleus v3.0 (2026-12-23) · **ISA:** Manuscript-32 v1.0.1

Every address, exception, control register and peripheral register a program can see. The C
names are in [nucleus_mmap.h](../sw/bsp/nucleus_mmap.h) (peripherals) and
[ms32_csr.h](../sw/include/ms32_csr.h) (CSRs). Chapters 2 and 3 are generated from the ISA
specification by `make sync`, and a test fails if they differ from it.

Access: `RW` read/write, `RO` read-only, `WO` write-only, `W1C` write 1 to clear, `WPRI`
reserved, `WARL` accepts any write but only ever holds a legal value.

---

## 1. Memory map

| Range | Size | What it is | Notes |
| :--- | :--- | :--- | :--- |
| `0x0000_0000` – `0x0000_FFFF` | 16 KB in a 64 KB window | Boot ROM, reset address | A store raises `EXC_STORE_FAULT` |
| `0x1000_0000` – `0x1000_FFFF` (64 KB) or `0x1001_7FFF` (96 KB) | `TCM_KB` | TCM: code and data | 1 cycle. 32 KB banks; fetch and data run in parallel on different banks |
| `0x2000_0000` – `0x23FF_FFFF` | 64 MB window | SDR SDRAM (`ENABLE_SDRAM=1`, 32 MB, appears twice) or expansion bus | Instruction fetches cached |
| `0x3000_0000` – `0x307F_FFFF` | 8 MB | SPI NOR flash, memory-mapped, read-only | Instruction fetches cached. Boot images at `0x3020_0000` and `0x3030_0000` |
| `0xE000_0000` – `0xEFFF_FFFF` | 256 MB | Expansion bus: Wishbone B4 or AXI4-Lite | |
| `0xF000_0000` – `0xF000_FFFF` | 16 pages of 4 KB | On-chip peripherals | `SYSCTRL.PERIPH_MAP` says which pages are on the chip; the others go to the expansion bus |
| `0xF001_0000` – `0xFFFF_FFFF` | | Expansion bus, for your own registers | |
| everything else | | Not mapped | `EXC_LOAD_FAULT`, `EXC_STORE_FAULT` or `EXC_INSTR_FAULT` |

An access to slow memory or the expansion bus that gets no answer within 65 535 cycles raises
`EXC_BUS_TIMEOUT` (`EXC_INSTR_FAULT` for a fetch). An AXI4-Lite transfer cannot be withdrawn, so
while one is stuck, further accesses to that bus fail at once.

Peripheral registers are 32 bits wide: use word loads and stores (MS32 clause C-12).

---

<!-- BEGIN GENERATED: make sync, from manuscript/spec/ms32_isa.json. Do not edit by hand. -->

## 2. Synchronous exceptions (`ecause[31] = 0`)

| Code | Name | Raised by | `epc` | `etval` |
| ---: | :--- | :--- | :--- | :--- |
| 0 | `EXC_INSTR_MISALIGN` | Instruction fetch address misaligned (PC[1:0] != 0) | The unaligned PC (only `eret` can lead to one) | The unaligned PC |
| 1 | `EXC_INSTR_FAULT` | Instruction fetch bus or MPU execute violation | Address of the failed fetch | Address of the failed fetch |
| 2 | `EXC_ILLEGAL_INSTR` | Illegal, reserved, or unimplemented instruction (including 0x00000000 and 0xFFFFFFFF) | The illegal instruction | Instruction word |
| 3 | `EXC_BREAKPOINT` | Software BREAK instruction or hardware debug breakpoint | The `break`, or the instruction that hit the trigger | `break` imm16, or the trigger address |
| 4 | `EXC_LOAD_MISALIGN` | Load address misaligned for LH/LHU/LW/LR/AMO | The load | Misaligned address |
| 5 | `EXC_LOAD_FAULT` | Load bus error or MPU read violation | The load | Address |
| 6 | `EXC_STORE_MISALIGN` | Store address misaligned for SH/SW/SC/AMO | The store | Misaligned address |
| 7 | `EXC_STORE_FAULT` | Store bus error or MPU write violation | The store | Address |
| 8 | `EXC_SYSCALL` | SYSCALL trap from User or Kernel mode | The `syscall` | `syscall` imm16 |
| 9 | `EXC_PRIV_VIOLATION` | Privileged instruction or Kernel CSR accessed from User mode | The privileged instruction | Instruction word |
| 10 | `EXC_MPU_FAULT` | Explicit Hardware MPU region permission violation (ETVAL=fault VA, MPU_CFG records type) | The instruction whose fetch or access was denied | Address (`mpu_cfg` has the kind and region) |
| 11 | `EXC_BUS_TIMEOUT` | SoC peripheral or external SDRAM interconnect timeout | The instruction whose access timed out | Address |

## 3. Control and status registers (58)

Privilege `K` registers trap with `EXC_PRIV_VIOLATION` when User code touches them.

### 3.1 Identification

| Address | Name | Privilege | Access | Reset | Meaning |
| :--- | :--- | :---: | :---: | :--- | :--- |
| `0x000` | `isa_id` | U | RO | `0x4D530101` | Architecture ID and spec version (0x4D530101 = v1.0.1; use EXT_MASK, not ISA_ID, for feature detection) |
| `0x001` | `ext_mask` | U | RO | `0x0000003F` (`0x0000007F` with `ENABLE_FPU=1`) | Implemented ISA extension bitmask (I,M,A,B,Zfx,SYS,F) |
| `0x002` | `impl_id` | U | RO | `0x4E550100` | SoC / Microarchitecture implementation ID (Nucleus assigns ID/rev) |
| `0x003` | `hart_id` | U | RO | board ID (`board_id_i`) | Hardware core / thread index (0 for primary core) |

### 3.2 Status, traps and stack pointers

| Address | Name | Privilege | Access | Reset | Meaning |
| :--- | :--- | :---: | :---: | :--- | :--- |
| `0x010` | `psw` | K | RW | `0x00000011` (`0x00000015` with `ENABLE_FPU=1`) | Processor Status Word: [0]=PRIV, [1]=IE, [2]=FPU_EN, [3]=MPU_EN, [4]=AUTO_SP, [5]=KMPU_EN, [11:8]=PRIO_THRESH |
| `0x011` | `epsw` | K | RW | `0x00000000` | Saved PSW captured on trap entry and restored by ERET |
| `0x012` | `epc` | K | RW | `0x00000000` | Exception Program Counter |
| `0x013` | `ecause` | K | RW | `0x00000000` | Trap Cause: [31]=1 for IRQ else 0; [15:0]=exception/IRQ ID |
| `0x014` | `etval` | K | RW | `0x00000000` | Trap Value: faulting address, opcode, or SYSCALL/BREAK imm16 |
| `0x015` | `vtbase` | K | RW | `0x00000000` | Vector Table Base: [31:2] base addr, [1:0] mode (0=direct, 1=jump-slot vectored) |
| `0x016` | `ksp` | K | RW | `0x00000000` | Kernel Stack Pointer (auto-swapped with r2/sp on User->Kernel trap when PSW.AUTO_SP=1) |
| `0x017` | `usp` | K | RW | `0x00000000` | User Stack Pointer (auto-saved from r2/sp on User->Kernel trap and restored on ERET) |
| `0x018` | `kscratch0` | K | RW | `0x00000000` | Kernel scratch register 0 |
| `0x019` | `kscratch1` | K | RW | `0x00000000` | Kernel scratch register 1 |
| `0x01A` | `kscratch2` | K | RW | `0x00000000` | Kernel scratch register 2 |
| `0x01B` | `kscratch3` | K | RW | `0x00000000` | Kernel scratch register 3 |

### 3.3 Interrupts

| Address | Name | Privilege | Access | Reset | Meaning |
| :--- | :--- | :---: | :---: | :--- | :--- |
| `0x030` | `irq_en` | K | RW | `0x00000000` | 32-bit interrupt enable bitmask (IRQ0..IRQ31) |
| `0x031` | `irq_pend` | K | RW | `0x00000000` | 32-bit interrupt pending status (bit 1 SW_IRQ writable for RTOS yield) |
| `0x032` | `irq_prio0` | K | RW | `0x11111111` | 4-bit priorities for IRQ0..IRQ7 (nibble i = IRQ i) |
| `0x033` | `irq_prio1` | K | RW | `0x11111111` | 4-bit priorities for IRQ8..IRQ15 |
| `0x034` | `irq_prio2` | K | RW | `0x11111111` | 4-bit priorities for IRQ16..IRQ23 |
| `0x035` | `irq_prio3` | K | RW | `0x11111111` | 4-bit priorities for IRQ24..IRQ31 |
| `0x03A` | `irq_ack` | K | RO | `0xFFFFFFFF` | Highest pending enabled IRQ ID (0xFFFFFFFF if none) |

### 3.4 Counters and timer

| Address | Name | Privilege | Access | Reset | Meaning |
| :--- | :--- | :---: | :---: | :--- | :--- |
| `0x050` | `cycle` | U | RO | `0x00000000` | Lower 32 bits of 64-bit hardware cycle counter |
| `0x051` | `cycleh` | U | RO | `0x00000000` | Upper 32 bits of 64-bit hardware cycle counter |
| `0x052` | `time` | U | RO | `0x00000000` | Lower 32 bits of monotonic deterministic timer |
| `0x053` | `timeh` | U | RO | `0x00000000` | Upper 32 bits of monotonic deterministic timer |
| `0x054` | `timecmp` | K | RW | `0xFFFFFFFF` | Lower 32 bits of timer compare (fires IRQ0 when TIME >= TIMECMP) |
| `0x055` | `timecmph` | K | RW | `0xFFFFFFFF` | Upper 32 bits of timer compare |
| `0x056` | `instret` | U | RO | `0x00000000` | Lower 32 bits of retired instructions counter |
| `0x057` | `instreth` | U | RO | `0x00000000` | Upper 32 bits of retired instructions counter |

### 3.5 Memory protection unit

| Address | Name | Privilege | Access | Reset | Meaning |
| :--- | :--- | :---: | :---: | :--- | :--- |
| `0x080` | `mpu_cfg` | K | RW | `0x00000008` | MPU Global Config: [3:0]=num_regions(8), [7:4]=fault_kind, [11:8]=fault_region, [16]=bg_kern_rwx |
| `0x081` | `mpu_base0` | K | RW | `0x00000000` | MPU Region 0 Base[31:8] and Attrs[7:0] (EN,R,W,X,USER,CACHE,LOCK) |
| `0x082` | `mpu_base1` | K | RW | `0x00000000` | MPU Region 1 Base and Attrs |
| `0x083` | `mpu_base2` | K | RW | `0x00000000` | MPU Region 2 Base and Attrs |
| `0x084` | `mpu_base3` | K | RW | `0x00000000` | MPU Region 3 Base and Attrs |
| `0x085` | `mpu_base4` | K | RW | `0x00000000` | MPU Region 4 Base and Attrs |
| `0x086` | `mpu_base5` | K | RW | `0x00000000` | MPU Region 5 Base and Attrs |
| `0x087` | `mpu_base6` | K | RW | `0x00000000` | MPU Region 6 Base and Attrs |
| `0x088` | `mpu_base7` | K | RW | `0x00000000` | MPU Region 7 Base and Attrs |
| `0x091` | `mpu_limit0` | K | RW | `0x00000000` | MPU Region 0 Inclusive Upper Page Limit[31:8] |
| `0x092` | `mpu_limit1` | K | RW | `0x00000000` | MPU Region 1 Inclusive Upper Page Limit[31:8] |
| `0x093` | `mpu_limit2` | K | RW | `0x00000000` | MPU Region 2 Inclusive Upper Page Limit[31:8] |
| `0x094` | `mpu_limit3` | K | RW | `0x00000000` | MPU Region 3 Inclusive Upper Page Limit[31:8] |
| `0x095` | `mpu_limit4` | K | RW | `0x00000000` | MPU Region 4 Inclusive Upper Page Limit[31:8] |
| `0x096` | `mpu_limit5` | K | RW | `0x00000000` | MPU Region 5 Inclusive Upper Page Limit[31:8] |
| `0x097` | `mpu_limit6` | K | RW | `0x00000000` | MPU Region 6 Inclusive Upper Page Limit[31:8] |
| `0x098` | `mpu_limit7` | K | RW | `0x00000000` | MPU Region 7 Inclusive Upper Page Limit[31:8] |

### 3.6 DSP accumulator and FPU status

| Address | Name | Privilege | Access | Reset | Meaning |
| :--- | :--- | :---: | :---: | :--- | :--- |
| `0x0A0` | `acc_lo` | U | RW | `0x00000000` | DSP 64-bit accumulator low 32 bits |
| `0x0A1` | `acc_hi` | U | RW | `0x00000000` | DSP 64-bit accumulator high 32 bits |
| `0x0A2` | `fcsr` | U | RW | `0x00000000` | IEEE-754 FPU control and sticky status ([7:5]=rm, [4:0]=fflags) |

### 3.7 Triggers and debug

| Address | Name | Privilege | Access | Reset | Meaning |
| :--- | :--- | :---: | :---: | :--- | :--- |
| `0x7A0` | `tselect` | K | RW | `0x00000000` | Hardware debug trigger selector (0..3) |
| `0x7A1` | `tdata1` | K | RW | `0x20000000` | Hardware debug trigger control: [31:28]=type(2=mcontrol), [2]=exec, [1]=store, [0]=load, [12]=action(0=bp,1=debug) |
| `0x7A2` | `tdata2` | K | RW | `0x00000000` | Hardware debug trigger match address |
| `0x7A3` | `tdata3` | K | RW | `0x00000000` | Hardware debug trigger auxiliary mask/info |
| `0x7B0` | `dcsr` | K | RW | `0x00000000` | Hardware debug control/status ([2]=STEP, [8:6]=CAUSE, [15]=EBREAKK, [12]=EBREAKU) |
| `0x7B1` | `dpc` | K | RW | `0x00000000` | Debug Program Counter |
| `0x7B2` | `dscratch` | K | RW | `0x00000000` | Debug scratch register |

### 3.8 Fields

Reserved fields (`WPRI`) read as zero and ignore writes (MS32 clause C-03). Write zero to them.

**`psw` and `epsw`**

| Bits | Field | Access | Reset | Meaning |
| :--- | :--- | :---: | :--- | :--- |
| `[0]` | PRIV | RW | 1 | Current privilege mode (1=Kernel, 0=User) |
| `[1]` | IE | RW | 0 | Global Interrupt Enable |
| `[2]` | FPU_EN | RW | 1/0 | Enable F extension instructions (0 traps FPU ops as EXC_ILLEGAL_INSTR for lazy context switch) |
| `[3]` | MPU_EN | RW | 0 | Enable Hardware MPU enforcement when PRIV=0 |
| `[4]` | AUTO_SP | RW | 1 | Automatically swap r2/sp between USP and KSP across User<->Kernel transitions |
| `[5]` | KMPU_EN | RW | 0 | Enable Hardware MPU enforcement in Kernel mode (PRIV=1) |
| `[7:6]` | RESERVED | WPRI | 0 | Reserved (WPRI): reads as zero, writes ignored. Software must write zero |
| `[11:8]` | PRIO_THRESH | RW | 0 | Minimum priority threshold (interrupts trigger only if prio > PRIO_THRESH) |
| `[31:12]` | RESERVED | WPRI | 0 | Reserved (WPRI): reads as zero, writes ignored. Software must write zero |

**`vtbase`**

| Bits | Field | Access | Reset | Meaning |
| :--- | :--- | :---: | :--- | :--- |
| `[1:0]` | MODE | WARL | 0 | 0=Direct handler at BASE; 1=Vectored jump slots (Sync at BASE, IRQ i at BASE + (16+i)*4). Values 2 and 3 are reserved: writing one leaves MODE unchanged (BASE is still written) |
| `[31:2]` | BASE | RW | 0 | 4-byte aligned trap vector base address |

**`mpu_cfg`**

| Bits | Field | Access | Reset | Meaning |
| :--- | :--- | :---: | :--- | :--- |
| `[3:0]` | NUM_REGIONS | RO | 8 | Number of implemented hardware MPU regions (8) |
| `[7:4]` | FAULT_KIND | RW | 0 | Last MPU fault access type (1=Read, 2=Write, 3=Execute) |
| `[11:8]` | FAULT_REGION | RW | 0 | Matched MPU region index on fault (0..7) or 0xF if unmatched |
| `[15:12]` | RESERVED | WPRI | 0 | Reserved (WPRI): reads as zero, writes ignored. Software must write zero |
| `[16]` | BG_KERN_RWX | RW | 0 | Allow background RWX for Kernel mode when KMPU_EN=1 and no region matches |
| `[31:17]` | RESERVED | WPRI | 0 | Reserved (WPRI): reads as zero, writes ignored. Software must write zero |

**`fcsr`**

| Bits | Field | Access | Reset | Meaning |
| :--- | :--- | :---: | :--- | :--- |
| `[0]` | NX | RW | 0 | Inexact sticky flag |
| `[1]` | UF | RW | 0 | Underflow sticky flag |
| `[2]` | OF | RW | 0 | Overflow sticky flag |
| `[3]` | DZ | RW | 0 | Divide by zero sticky flag |
| `[4]` | NV | RW | 0 | Invalid operation sticky flag |
| `[7:5]` | RM | RW | 0 | Rounding mode (0=RNE, 1=RTZ, 2=RDN, 3=RUP, 4=RMM) |

**`isa_id`**

| Bits | Field | Access | Reset | Meaning |
| :--- | :--- | :---: | :--- | :--- |
| `[7:0]` | PATCH | RO | 0x01 | ISA patch revision (0x01 = v1.0.1). From v1.1, PATCH[7:4] = minor release, PATCH[3:0] = patch level |
| `[15:8]` | MAJOR_MINOR | RO | 0x01 | ISA major/minor version (0x01 = v1.0) |
| `[31:16]` | VENDOR_ARCH | RO | 0x4D53 | ASCII architecture signature 'MS' (0x4D53) |

**`ext_mask`**

| Bits | Field | Access | Reset | Meaning |
| :--- | :--- | :---: | :--- | :--- |
| `[0]` | EXT_I | RO | 1 | Base 32-bit Integer ISA |
| `[1]` | EXT_M | RO | 1 | Hardware Multiply/Divide |
| `[2]` | EXT_A | RO | 1 | Atomics (LR/SC + AMO) |
| `[3]` | EXT_B | RO | 1 | Bit Manipulation |
| `[4]` | EXT_ZFX | RO | 1 | Embedded DSP & Saturating Fixed-Point |
| `[5]` | EXT_SYS | RO | 1 | Privileged Trap, CSR & Hardware MPU |
| `[6]` | EXT_F | RO | 0/1 | Optional IEEE-754 Single-Precision FPU |

**`ecause`**

| Bits | Field | Access | Reset | Meaning |
| :--- | :--- | :---: | :--- | :--- |
| `[15:0]` | CODE | RW | 0 | Exception code (if bit 31==0) or IRQ line ID 0..31 (if bit 31==1) |
| `[30:16]` | RESERVED | WPRI | 0 | Reserved (WPRI): reads as zero, writes ignored |
| `[31]` | INTERRUPT | RW | 0 | 1 if trap caused by asynchronous interrupt, 0 if synchronous exception |

**`mpu_base0..7`**

| Bits | Field | Access | Reset | Meaning |
| :--- | :--- | :---: | :--- | :--- |
| `[0]` | EN | RW | 0 | Region enable (1=active) |
| `[1]` | R | RW | 0 | Read permission |
| `[2]` | W | RW | 0 | Write permission |
| `[3]` | X | RW | 0 | Instruction execute permission |
| `[4]` | USER | RW | 0 | Allow User mode (PRIV==0) access when matching |
| `[5]` | CACHE | RW | 0 | Region cacheable attribute for Nucleus L1 caches |
| `[6]` | LOCK | RW1S | 0 | Irreversible lock bit until reset (locks both BASEi and LIMITi) |
| `[7]` | RESERVED | WPRI | 0 | Reserved (WPRI): reads as zero, writes ignored. Software must write zero |
| `[31:8]` | BASE_PAGE | RW | 0 | 256-byte aligned inclusive start address bits [31:8] |

**`tdata1`**

| Bits | Field | Access | Reset | Meaning |
| :--- | :--- | :---: | :--- | :--- |
| `[0]` | LOAD | RW | 0 | Match data load addresses |
| `[1]` | STORE | RW | 0 | Match data store addresses |
| `[2]` | EXEC | RW | 0 | Match instruction fetch PC |
| `[11:3]` | RESERVED | WPRI | 0 | Reserved (WPRI): reads as zero, writes ignored. Software must write zero |
| `[12]` | ACTION | RW | 0 | 0 = raise EXC_BREAKPOINT, 1 = enter Debug Halt mode |
| `[27:13]` | RESERVED | WPRI | 0 | Reserved (WPRI): reads as zero, writes ignored. Software must write zero |
| `[31:28]` | TYPE | RW | 2 | Trigger type (2 = address mcontrol comparator) |

**`dcsr`**

| Bits | Field | Access | Reset | Meaning |
| :--- | :--- | :---: | :--- | :--- |
| `[2]` | STEP | RW | 0 | Single-step enable (halt after retiring 1 instruction) |
| `[8:6]` | CAUSE | RO | 0 | Debug entry cause (1=swbreak, 2=trigger, 3=haltreq, 4=step) |
| `[12]` | EBREAKU | RW | 0 | BREAK in User mode enters debug halt instead of trap |
| `[15]` | EBREAKK | RW | 0 | BREAK in Kernel mode enters debug halt instead of trap |

**`mpu_limit0..7`**

| Bits | Field | Access | Reset | Meaning |
| :--- | :--- | :---: | :--- | :--- |
| `[7:0]` | RESERVED | WPRI | 0 | Reserved (WPRI): reads as zero. The limit is inclusive to the end of its 256-byte page |
| `[31:8]` | LIMIT_PAGE | RW | 0 | 256-byte page number of the last byte covered by the region (inclusive) |

<!-- END GENERATED -->

---

## 4. Peripheral registers

### 4.1 `UART0` (`0xF000_0000`, `IRQ2`) & `SIM_EXIT` (`0xF000_0FFC`)

| Offset | Register | Reset | Access | Bitfields |
| :--- | :--- | :--- | :--- | :--- |
| `0x00` | `TX_DATA` | `0x0000_0000` | `WO` | `[7:0]` Enqueue byte to 16-deep TX FIFO (`$write("%c")` in `SIM_FAST_UART`) |
| `0x04` | `RX_DATA` | `0x0000_0000` | `RO` | `[7:0]` Dequeue oldest byte from 16-deep RX FIFO |
| `0x08` | `STATUS` | `0x0000_0005` | `RO/W1C` | `[0]=TX_READY` (`!tx_full`), `[1]=RX_VALID` (`!rx_empty`), `[2]=TX_IDLE`, `[3]=RX_OVERRUN` (W1C) |
| `0x0C` | `BAUD_DIV` | `CLK/115200` | `RW` | `[15:0]` Clock cycles per serial bit (min `1`; `434` at `50 MHz` `115200`) |
| `0x10` | `IRQ_CTRL` | `0x0000_0000` | `RW` | `[0]=RX_IRQ_EN`, `[1]=TX_EMPTY_IRQ_EN`, `[2]=LOOPBACK_EN` (internal TX→RX BIST) |
| `0x14` | `FIFO_LEVEL` | `0x0000_0000` | `RO` | `[4:0]=TX_CNT` (`0..16`), `[12:8]=RX_CNT` (`0..16`) |
| `0xFFC` | `SIM_EXIT` | `0x0000_0000` | `RW` | Write latches `sim_exit_code_o` and asserts `sim_exit_valid_o` |

### 4.2 `GPIO` (`0xF000_1000`, `IRQ3`)

| Offset | Register | Reset | Access | Bitfields |
| :--- | :--- | :--- | :--- | :--- |
| `0x00` | `DATA_IN` | `0x0000_0000` | `RO` | `[31:0]` 2-FF synchronized physical pin levels |
| `0x04` | `DATA_OUT` | `0x0000_0000` | `RW` | `[31:0]` Output drive register |
| `0x08` | `DIR` | `0x0000_0000` | `RW` | `[31:0]` Output-enable direction mask (`1`=output, `0`=high-Z input) |
| `0x0C` | `IRQ_RISE` | `0x0000_0000` | `RW` | `[31:0]` Per-pin rising-edge interrupt enable mask |
| `0x10` | `IRQ_PEND` | `0x0000_0000` | `RO/W1C` | `[31:0]` Latched rising-edge interrupts (`write 1` clears bit; drives `IRQ3`) |

### 4.3 `SPI0` & `8 MB` XIP NOR Flash (`0xF000_2000`, `IRQ4`, XIP `0x3000_0000..0x307F_FFFF`)

A memory-mapped read costs 64 SCK cycles for the first word and 32 for each word that follows
it in address order, because the flash stays selected between them. Any other access to the
block ends the stream.

| Offset | Register | Reset | Access | Bitfields |
| :--- | :--- | :--- | :--- | :--- |
| `0x00` | `CTRL` | `0x0000_0109` | `RW` | `[0]=ENABLE`, `[1]=CPOL`, `[2]=CPHA`, `[3]=AUTO_CS`, `[8]=XIP_MODE` |
| `0x04` | `STATUS` | `0x0000_0002` | `RO` | `[0]=BUSY`, `[1]=IDLE`, `[2]=RX_VALID` |
| `0x08` | `TX_DATA` | `0x0000_0000` | `WO` | `[7:0]` Write starts 8-bit SPI master shift cycle |
| `0x0C` | `RX_DATA` | `0x0000_0000` | `RO` | `[7:0]` Captured byte (read clears `RX_VALID` & `IRQ4`) |
| `0x10` | `CLK_DIV` | `0x0000_0001` | `RW` | `[15:0]` Half-SCK period (`f_sck = CLK_FREQ_HZ / (2 * (clk_div + 1))`) |
| `0x14` | `CS_MASK` | `0x0000_0001` | `RW` | `[3:0]` Active-low chip select mask (`spi_cs_no = ~cs_mask`) |

### 4.4 `I2C0` Open-Drain Master (`0xF000_3000`, `IRQ5`)

| Offset | Register | Reset | Access | Bitfields |
| :--- | :--- | :--- | :--- | :--- |
| `0x00` | `CTRL` | `0x0000_0000` | `RW` | `[0]=START`, `[1]=STOP`, `[2]=WRITE`, `[3]=READ`, `[4]=ACK_OUT` (`1`=NACK on RX last byte), `[5]=IRQ_EN` |
| `0x04` | `STATUS` | `0x0000_0000` | `RO/W1C` | `[0]=BUSY`, `[1]=RX_ACK` (`0`=slave ACK, `1`=NACK), `[2]=DONE` (W1C) |
| `0x08` | `DATA` | `0x0000_0000` | `RW` | Write loads TX shift byte `[7:0]`; Read returns captured RX byte |
| `0x0C` | `CLK_DIV` | `0x0000_007C` | `RW` | `[15:0]` Quarter-SCL clock divider (`124` gives ~`100 kHz` @ `50 MHz`) |

### 4.5 `DMA0` Bus Master (`0xF000_4000`, `IRQ6`)

| Offset | Register | Reset | Access | Bitfields |
| :--- | :--- | :--- | :--- | :--- |
| `0x00` | `SRC` | `0x0000_0000` | `RW` | 32-bit source address (latched while `!BUSY`) |
| `0x04` | `DST` | `0x0000_0000` | `RW` | 32-bit destination address (writes assert `snoop_wr_valid_o` to clear CPU `LR/SC`) |
| `0x08` | `LEN` | `0x0000_0000` | `RW` | Transfer byte length (steps 4 bytes per read+write burst beat) |
| `0x0C` | `CTRL` | `0x0000_000C` | `RW` | `[0]=START` (WO self-clear), `[1]=IRQ_EN`, `[2]=INC_SRC`, `[3]=INC_DST` |
| `0x10` | `STATUS` | `0x0000_0000` | `RO/W1C` | `[0]=BUSY`, `[1]=DONE` (W1C), `[2]=ERR` (W1C) |

### 4.6 `WDT` Windowed Watchdog Timer (`0xF000_5000`, `IRQ8`)

| Offset | Register | Reset | Access | Bitfields & Safety Rules |
| :--- | :--- | :--- | :--- | :--- |
| `0x00` | `WDT_LOAD` | `0x02FA_F080` | `RW` | Down-counter reload (`50,000,000` = `1.0 s` @ `50 MHz`); requires `"UNLK"` on `WDT_KEY` |
| `0x04` | `WDT_COUNT` | `0x02FA_F080` | `RO` | Live 32-bit counter readout |
| `0x08` | `WDT_CTRL` | `0x0000_0006` | `RW` | `[0]=EN`, `[1]=RST_EN`, `[2]=PREWARN_IRQ_EN` (fires `IRQ8` at `LOAD/2`), `[3]=WINDOW_EN`, `[4]=LOCK` |
| `0x0C` | `WDT_KEY` | `0x0000_0000` | `WO` | `0x5744_5431` (`"WDT1"`) kicks/reloads counter; `0x554E_4C4B` (`"UNLK"`) unlocks one config write |
| `0x10` | `WDT_STATUS` | `0x0000_0000` | `RO/W1C` | `[0]=ACTIVE`, `[1]=PREWARN_PEND` (W1C), `[2]=WINDOW_FAULT` (W1C), `[3]=LOCKED`, `[4]=UNLOCKED` |
| `0x14` | `WDT_WINDOW` | `0x0000_0000` | `RW` | Minimum safe countdown threshold; kicks above `WINDOW` raise `WINDOW_FAULT` + reset |

### 4.7 `TIMER_PWM` 4-Channel Industrial Timer & PWM (`0xF000_6000`, `IRQ9`)

| Offset | Register | Reset | Access | Bitfields |
| :--- | :--- | :--- | :--- | :--- |
| `0x00` | `TIM_CTRL` | `0x0000_0002` | `RW` | `[0]=EN`, `[1]=AUTO_RELOAD`, `[2]=IRQ_OVF_EN`, `[3]=CENTER_MODE`, `[7:4]=CH_EN[3:0]`, `[11:8]=CH_POL[3:0]` |
| `0x04` | `TIM_PSC` | `0x0000_0000` | `RW` | `[15:0]` Prescaler (`tick_period = psc + 1` clocks) |
| `0x08` | `TIM_CNT` | `0x0000_0000` | `RW` | Live 32-bit counter |
| `0x0C` | `TIM_ARR` | `0x0000_FFFF` | `RW` | Period auto-reload limit (`min 1`) |
| `0x10` | `TIM_SR` | `0x0000_0000` | `RO/W1C` | `[0]=OVF_PEND` (W1C), `[4:1]=CC_MATCH[3:0]` (W1C) |
| `0x14..0x20` | `TIM_CCR0..3` | `0x0000_0000` | `RW` | Per-channel PWM compare (`pwm_o[i] = (CNT < CCRi) ^ POL[i]`) |
| `0x24` | `TIM_CC_IRQ_EN` | `0x0000_0000` | `RW` | `[3:0]` Per-channel match IRQ enable mask (`IRQ9`) |

### 4.8 `CRC_TRNG` Hardware IEEE 802.3 CRC-32 & PRNG (`0xF000_7000`)

> [!WARNING]
> Despite the block's historical name, the random-number generator is a **deterministic xorshift64 PRNG**, not a true entropy source. Seed it from an external entropy source (and write fresh entropy to `RNG_DATA`) before using it for keys, nonces or anything else secret.

| Offset | Register | Reset | Access | Bitfields |
| :--- | :--- | :--- | :--- | :--- |
| `0x00` | `CRC_STATE` | `0xFFFF_FFFF` | `RW` | Write `0xFFFF_FFFF` to start IEEE 802.3 CRC-32 (`0xEDB88320`); clears `CRC_BYTE_CNT` |
| `0x04` | `CRC_DATA32` | `0xFFFF_FFFF` | `WO` | Advances 4 LE bytes in **1 cycle** |
| `0x08` | `CRC_DATA8` | `0xFFFF_FFFF` | `WO` | Advances byte `[7:0]` in **1 cycle** |
| `0x0C` | `CRC_RESULT` | `0x0000_0000` | `RO` | Finalized CRC (`~CRC_STATE`; `"123456789"` == `0xCBF4_3926`) |
| `0x10` | `RNG_CTRL` | `0x0100_0001` | `RW` | `[0]=EN`, `[1]=RESEED` (write 1: mix a free-running counter into the state; reads 0), `[31:16]` reads `0x0100` |
| `0x14` | `RNG_DATA` | changes | `RW` | Read: next pseudo-random word. Write: XOR your own entropy into the state |
| `0x18` | `CRC_BYTE_CNT` | `0x0000_0000` | `RW` | Cumulative byte count processed |

### 4.9 `HIL_LINK` Dual-Board PMOD Transceiver (`0xF000_8000`, `IRQ7`)

| Offset | Register | Reset | Access | Bitfields |
| :--- | :--- | :--- | :--- | :--- |
| `0x00` | `TX_DATA` | `0x0000_0000` | `WO` | `[31:0]` Enqueue 32-bit word into 16-deep TX FIFO (8 × 4-bit nibbles @ `sys_clk/4`) |
| `0x04` | `RX_DATA` | `0x0000_0000` | `RO` | `[31:0]` Dequeue oldest received 32-bit word |
| `0x08` | `STATUS` | `0x0000_0001` | `RO/W1C` | `[0]=TX_READY`, `[1]=RX_VALID`, `[2]=LINK_UP`, `[7:4]=RX_CNT[3:0]`, `[8]=RX_OVERRUN` (W1C) |
| `0x0C` | `CTRL` | `0x0000_0002` | `RW` | `[0]=LOOPBACK_EN`, `[1]=RX_IRQ_EN` |
| `0x10` | `SEQ_NUM` | `0x0000_0000` | `RO` | Transmitted packet counter |
| `0x14` | `RX_PKT_CNT` | `0x0000_0000` | `RO` | Received packet counter |
| `0x18` | `ERR_CNT` | `0x0000_0000` | `RO` | RX FIFO overrun error count |

### 4.10 `SYSCTRL` System Control & Discovery (`0xF000_F000`)

| Offset | Register | Reset | Access | Bitfields |
| :--- | :--- | :--- | :--- | :--- |
| `0x00` | `BOARD_ID` | `board_id_i` | `RO` | `[7:0]` Board identity strap (`0` = Initiator, `1` = Peer) |
| `0x04` | `CLK_FREQ_HZ` | build option | `RO` | SoC clock in Hz (25 000 000 on the Tang Primer 25K) |
| `0x08` | `RESET_CAUSE` | see right | `RO/W1C` | `[1:0]`: 0 = power-on or reset button, 1 = software reset, 2 = watchdog, 3 = debugger. Write 1 to clear it |
| `0x0C` | `SOFT_RESET` | `0x0000_0000` | `WO` | Write `0x5253_5431` (`"RST1"`) to reset the SoC |
| `0x10` | `SOC_CAPABILITY` | build options | `RO` | `[31:16]="N1"`, `[12]=I-cache`, `[11]=debug link`, `[10]=CRC`, `[9]=PWM`, `[8]=WDT`, `[7]=SDRAM`, `[6]=FPU`, `[5:0]=TCM_KB/4` |
| `0x14` | `UPTIME_US` | `0x0000_0000` | `RO` | Microseconds since power-on; keeps counting across software, watchdog and debugger resets |
| `0x18` | `RESET_SCRATCH` | `0x0000_0000` | `RW` | Keeps its value across software, watchdog and debugger resets |
| `0x1C` | `DEBUG_CTRL` | `0x0000_0004` | `RW` | `[0]=LOCK`: write 1 to close the debug link; only a power-on reset or the reset button clears it. `[1]=SESSION` (RO): a debugger is attached. `[2]=PRESENT` (RO): the debug module is built in. Without it the register reads 1 |
| `0x20` | `PERIPH_MAP` | `0x0000_81FF` | `RO` | Bit n = 1: page `0xF000_n000` is an on-chip peripheral |

The boot ROM reads `SOC_CAPABILITY[5:0]` to size the TCM and `CLK_FREQ_HZ` to set the baud rate.
With secure boot on, it sets `DEBUG_CTRL.LOCK` in its first instructions
([SECURITY.md](SECURITY.md)).
