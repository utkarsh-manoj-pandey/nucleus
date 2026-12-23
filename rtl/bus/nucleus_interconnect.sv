// =============================================================================
// Nucleus 32-bit CPU SoC - Crossbar Interconnect & Timeout Watchdog
// Arbitrates IF (Instruction), MEM (Data), and DMA0 across:
//   0x0000_0000: BOOT_ROM (16 KB)
//   0x1000_0000: TCM, banked single-port block RAM (64/96 KB)
//   0x2000_0000: EXT_SDRAM (on-chip SDRAM controller or external bus)
//   0x3000_0000: XIP_FLASH (8 MB SPI NOR XIP or external bus)
//   0xE000_0000: External FPGA Accelerator / Peripheral Window (WB / AXI4-Lite)
//   0xF000_0000: Integrated SoC MMIO, one 4 KB page per peripheral (see MMIO_PRESENT)
//
// Liveness: no bus access can hang the CPU. Every slow access (SDRAM, XIP, expansion
// bus) made by the instruction port, the data port or the DMA engine is bounded by
// BUS_TIMEOUT_CYCLES. On a timeout the expansion bridge is told to abandon the
// transfer (ext_abort_o); while a bridge is still stuck, further accesses to it fail
// immediately instead of waiting for a grant that would never come.
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef NUCLEUS_INTERCONNECT_SV
`define NUCLEUS_INTERCONNECT_SV

module nucleus_interconnect #(
  parameter int          TCM_KB             = 96,
  parameter int unsigned BUS_TIMEOUT_CYCLES = 65535,
  parameter bit          ENABLE_SDRAM       = 1'b0,
  parameter bit          EXT_XIP_OVERRIDE   = 1'b0,
  parameter logic [15:0] MMIO_PRESENT       = 16'h81FF  // bit n: page 0xF000_n000 is on-chip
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
  input  logic        dmem_kill_i,      // the granted request must have no effect (faulted/flushed)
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

  // Peripheral MMIO pages (index n = 0xF000_n000)
  output logic [15:0]       mmio_req_o,
  output logic              sim_exit_o,        // access is to SIM_EXIT (0xF000_0FFC), on page 15's strobe
  output logic              mmio_we_o,
  output logic [7:0]        mmio_off_o,
  output logic [31:0]       mmio_wdata_o,
  input  logic [15:0]       mmio_rvalid_i,
  input  logic [15:0][31:0] mmio_rdata_i,

  // External FPGA Expansion Bus (Wishbone B4 / AXI4-Lite downstream bridge)
  output logic        ext_req_valid_o,
  input  logic        ext_req_ready_i,
  output logic [31:0] ext_addr_o,
  output logic        ext_we_o,
  output logic [3:0]  ext_be_o,
  output logic [31:0] ext_wdata_o,
  output logic        ext_lock_o,
  output logic        ext_abort_o,      // pulse: the pending expansion-bus transfer timed out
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
  logic         err_is_timeout_q;   // the pending error response reports a dead bus
  logic         ext_dead_q;         // expansion bus timed out and its bridge has not recovered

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
  logic     data_ext_dead;
  always_comb begin
    data_tgt_dec = TGT_ERR;
    if (is_rom_addr(data_addr)) begin
      data_tgt_dec = bus_tgt_t'(data_we ? TGT_ERR : TGT_ROM);
    end else if (is_tcm_addr(data_addr)) begin
      data_tgt_dec = TGT_TCM;
    end else if (is_sdram_addr(data_addr)) begin
      data_tgt_dec = ENABLE_SDRAM ? TGT_SDRAM : TGT_EXT;
    end else if (is_xip_addr(data_addr)) begin
      data_tgt_dec = EXT_XIP_OVERRIDE ? TGT_EXT : TGT_XIP;
    end else if ((data_addr >= 32'hE000_0000) && (data_addr < 32'hF000_0000)) begin
      data_tgt_dec = TGT_EXT;
    end else if (data_addr >= 32'hF000_0000) begin
      // On-chip peripheral page, or a user-defined one on the expansion bus
      data_tgt_dec = bus_tgt_t'(((data_addr[31:16] == 16'hF000) && MMIO_PRESENT[data_addr[15:12]]) ? TGT_MMIO : TGT_EXT);
    end
    // The expansion bus is known dead: fail now instead of waiting for a grant
    data_ext_dead = (data_tgt_dec == TGT_EXT) && ext_dead_q && !ext_req_ready_i;
    if (data_ext_dead) data_tgt_dec = TGT_ERR;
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

  // The grant deliberately does not depend on dmem_kill_i: the core computes the kill late
  // (MPU, triggers, flush), so only the strobes below pay for it, not the stall network.
  wire data_fire = data_can_start && !(sel_dmem && dmem_kill_i);

  assign dmem_gnt_o = sel_dmem && data_can_start;
  assign dma_gnt_o  = sel_dma  && data_can_start;

  // Boot ROM contention: data read wins 1-cycle ROM port over IF
  wire data_wants_rom = data_can_start && (data_tgt_dec == TGT_ROM);

  wire if_is_rom  = is_rom_addr(imem_addr_i);
  wire if_is_tcm  = is_tcm_addr(imem_addr_i);
  wire if_is_ext  = (is_sdram_addr(imem_addr_i) && !ENABLE_SDRAM) || (is_xip_addr(imem_addr_i) && EXT_XIP_OVERRIDE);
  wire if_is_slow = (is_sdram_addr(imem_addr_i) || is_xip_addr(imem_addr_i)) &&
                    !(if_is_ext && ext_dead_q && !ext_req_ready_i);   // dead bus: error response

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
  assign rom_req_o    = (data_fire && (data_tgt_dec == TGT_ROM)) || (if_can_gnt && if_is_rom);
  assign rom_addr_o   = data_wants_rom ? data_addr : imem_addr_i;

  assign tcm_a_req_o  = if_can_gnt && if_is_tcm;
  assign tcm_a_addr_o = imem_addr_i;

  assign tcm_b_req_o   = data_fire && (data_tgt_dec == TGT_TCM);
  assign tcm_b_we_o    = data_we;
  assign tcm_b_be_o    = data_be;
  assign tcm_b_addr_o  = data_addr;
  assign tcm_b_wdata_o = data_wdata;

  // DMA write snoop to core LR/SC monitor
  assign snoop_wr_valid_o = sel_dma && data_fire && data_we;
  assign snoop_wr_addr_o  = dma_addr_i;

  // Drive MMIO Peripheral Strobes (SIM_EXIT lives in the UART page but belongs to SYSCTRL)
  wire mmio_fire   = data_fire && (data_tgt_dec == TGT_MMIO);
  wire is_sim_exit = (data_addr == SIM_EXIT_ADDR);
  always_comb begin
    mmio_req_o = 16'd0;
    mmio_req_o[is_sim_exit ? 4'd15 : data_addr[15:12]] = mmio_fire;
  end
  assign sim_exit_o         = is_sim_exit;
  assign mmio_we_o          = data_we;
  assign mmio_off_o         = data_addr[7:0];
  assign mmio_wdata_o       = data_wdata;

  // Shared Slow Targets (SDRAM, XIP, EXT) muxed between IF and Data/DMA
  wire if_starts_slow = if_can_gnt && if_is_slow;

  assign sdram_req_o   = (data_fire && (data_tgt_dec == TGT_SDRAM)) || (if_starts_slow && is_sdram_addr(imem_addr_i) && ENABLE_SDRAM);
  assign sdram_we_o    = (data_can_start && (data_tgt_dec == TGT_SDRAM)) ? data_we    : 1'b0;
  assign sdram_be_o    = (data_can_start && (data_tgt_dec == TGT_SDRAM)) ? data_be    : 4'b1111;
  assign sdram_addr_o  = (data_can_start && (data_tgt_dec == TGT_SDRAM)) ? data_addr[25:0] : imem_addr_i[25:0];
  assign sdram_wdata_o = data_wdata;

  assign xip_req_o     = (data_fire && (data_tgt_dec == TGT_XIP)) || (if_starts_slow && is_xip_addr(imem_addr_i) && !EXT_XIP_OVERRIDE);
  assign xip_we_o      = (data_can_start && (data_tgt_dec == TGT_XIP)) ? data_we : 1'b0;
  assign xip_addr_o    = (data_can_start && (data_tgt_dec == TGT_XIP)) ? data_addr[23:0] : imem_addr_i[23:0];

  assign ext_req_valid_o = (data_fire && (data_tgt_dec == TGT_EXT)) ||
                           (if_starts_slow && ((is_sdram_addr(imem_addr_i) && !ENABLE_SDRAM) || (is_xip_addr(imem_addr_i) && EXT_XIP_OVERRIDE)));
  assign ext_addr_o      = (data_can_start && (data_tgt_dec == TGT_EXT)) ? data_addr  : imem_addr_i;
  assign ext_we_o        = (data_can_start && (data_tgt_dec == TGT_EXT)) ? data_we    : 1'b0;
  assign ext_be_o        = (data_can_start && (data_tgt_dec == TGT_EXT)) ? data_be    : 4'b1111;
  assign ext_wdata_o     = data_wdata;
  assign ext_lock_o      = (data_can_start && (data_tgt_dec == TGT_EXT)) ? data_lock  : 1'b0;

  // ===========================================================================
  // Response Multiplexing & Bus Timeout Watchdog
  // ===========================================================================
  wire any_mmio_rvalid = |mmio_rvalid_i;
  logic [31:0] mmio_rdata_mux;
  always_comb begin
    mmio_rdata_mux = 32'd0;
    for (int p = 0; p < 16; p++) mmio_rdata_mux |= mmio_rdata_i[p] & {32{mmio_rvalid_i[p]}};
  end

  // A slow response is accepted only from the target the current owner is waiting for, so a
  // response that arrives after its access timed out can never complete a later access.
  typedef enum logic [1:0] { SLOW_SDRAM = 2'd0, SLOW_XIP = 2'd1, SLOW_EXT = 2'd2 } slow_tgt_t;
  slow_tgt_t slow_tgt_q;

  logic        slow_rsp_valid, slow_rsp_err;
  logic [31:0] slow_rsp_rdata;
  always_comb begin
    case (slow_tgt_q)
      SLOW_SDRAM: begin slow_rsp_valid = sdram_rvalid_i;  slow_rsp_rdata = sdram_rdata_i;   slow_rsp_err = 1'b0;          end
      SLOW_XIP:   begin slow_rsp_valid = xip_rvalid_i;    slow_rsp_rdata = xip_rdata_i;     slow_rsp_err = xip_err_i;     end
      default:    begin slow_rsp_valid = ext_rsp_valid_i; slow_rsp_rdata = ext_rsp_rdata_i; slow_rsp_err = ext_rsp_err_i; end
    endcase
  end

  // One slow access is in flight at a time (instruction port or data/DMA), so one counter
  wire slow_active     = if_slow_active_q || slow_busy_by_data;
  wire timeout_expired = slow_active && (timeout_cnt_q == 16'd0) && !slow_rsp_valid;
  assign ext_abort_o   = timeout_expired && (slow_tgt_q == SLOW_EXT);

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
          if (slow_rsp_valid) begin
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
          data_rsp_valid   = err_rsp_q;
          data_rsp_err     = err_rsp_q;
          data_rsp_timeout = err_rsp_q && err_is_timeout_q;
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
      end else if (timeout_expired && slow_owner_is_if_q) begin
        imem_rvalid_o = 1'b1;
        imem_err_o    = 1'b1;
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
      err_is_timeout_q   <= 1'b0;
      ext_dead_q         <= 1'b0;
      slow_tgt_q         <= SLOW_SDRAM;
    end else begin
      err_rsp_q <= 1'b0;

      // Bounded wait for whichever slow access is in flight
      if (if_starts_slow || (data_fire && data_needs_slow)) begin
        timeout_cnt_q <= 16'(BUS_TIMEOUT_CYCLES);
      end else if (timeout_cnt_q != 16'd0) begin
        timeout_cnt_q <= timeout_cnt_q - 16'd1;
      end
      if (ext_abort_o)          ext_dead_q <= 1'b1;
      else if (ext_req_ready_i) ext_dead_q <= 1'b0;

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
          slow_tgt_q         <= slow_tgt_t'(is_sdram_addr(imem_addr_i) ? (ENABLE_SDRAM     ? SLOW_SDRAM : SLOW_EXT)
                                                           : (EXT_XIP_OVERRIDE ? SLOW_EXT   : SLOW_XIP));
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
      if (data_fire) begin
        data_owner_q <= data_master_t'(sel_dmem ? M_DMEM : M_DMA);
        data_tgt_q   <= data_tgt_dec;
        if (data_needs_slow) begin
          slow_owner_is_if_q <= 1'b0;
          slow_tgt_q         <= slow_tgt_t'((data_tgt_dec == TGT_SDRAM) ? SLOW_SDRAM :
                                (data_tgt_dec == TGT_XIP)   ? SLOW_XIP   : SLOW_EXT);
        end
        if (data_tgt_dec == TGT_ERR) begin
          err_rsp_q        <= 1'b1;
          err_is_timeout_q <= data_ext_dead;
        end
      end else if (data_rsp_valid) begin
        data_owner_q <= M_NONE;
        data_tgt_q   <= TGT_NONE;
      end
    end
  end

endmodule

`endif // NUCLEUS_INTERCONNECT_SV
