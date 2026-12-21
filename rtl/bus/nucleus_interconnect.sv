// =============================================================================
// Nucleus 32-bit CPU SoC - Crossbar Interconnect & Timeout Watchdog
// Arbitrates IF (Instruction), MEM (Data), and DMA0 across:
//   0x0000_0000: BOOT_ROM (16 KB)
//   0x1000_0000: ITCM/DTCM True Dual-Port B-SRAM (64/96 KB)
//   0x2000_0000: EXT_SDRAM (on-chip SDRAM controller or external bus)
//   0x3000_0000: XIP_FLASH (8 MB SPI NOR XIP or external bus)
//   0xE000_0000: External FPGA Accelerator / Peripheral Window (WB / AXI4-Lite)
//   0xF000_0000: Integrated SoC MMIO (UART0, GPIO, SPI0, I2C0, DMA0, HIL, SYSCTRL)
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef NUCLEUS_INTERCONNECT_SV
`define NUCLEUS_INTERCONNECT_SV

module nucleus_interconnect #(
  parameter int          TCM_KB             = 96,
  parameter int unsigned BUS_TIMEOUT_CYCLES = 65535,
  parameter bit          ENABLE_SDRAM       = 1'b0,
  parameter bit          EXT_XIP_OVERRIDE   = 1'b0
) (
  input  logic        clk_i,
  input  logic        rst_ni,

  // CPU Instruction Port (IF)
  input  logic        imem_req_i,
  input  logic [31:0] imem_addr_i,
  output logic        imem_gnt_o,
  output logic        imem_rvalid_o,
  output logic [31:0] imem_rdata_o,
  output logic        imem_err_o,

  // CPU Data Port (MEM)
  input  logic        dmem_req_i,
  input  logic [31:0] dmem_addr_i,
  input  logic        dmem_we_i,
  input  logic [3:0]  dmem_be_i,
  input  logic [31:0] dmem_wdata_i,
  input  logic        dmem_lock_i,
  output logic        dmem_gnt_o,
  output logic        dmem_rvalid_o,
  output logic [31:0] dmem_rdata_o,
  output logic        dmem_err_o,
  output logic        dmem_timeout_o,

  // DMA0 Bus Master Port
  input  logic        dma_req_i,
  input  logic [31:0] dma_addr_i,
  input  logic        dma_we_i,
  input  logic [3:0]  dma_be_i,
  input  logic [31:0] dma_wdata_i,
  output logic        dma_gnt_o,
  output logic        dma_rvalid_o,
  output logic [31:0] dma_rdata_o,
  output logic        dma_err_o,

  // Snoop back to CPU core on DMA write
  output logic        snoop_wr_valid_o,
  output logic [31:0] snoop_wr_addr_o,

  // BOOT_ROM Port
  output logic        rom_req_o,
  output logic [31:0] rom_addr_o,
  input  logic        rom_rvalid_i,
  input  logic [31:0] rom_rdata_i,

  // ITCM/DTCM True Dual-Port RAM
  output logic        tcm_a_req_o,
  output logic [31:0] tcm_a_addr_o,
  input  logic        tcm_a_rvalid_i,
  input  logic [31:0] tcm_a_rdata_i,

  output logic        tcm_b_req_o,
  output logic        tcm_b_we_o,
  output logic [3:0]  tcm_b_be_o,
  output logic [31:0] tcm_b_addr_o,
  output logic [31:0] tcm_b_wdata_o,
  input  logic        tcm_b_rvalid_i,
  input  logic [31:0] tcm_b_rdata_i,

  // SDRAM Controller Port (0x2000_0000 when ENABLE_SDRAM=1)
  output logic        sdram_req_o,
  output logic        sdram_we_o,
  output logic [3:0]  sdram_be_o,
  output logic [25:0] sdram_addr_o,
  output logic [31:0] sdram_wdata_o,
  input  logic        sdram_gnt_i,
  input  logic        sdram_rvalid_i,
  input  logic [31:0] sdram_rdata_i,

  // SPI0 XIP Flash Read Port (0x3000_0000)
  output logic        xip_req_o,
  output logic        xip_we_o,
  output logic [23:0] xip_addr_o,
  input  logic        xip_gnt_i,
  input  logic        xip_rvalid_i,
  input  logic [31:0] xip_rdata_i,
  input  logic        xip_err_i,

  // Peripheral MMIO Decode Strobes (0xF000_xxxx)
  output logic        uart_req_o,
  output logic        gpio_req_o,
  output logic        spi_req_o,
  output logic        i2c_req_o,
  output logic        dma_mmio_req_o,
  output logic        wdt_req_o,
  output logic        pwm_req_o,
  output logic        crc_req_o,
  output logic        hil_req_o,
  output logic        sysctrl_req_o,
  output logic        sysctrl_sim_exit_o,
  output logic        mmio_we_o,
  output logic [7:0]  mmio_off_o,
  output logic [31:0] mmio_wdata_o,

  input  logic        uart_rvalid_i,     input logic [31:0] uart_rdata_i,
  input  logic        gpio_rvalid_i,     input logic [31:0] gpio_rdata_i,
  input  logic        spi_rvalid_i,      input logic [31:0] spi_rdata_i,
  input  logic        i2c_rvalid_i,      input logic [31:0] i2c_rdata_i,
  input  logic        dma_mmio_rvalid_i, input logic [31:0] dma_mmio_rdata_i,
  input  logic        wdt_rvalid_i,      input logic [31:0] wdt_rdata_i,
  input  logic        pwm_rvalid_i,      input logic [31:0] pwm_rdata_i,
  input  logic        crc_rvalid_i,      input logic [31:0] crc_rdata_i,
  input  logic        hil_rvalid_i,      input logic [31:0] hil_rdata_i,
  input  logic        sysctrl_rvalid_i,  input logic [31:0] sysctrl_rdata_i,

  // External FPGA Expansion Bus (Wishbone B4 / AXI4-Lite downstream bridge)
  output logic        ext_req_valid_o,
  input  logic        ext_req_ready_i,
  output logic [31:0] ext_addr_o,
  output logic        ext_we_o,
  output logic [3:0]  ext_be_o,
  output logic [31:0] ext_wdata_o,
  output logic        ext_lock_o,
  input  logic        ext_rsp_valid_i,
  input  logic [31:0] ext_rsp_rdata_i,
  input  logic        ext_rsp_err_i
);
  import ms32_isa_pkg::*;

  localparam logic [31:0] TCM_END_ADDR = 32'h1000_0000 + (TCM_KB * 1024);

  function automatic logic is_rom_addr(input logic [31:0] a);
    logic _unused_lo;
    _unused_lo  = |a[15:0];
    is_rom_addr = (a[31:16] == 16'h0000);
  endfunction

  function automatic logic is_tcm_addr(input logic [31:0] a);
    is_tcm_addr = (a >= 32'h1000_0000) && (a < TCM_END_ADDR);
  endfunction

  function automatic logic is_sdram_addr(input logic [31:0] a);
    is_sdram_addr = (a >= 32'h2000_0000) && (a < 32'h2400_0000);
  endfunction

  function automatic logic is_xip_addr(input logic [31:0] a);
    is_xip_addr = (a >= 32'h3000_0000) && (a < 32'h3080_0000);
  endfunction

  // ===========================================================================
  // Instruction Fetch (IF) Routing: Dedicated ITCM Port A, Shared ROM/Slow Bus
  // ===========================================================================
  typedef enum logic [1:0] {
    IF_SRC_NONE = 2'd0,
    IF_SRC_ROM  = 2'd1,
    IF_SRC_TCM  = 2'd2,
    IF_SRC_SLOW = 2'd3
  } if_src_t;

  if_src_t if_pending_q;
  logic    if_err_pend_q;
  logic    if_slow_active_q;

  // Data master arbitration state
  typedef enum logic [1:0] {
    M_NONE = 2'd0,
    M_DMEM = 2'd1,
    M_DMA  = 2'd2
  } data_master_t;

  typedef enum logic [2:0] {
    TGT_NONE    = 3'd0,
    TGT_ROM     = 3'd1,
    TGT_TCM     = 3'd2,
    TGT_SDRAM   = 3'd3,
    TGT_XIP     = 3'd4,
    TGT_MMIO    = 3'd5,
    TGT_EXT     = 3'd6,
    TGT_ERR     = 3'd7
  } bus_tgt_t;

  data_master_t data_owner_q;
  bus_tgt_t     data_tgt_q;
  logic         slow_owner_is_if_q;
  logic [15:0]  timeout_cnt_q;
  logic         err_rsp_q;

  // Selected data request (DMEM priority over DMA; dmem_lock_i freezes DMA during AMO)
  wire        data_bus_idle = (data_owner_q == M_NONE);
  wire        sel_dmem      = data_bus_idle && dmem_req_i;
  wire        sel_dma       = data_bus_idle && !dmem_req_i && !dmem_lock_i && dma_req_i;
  wire        data_req_any  = sel_dmem || sel_dma;
  wire [31:0] data_addr     = sel_dmem ? dmem_addr_i  : dma_addr_i;
  wire        data_we       = sel_dmem ? dmem_we_i    : dma_we_i;
  wire [3:0]  data_be       = sel_dmem ? dmem_be_i    : dma_be_i;
  wire [31:0] data_wdata    = sel_dmem ? dmem_wdata_i : dma_wdata_i;
  wire        data_lock     = sel_dmem ? dmem_lock_i  : 1'b0;

  // Decode data target
  bus_tgt_t data_tgt_dec;
  always_comb begin
    data_tgt_dec = TGT_ERR;
    if (is_rom_addr(data_addr)) begin
      data_tgt_dec = data_we ? TGT_ERR : TGT_ROM;
    end else if (is_tcm_addr(data_addr)) begin
      data_tgt_dec = TGT_TCM;
    end else if (is_sdram_addr(data_addr)) begin
      data_tgt_dec = ENABLE_SDRAM ? TGT_SDRAM : TGT_EXT;
    end else if (is_xip_addr(data_addr)) begin
      data_tgt_dec = EXT_XIP_OVERRIDE ? TGT_EXT : TGT_XIP;
    end else if ((data_addr >= 32'hE000_0000) && (data_addr < 32'hF000_0000)) begin
      data_tgt_dec = TGT_EXT;
    end else if (data_addr >= 32'hF000_0000) begin
      if (data_addr == SIM_EXIT_ADDR ||
          (data_addr[31:12] == 20'hF0000) ||
          (data_addr[31:12] == 20'hF0001) ||
          (data_addr[31:12] == 20'hF0002) ||
          (data_addr[31:12] == 20'hF0003) ||
          (data_addr[31:12] == 20'hF0004) ||
          (data_addr[31:12] == 20'hF0005) ||
          (data_addr[31:12] == 20'hF0006) ||
          (data_addr[31:12] == 20'hF0007) ||
          (data_addr[31:12] == 20'hF0008) ||
          (data_addr[31:12] == 20'hF000F)) begin
        data_tgt_dec = TGT_MMIO;
      end else begin
        data_tgt_dec = TGT_EXT; // User-defined FPGA peripherals on 0xF001_xxxx+
      end
    end
  end

  // Data/DMA grants
  wire slow_busy_by_if   = if_slow_active_q;
  wire slow_busy_by_data = (data_owner_q != M_NONE) &&
                           ((data_tgt_q == TGT_SDRAM) || (data_tgt_q == TGT_XIP) || (data_tgt_q == TGT_EXT));
  wire data_needs_slow = (data_tgt_dec == TGT_SDRAM) || (data_tgt_dec == TGT_XIP) || (data_tgt_dec == TGT_EXT);
  wire data_can_start  = data_req_any && !(data_needs_slow && slow_busy_by_if) &&
                         !((data_tgt_dec == TGT_SDRAM) && !sdram_gnt_i) &&
                         !((data_tgt_dec == TGT_XIP)   && !xip_gnt_i) &&
                         !((data_tgt_dec == TGT_EXT)   && !ext_req_ready_i);

  assign dmem_gnt_o = sel_dmem && data_can_start;
  assign dma_gnt_o  = sel_dma  && data_can_start;

  // Boot ROM contention: data read wins 1-cycle ROM port over IF
  wire data_wants_rom = data_can_start && (data_tgt_dec == TGT_ROM);

  wire if_is_rom  = is_rom_addr(imem_addr_i);
  wire if_is_tcm  = is_tcm_addr(imem_addr_i);
  wire if_is_slow = is_sdram_addr(imem_addr_i) || is_xip_addr(imem_addr_i);

  wire if_slow_ready = is_sdram_addr(imem_addr_i) ? (ENABLE_SDRAM ? sdram_gnt_i : ext_req_ready_i) :
                       (EXT_XIP_OVERRIDE ? ext_req_ready_i : xip_gnt_i);

  // Banked TCM: fetch and data proceed in parallel unless they hit the same 32 KB
  // bank in the same cycle; then data wins and the fetch retries next cycle.
  wire data_wants_tcm = data_can_start && (data_tgt_dec == TGT_TCM);
  wire tcm_bank_clash = data_wants_tcm && (imem_addr_i[16:15] == data_addr[16:15]);

  wire if_can_gnt = imem_req_i && !if_slow_active_q && (
                      if_is_tcm ? !tcm_bank_clash :
                      if_is_rom ? !data_wants_rom :
                      if_is_slow ? (!data_can_start && !slow_busy_by_data && !slow_busy_by_if && if_slow_ready) :
                      1'b1 // Unmapped IF addr -> immediate error rsp next cycle
                    );

  assign imem_gnt_o = if_can_gnt;

  // Drive ROM & TCM ports
  assign rom_req_o    = data_wants_rom || (if_can_gnt && if_is_rom);
  assign rom_addr_o   = data_wants_rom ? data_addr : imem_addr_i;

  assign tcm_a_req_o  = if_can_gnt && if_is_tcm;
  assign tcm_a_addr_o = imem_addr_i;

  assign tcm_b_req_o   = data_can_start && (data_tgt_dec == TGT_TCM);
  assign tcm_b_we_o    = data_we;
  assign tcm_b_be_o    = data_be;
  assign tcm_b_addr_o  = data_addr;
  assign tcm_b_wdata_o = data_wdata;

  // DMA write snoop to core LR/SC monitor
  assign snoop_wr_valid_o = sel_dma && data_can_start && data_we;
  assign snoop_wr_addr_o  = dma_addr_i;

  // Drive MMIO Peripheral Strobes
  wire mmio_fire = data_can_start && (data_tgt_dec == TGT_MMIO);
  assign uart_req_o         = mmio_fire && (data_addr[31:12] == 20'hF0000) && (data_addr != SIM_EXIT_ADDR);
  assign gpio_req_o         = mmio_fire && (data_addr[31:12] == 20'hF0001);
  assign spi_req_o          = mmio_fire && (data_addr[31:12] == 20'hF0002);
  assign i2c_req_o          = mmio_fire && (data_addr[31:12] == 20'hF0003);
  assign dma_mmio_req_o     = mmio_fire && (data_addr[31:12] == 20'hF0004);
  assign wdt_req_o          = mmio_fire && (data_addr[31:12] == 20'hF0005);
  assign pwm_req_o          = mmio_fire && (data_addr[31:12] == 20'hF0006);
  assign crc_req_o          = mmio_fire && (data_addr[31:12] == 20'hF0007);
  assign hil_req_o          = mmio_fire && (data_addr[31:12] == 20'hF0008);
  assign sysctrl_sim_exit_o = mmio_fire && (data_addr == SIM_EXIT_ADDR);
  assign sysctrl_req_o      = mmio_fire && ((data_addr[31:12] == 20'hF000F) || (data_addr == SIM_EXIT_ADDR));
  assign mmio_we_o          = data_we;
  assign mmio_off_o         = data_addr[7:0];
  assign mmio_wdata_o       = data_wdata;

  // Shared Slow Targets (SDRAM, XIP, EXT) muxed between IF and Data/DMA
  wire if_starts_slow = if_can_gnt && if_is_slow;

  assign sdram_req_o   = (data_can_start && (data_tgt_dec == TGT_SDRAM)) || (if_starts_slow && is_sdram_addr(imem_addr_i) && ENABLE_SDRAM);
  assign sdram_we_o    = (data_can_start && (data_tgt_dec == TGT_SDRAM)) ? data_we    : 1'b0;
  assign sdram_be_o    = (data_can_start && (data_tgt_dec == TGT_SDRAM)) ? data_be    : 4'b1111;
  assign sdram_addr_o  = (data_can_start && (data_tgt_dec == TGT_SDRAM)) ? data_addr[25:0] : imem_addr_i[25:0];
  assign sdram_wdata_o = data_wdata;

  assign xip_req_o     = (data_can_start && (data_tgt_dec == TGT_XIP)) || (if_starts_slow && is_xip_addr(imem_addr_i) && !EXT_XIP_OVERRIDE);
  assign xip_we_o      = (data_can_start && (data_tgt_dec == TGT_XIP)) ? data_we : 1'b0;
  assign xip_addr_o    = (data_can_start && (data_tgt_dec == TGT_XIP)) ? data_addr[23:0] : imem_addr_i[23:0];

  assign ext_req_valid_o = (data_can_start && (data_tgt_dec == TGT_EXT)) ||
                           (if_starts_slow && ((is_sdram_addr(imem_addr_i) && !ENABLE_SDRAM) || (is_xip_addr(imem_addr_i) && EXT_XIP_OVERRIDE)));
  assign ext_addr_o      = (data_can_start && (data_tgt_dec == TGT_EXT)) ? data_addr  : imem_addr_i;
  assign ext_we_o        = (data_can_start && (data_tgt_dec == TGT_EXT)) ? data_we    : 1'b0;
  assign ext_be_o        = (data_can_start && (data_tgt_dec == TGT_EXT)) ? data_be    : 4'b1111;
  assign ext_wdata_o     = data_wdata;
  assign ext_lock_o      = (data_can_start && (data_tgt_dec == TGT_EXT)) ? data_lock  : 1'b0;

  // ===========================================================================
  // Response Multiplexing & Bus Timeout Watchdog
  // ===========================================================================
  wire any_mmio_rvalid = uart_rvalid_i | gpio_rvalid_i | spi_rvalid_i | i2c_rvalid_i |
                         dma_mmio_rvalid_i | wdt_rvalid_i | pwm_rvalid_i | crc_rvalid_i |
                         hil_rvalid_i | sysctrl_rvalid_i;

  wire [31:0] mmio_rdata_mux =
    uart_rvalid_i     ? uart_rdata_i     :
    gpio_rvalid_i     ? gpio_rdata_i     :
    spi_rvalid_i      ? spi_rdata_i      :
    i2c_rvalid_i      ? i2c_rdata_i      :
    dma_mmio_rvalid_i ? dma_mmio_rdata_i :
    wdt_rvalid_i      ? wdt_rdata_i      :
    pwm_rvalid_i      ? pwm_rdata_i      :
    crc_rvalid_i      ? crc_rdata_i      :
    hil_rvalid_i      ? hil_rdata_i      :
    sysctrl_rvalid_i  ? sysctrl_rdata_i  : 32'd0;

  wire slow_rsp_valid = sdram_rvalid_i | xip_rvalid_i | ext_rsp_valid_i;
  wire [31:0] slow_rsp_rdata = sdram_rvalid_i ? sdram_rdata_i :
                               xip_rvalid_i   ? xip_rdata_i   : ext_rsp_rdata_i;
  wire slow_rsp_err   = (xip_rvalid_i && xip_err_i) || (ext_rsp_valid_i && ext_rsp_err_i);

  wire timeout_expired = (data_owner_q != M_NONE) &&
                         (data_tgt_q == TGT_SDRAM || data_tgt_q == TGT_XIP || data_tgt_q == TGT_EXT) &&
                         (timeout_cnt_q == 16'd0);

  logic        data_rsp_valid, data_rsp_err, data_rsp_timeout;
  logic [31:0] data_rsp_rdata;

  always_comb begin
    data_rsp_valid   = 1'b0;
    data_rsp_err     = 1'b0;
    data_rsp_timeout = 1'b0;
    data_rsp_rdata   = 32'd0;

    if (data_owner_q != M_NONE) begin
      case (data_tgt_q)
        TGT_ROM: begin
          data_rsp_valid = rom_rvalid_i;
          data_rsp_rdata = rom_rdata_i;
        end
        TGT_TCM: begin
          data_rsp_valid = tcm_b_rvalid_i;
          data_rsp_rdata = tcm_b_rdata_i;
        end
        TGT_MMIO: begin
          data_rsp_valid = any_mmio_rvalid;
          data_rsp_rdata = mmio_rdata_mux;
        end
        TGT_SDRAM, TGT_XIP, TGT_EXT: begin
          if (slow_rsp_valid && !slow_owner_is_if_q) begin
            data_rsp_valid = 1'b1;
            data_rsp_rdata = slow_rsp_rdata;
            data_rsp_err   = slow_rsp_err;
          end else if (timeout_expired) begin
            data_rsp_valid   = 1'b1;
            data_rsp_err     = 1'b1;
            data_rsp_timeout = 1'b1;
          end
        end
        TGT_ERR: begin
          data_rsp_valid = err_rsp_q;
          data_rsp_err   = err_rsp_q;
        end
        default: ;
      endcase
    end
  end

  assign dmem_rvalid_o  = (data_owner_q == M_DMEM) && data_rsp_valid;
  assign dmem_rdata_o   = data_rsp_rdata;
  assign dmem_err_o     = (data_owner_q == M_DMEM) && data_rsp_err;
  assign dmem_timeout_o = (data_owner_q == M_DMEM) && data_rsp_timeout;

  assign dma_rvalid_o   = (data_owner_q == M_DMA) && data_rsp_valid;
  assign dma_rdata_o    = data_rsp_rdata;
  assign dma_err_o      = (data_owner_q == M_DMA) && data_rsp_err;

  // IF Response
  always_comb begin
    imem_rvalid_o = 1'b0;
    imem_rdata_o  = 32'd0;
    imem_err_o    = 1'b0;

    if (if_pending_q == IF_SRC_TCM) begin
      imem_rvalid_o = tcm_a_rvalid_i;
      imem_rdata_o  = tcm_a_rdata_i;
    end else if (if_pending_q == IF_SRC_ROM) begin
      imem_rvalid_o = rom_rvalid_i;
      imem_rdata_o  = rom_rdata_i;
    end else if (if_pending_q == IF_SRC_SLOW) begin
      if (if_err_pend_q) begin
        imem_rvalid_o = 1'b1;
        imem_err_o    = 1'b1;
      end else if (slow_rsp_valid && slow_owner_is_if_q) begin
        imem_rvalid_o = 1'b1;
        imem_rdata_o  = slow_rsp_rdata;
        imem_err_o    = slow_rsp_err;
      end
    end
  end

  // Sequential Arbitrator State
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      if_pending_q       <= IF_SRC_NONE;
      if_err_pend_q      <= 1'b0;
      if_slow_active_q   <= 1'b0;
      data_owner_q       <= M_NONE;
      data_tgt_q         <= TGT_NONE;
      slow_owner_is_if_q <= 1'b0;
      timeout_cnt_q      <= 16'(BUS_TIMEOUT_CYCLES);
      err_rsp_q          <= 1'b0;
    end else begin
      err_rsp_q <= 1'b0;

      // IF state tracking
      if (if_can_gnt) begin
        if (if_is_tcm) begin
          if_pending_q     <= IF_SRC_TCM;
          if_err_pend_q    <= 1'b0;
          if_slow_active_q <= 1'b0;
        end else if (if_is_rom) begin
          if_pending_q     <= IF_SRC_ROM;
          if_err_pend_q    <= 1'b0;
          if_slow_active_q <= 1'b0;
        end else if (if_is_slow) begin
          if_pending_q       <= IF_SRC_SLOW;
          if_err_pend_q      <= 1'b0;
          if_slow_active_q   <= 1'b1;
          slow_owner_is_if_q <= 1'b1;
        end else begin
          if_pending_q     <= IF_SRC_SLOW;
          if_err_pend_q    <= 1'b1;
          if_slow_active_q <= 1'b0;
        end
      end else if (imem_rvalid_o) begin
        if_pending_q     <= IF_SRC_NONE;
        if_err_pend_q    <= 1'b0;
        if_slow_active_q <= 1'b0;
      end

      // Data / DMA tracking
      if (data_can_start) begin
        data_owner_q <= sel_dmem ? M_DMEM : M_DMA;
        data_tgt_q   <= data_tgt_dec;
        if (data_needs_slow) begin
          slow_owner_is_if_q <= 1'b0;
        end
        if (data_tgt_dec == TGT_ERR) begin
          err_rsp_q <= 1'b1;
        end
        timeout_cnt_q <= 16'(BUS_TIMEOUT_CYCLES);
      end else if (data_rsp_valid) begin
        data_owner_q <= M_NONE;
        data_tgt_q   <= TGT_NONE;
      end else if (data_owner_q != M_NONE) begin
        if (timeout_cnt_q != 16'd0) begin
          timeout_cnt_q <= timeout_cnt_q - 16'd1;
        end
      end
    end
  end

endmodule

`endif // NUCLEUS_INTERCONNECT_SV
