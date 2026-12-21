# Nucleus 32-bit CPU SoC — Complete Register, CSR & Exception Reference Manual

**Document ID:** `NUCLEUS-TRM-REG-1.1`
**Applies To:** `ms32_core`, `ms32_mpu`, `ms32_clic`, `ms32_triggers`, and All `11` Integrated Peripherals

---

## 1. Global Memory Map

| Base Address | End Address | Size | Target / Window | Attributes & Error Handling |
| :--- | :--- | :--- | :--- | :--- |
| `0x0000_0000` | `0x0000_FFFF` | `16 KB` B-SRAM (`64 KB` slot) | `BOOT_ROM` | Execute + Read (`MEM` beats `IF` on collision); Store writes raise `EXC_STORE_FAULT (7)` |
| `0x1000_0000` | `0x1000_FFFF` (64 KB) / `0x1001_7FFF` (96 KB) | `64 KB` (Tang Primer 25K default) / `96 KB` | `ITCM` / `DTCM` | Banked single-port, 1-cycle: fetch and data in parallel on different 32 KB banks; same bank: data first (byte enables `be[3:0]`) |
| `0x2000_0000` | `0x23FF_FFFF` | Up to `64 MB` (`32 MB` module) | `EXT_SDRAM` | `ENABLE_SDRAM=1`: internal `periph_sdram_ctrl`; `ENABLE_SDRAM=0`: routes to WB/AXI4-Lite |
| `0x3000_0000` | `0x307F_FFFF` | `8 MB` | `XIP_FLASH` | `EXT_XIP_OVERRIDE=0`: on-board SPI NOR Flash `0x03` reader (`0x3020_0000` Primary, `0x3030_0000` Recovery) |
| `0xE000_0000` | `0xEFFF_FFFF` | `256 MB` | `EXT_EXPANSION` | Wishbone B4 (`EXT_BUS_AXI4LITE=0`) or AMBA AXI4-Lite (`EXT_BUS_AXI4LITE=1`); guarded by `BUS_TIMEOUT_CYCLES` |
| `0xF000_0000` | `0xF000_FFFF` | `64 KB` | Integrated MMIO | Uncached, strongly ordered, post-branch serialized access to internal peripherals |
| `0xF001_0000` | `0xFFFF_FFFF` | Remaining MMIO | `EXT_USER_MMIO` | Forwarded to external Wishbone / AXI4-Lite bridge for board-custom IP |

---

## 2. Synchronous Exception & Trap Codes (`ECAUSE[31] == 0`)

| Code | Constant (`ms32_isa_pkg.sv`) | Triggering Condition | `EPC` Value | `ETVAL` Value |
| :--- | :--- | :--- | :--- | :--- |
| `0` | `EXC_INSTR_MISALIGN` | Target PC `[1:0] != 2'b00` on branch/jump/`ERET` | Faulting jump/branch PC | Unaligned target PC |
| `1` | `EXC_INSTR_FAULT` | Bus error or unmapped address during instruction fetch | Faulting instruction PC | Fetch address |
| `2` | `EXC_ILLEGAL_INSTR` | Undefined opcode/funct11/OP_DSP_R/disabled-FPU encoding | Faulting instruction PC | Bad 32-bit word |
| `3` | `EXC_BREAKPOINT` | `BREAK` instruction or Trigger watchpoint (`DBG=0`) | Instruction PC | Trigger address / PC |
| `4` | `EXC_LOAD_MISALIGN` | `LH/LHU` (`addr[0]!=0`) or `LW` (`addr[1:0]!=0`) | Faulting load PC | Unaligned load VA |
| `5` | `EXC_LOAD_FAULT` | Bus `ERR` response on load or `BOOT_ROM` unmapped | Faulting load PC | Faulting load addr |
| `6` | `EXC_STORE_MISALIGN` | `SH` (`addr[0]!=0`) or `SW` (`addr[1:0]!=0`) | Faulting store PC | Unaligned store VA |
| `7` | `EXC_STORE_FAULT` | Store targeting read-only `BOOT_ROM` or slave `ERR` | Faulting store PC | Faulting store addr |
| `8` | `EXC_SYSCALL` | `SYSCALL` instruction execution | `SYSCALL` PC | `0` |
| `9` | `EXC_PRIV_VIOLATION` | Kernel-only CSR, `ERET`, `WFI`, `MPU.INV`, or `HALT` in `PRIV=0` | Faulting instruction PC | Faulting word |
| `10` | `EXC_MPU_FAULT` | IF or MEM access denied by 8-region hardware MPU (`MPU_CFG` latched) | Faulting instruction PC | Faulting address |
| `11` | `EXC_BUS_TIMEOUT` | External/slow bus stall exceeds `BUS_TIMEOUT_CYCLES` (`65535`) | Faulting instruction PC | Hung bus address |

---

## 3. All 58 Control and Status Registers (CSRs)

### 3.1 Architecture & Identification CSRs (`0x000..0x01B`)

| Addr | Name | Priv | Access | Reset | Bitfield Definition |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `0x000` | `isa_id` | `U` | `RO` | `0x4D530101` | `"MS"` (`0x4D53`) + major/minor `01` + patch `01` (MS32 v1.0.1) |
| `0x001` | `ext_mask` | `U` | `RO` | `0x0000003F` | Implemented extensions bitmask (+ `F` bit when `ENABLE_FPU=1`) |
| `0x002` | `vendor_id` | `U` | `RO` | `0x4E554331` | `"NUC1"` Nucleus SoC core silicon ID |
| `0x003` | `hart_id` | `U` | `RO` | `board_id_i` | Bound dynamically to physical board ID (`0` / `1`) |
| `0x010` | `psw` | `K` | `RW` | `0x00000001` | `[0]=PRIV`, `[1]=IE`, `[2]=FPU_EN`, `[3]=MPU_EN`, `[4]=AUTO_SP`, `[5]=KMPU_EN`, `[11:8]=PRIO_THRESH` |
| `0x011` | `epsw` | `K` | `RW` | `0x00000000` | Pre-trap `PSW`; atomically copied back into `PSW` by `ERET` |
| `0x012` | `epc` | `K` | `RW` | `0x00000000` | Return PC (`faulting_pc` for sync exceptions, `next_pc` for interrupts) |
| `0x013` | `ecause` | `K` | `RW` | `0x00000000` | `[31]=1` for IRQ else `0`; `[15:0]` = Exception (`0..11`) or IRQ ID (`0..31`) |
| `0x014` | `etval` | `K` | `RW` | `0x00000000` | Auxiliary trap payload (address, instruction word, etc.) |
| `0x015` | `vtbase` | `K` | `RW` | `0x00000000` | `[31:2]` aligned table base; `[1:0]=00` Direct, `[1:0]=01` Vectored (`+(16+irq)*4`) |
| `0x016` | `ksp` | `K` | `RW` | `0x00000000` | Kernel Stack shadow for `r2` (`AUTO_SP_SWAP`) |
| `0x017` | `usp` | `K` | `RW` | `0x00000000` | User Stack shadow for `r2` (`AUTO_SP_SWAP`) |
| `0x018..0x01B` | `kscratch0..3` | `K` | `RW` | `0x00000000` | 4 × 32-bit OS scratch registers |

### 3.2 CLIC, 64-bit Timer & Performance Counters (`0x030..0x057`)

| Addr | Name | Priv | Access | Bitfield Definition |
| :--- | :--- | :--- | :--- | :--- |
| `0x030` | `irq_en` | `K` | `RW` | `[31:0]` Per-line interrupt enable bitmask (`IRQ0..IRQ31`) |
| `0x031` | `irq_pend` | `K` | `RW` | `[31:0]` Pending IRQ bitmap; bit `[1]` (`IRQ_SW`) writable for OS yield |
| `0x032..0x035` | `irq_prio0..3` | `K` | `RW` | 4-bit priorities packed 8 lines/CSR (`reset = 0x1111_1111`; triggers when `prio > PRIO_THRESH`) |
| `0x03A` | `irq_ack` | `K` | `RO` | Winning enabled pending IRQ index (`0..31`), or `0xFFFFFFFF` if none |
| `0x050..0x051` | `cycle`, `cycleh` | `U` | `RO` | 64-bit monotonic core clock cycle counter |
| `0x052..0x053` | `time`, `timeh` | `U` | `RO` | 64-bit monotonic deterministic CLIC timebase |
| `0x054..0x055` | `timecmp`, `timecmph` | `K` | `RW` | Fires `IRQ0` (`IRQ_TIMER`) continuously while `TIME >= TIMECMP` |
| `0x056..0x057` | `instret`, `instreth` | `U` | `RO` | 64-bit committed instruction retirement counter |

### 3.3 Hardware MPU, DSP Accumulator, FPU & Debug/Trigger CSRs (`0x080..0x7B2`)

| Addr | Name | Priv | Access | Bitfield Definition |
| :--- | :--- | :--- | :--- | :--- |
| `0x080` | `mpu_cfg` | `K` | `RW/RO` | `[3:0]=8` (num regions); `[7:4]=fault_kind`; `[11:8]=fault_region` (latched at WB commit) |
| `0x081..0x088` | `mpu_base0..7` | `K` | `RW` | `[31:8]=BASE>>8`, `[6]=LOCK`, `[5]=CACHE`, `[4]=USER`, `[3]=X`, `[2]=W`, `[1]=R`, `[0]=EN` |
| `0x091..0x098` | `mpu_limit0..7` | `K` | `RW` | `[31:8]=LIMIT>>8` (inclusive end; frozen alongside `mpu_base[r]` if `LOCK == 1`) |
| `0x0A0..0x0A1` | `acc_lo`, `acc_hi` | `U` | `RW` | 64-bit `Zfx` DSP multiply-accumulate register (saved in 144-byte task frame) |
| `0x0A2` | `fcsr` | `U` | `RW` | `[7:5]=RM` IEEE rounding mode; `[4:0]={NV, DZ, OF, UF, NX}` sticky exception flags |
| `0x7A0..0x7A3` | `tselect`, `tdata1..3` | `K` | `RW` | `4` hardware debug address triggers (Exec / Load / Store -> `BREAKPOINT` or Debug halt). `tdata1` resets to `0x20000000` (TYPE=2, inert); writable mask `0xF0001007` (C-03) |
| `0x7B0..0x7B2` | `dcsr`, `dpc`, `dscratch` | `K` | `RW` | Debug mode control (`STEP` single-step), debug PC capture, scratch register |

---

## 4. Peripheral MMIO Register Maps (`0xF000_0000`–`0xF000_F018`)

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
| `0x10` | `RNG_CTRL` | `0x0100_0001` | `RW` | `[31:16]=0x0100`, `[1]=RESEED_RO`, `[0]=EN` |
| `0x14` | `RNG_DATA` | Dynamic | `RO/WO` | Read 32-bit whitened PRNG; write XOR-injects user entropy |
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
| `0x04` | `CLK_FREQ_HZ` | `CLK_FREQ_HZ` | `RO` | System clock frequency in Hz (`50,000,000` default) |
| `0x08` | `RESET_CAUSE` | `0x0000_0000` | `RO/W1C` | `[1:0]`: `0=POR`, `1=SOFT_RESET`, `2=WDT_RESET` (`write 1` to clear after log) |
| `0x0C` | `SOFT_RESET` | `0x0000_0000` | `WO` | Write `0x5253_5431` (`"RST1"`) to assert 4-cycle system reset |
| `0x10` | `SOC_CAPABILITY` | `SOC_CAP_WORD` | `RO` | `[31:16]="N1"`, `[10]=CRC`, `[9]=PWM`, `[8]=WDT`, `[7]=SDRAM`, `[6]=FPU`, `[5:0]=TCM_KB/4` |
| `0x14` | `UPTIME_US` | `0x0000_0000` | `RO` | Monotonic microsecond timer since POR |
| `0x18` | `RESET_SCRATCH` | `0x0000_0000` | `RW` | 32-bit retention register surviving soft & watchdog resets |

### WPRI fields and reset values (MS32 v1.0.1, C-03 / C-13)

Every reserved field of a ratified CSR reads as zero and ignores writes. Nucleus applies the masks Manuscript generates into `ms32_isa_pkg.sv`:

| CSR | Writable mask | Notes |
| :--- | :--- | :--- |
| `psw`, `epsw` | `0x00000F3F` | `[7:6]` and `[31:12]` reserved |
| `ecause` | `0x8000FFFF` | `[30:16]` reserved |
| `mpu_cfg` | `0x00010FF0` | `[3:0]` reads 8 (NUM_REGIONS) |
| `mpu_baseN` | `0xFFFFFF7F` | `[7]` reserved; `LOCK` (bit 6) freezes BASE and LIMIT until reset |
| `mpu_limitN` | `0xFFFFFF00` | |
| `tdata1` | `0xF0001007` | reset `0x20000000` |
| `vtbase` | — | `MODE` is WARL: writing 2 or 3 leaves MODE unchanged (BASE is still written) |

`impl_id` reads `0x4E550100`. The Stage-0 boot ROM reads `SYSCTRL.SOC_CAPABILITY[5:0]` (TCM_KB/4) to size the TCM at run time.
