// =============================================================================
// Nucleus 32-bit CPU SoC - SYSCTRL & Simulation Exit (0xF000_F000 / 0xF000_0FFC)
// Exposes BOARD_ID, CLK_FREQ_HZ, RESET_CAUSE (POR/SOFT/WDT/DEBUG), SOFT_RESET,
// SOC_CAPABILITY, UPTIME_US monotonic microsecond counter, retention SCRATCH,
// DEBUG_CTRL (0x1C: [0] LOCK, sticky until power-on reset; [1] session open, read-only)
// and PERIPH_MAP (0x20: bit n = MMIO page 0xF000_n000 is on-chip)
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef PERIPH_SYSCTRL_SV
`define PERIPH_SYSCTRL_SV

module periph_sysctrl #(
  parameter int unsigned CLK_FREQ_HZ  = 50_000_000,
  parameter int          TCM_KB       = 96,
  parameter bit          ENABLE_FPU   = 1'b0,
  parameter bit          ENABLE_SDRAM = 1'b0,
  parameter bit          ENABLE_DEBUG = 1'b1,
  parameter bit          ENABLE_ICACHE = 1'b1,
  parameter logic [15:0] MMIO_PRESENT = 16'h81FF
) (
  input  logic        clk_i,
  input  logic        rst_por_ni,
  input  logic [7:0]  board_id_i,
  input  logic        wdt_reset_req_i,
  input  logic        dbg_reset_req_i,
  input  logic        dbg_session_i,
  output logic        dbg_lock_o,

  // SYSCTRL MMIO (0xF000_F000) + SIM_EXIT (0xF000_0FFC)
  input  logic        req_i,
  input  logic        we_i,
  input  logic        is_sim_exit_i,
  input  logic [7:0]  addr_off_i,
  input  logic [31:0] wdata_i,
  output logic        rvalid_o,
  output logic [31:0] rdata_o,

  output logic        soft_reset_req_o,
  output logic        sim_exit_valid_o,
  output logic [31:0] sim_exit_code_o
);

  localparam logic [31:0] SOFT_RESET_MAGIC = 32'h5253_5431; // "RST1"
  localparam int unsigned CYCLES_PER_US    = (CLK_FREQ_HZ >= 1_000_000) ? (CLK_FREQ_HZ / 1_000_000) : 1;

  // Capability Word: [31:24]="N", [23:16]="1", [12]=I-cache, [11]=debug link, [10]=CRC, [9]=PWM, [8]=WDT, [7]=SDRAM, [6]=FPU, [5:0]=TCM_KB/4
  localparam logic [31:0] SOC_CAP_WORD = {
    8'h4E,
    8'h31,
    3'd0,
    ENABLE_ICACHE,
    ENABLE_DEBUG,
    1'b1,
    1'b1,
    1'b1,
    ENABLE_SDRAM,
    ENABLE_FPU,
    6'(TCM_KB / 4)
  };

  logic [1:0]  reset_cause_q;
  logic [2:0]  soft_rst_cnt_q;
  logic [31:0] us_div_cnt_q, uptime_us_q, scratch_q;
  logic        wdt_req_d_q, dbg_lock_q;

  assign soft_reset_req_o = (soft_rst_cnt_q != 3'd0);
  assign dbg_lock_o       = dbg_lock_q || !ENABLE_DEBUG;

  always_ff @(posedge clk_i or negedge rst_por_ni) begin
    if (!rst_por_ni) begin
      reset_cause_q    <= 2'd0;
      soft_rst_cnt_q   <= 3'd0;
      us_div_cnt_q     <= 32'd0;
      uptime_us_q      <= 32'd0;
      scratch_q        <= 32'd0;
      wdt_req_d_q      <= 1'b0;
      dbg_lock_q       <= 1'b0;
      rvalid_o         <= 1'b0;
      rdata_o          <= 32'd0;
      sim_exit_valid_o <= 1'b0;
      sim_exit_code_o  <= 32'd0;
    end else begin
      rvalid_o    <= req_i;
      wdt_req_d_q <= wdt_reset_req_i;

      if (soft_rst_cnt_q != 3'd0) begin
        soft_rst_cnt_q <= soft_rst_cnt_q - 3'd1;
      end

      if (wdt_reset_req_i && !wdt_req_d_q) begin
        reset_cause_q  <= 2'd2; // Watchdog hardware reset cause (persists across reset pulse)
        soft_rst_cnt_q <= 3'd4; // Clean glitch-free 4-cycle system reset pulse
      end

      if (dbg_reset_req_i) begin
        reset_cause_q  <= 2'd3; // Reset requested over the debug link
        soft_rst_cnt_q <= 3'd4;
      end

      // Microsecond uptime counter
      if (us_div_cnt_q >= (CYCLES_PER_US - 1)) begin
        us_div_cnt_q <= 32'd0;
        uptime_us_q  <= uptime_us_q + 32'd1;
      end else begin
        us_div_cnt_q <= us_div_cnt_q + 32'd1;
      end

      if (req_i && !we_i && !is_sim_exit_i) begin
        case (addr_off_i)
          8'h00: rdata_o <= {24'd0, board_id_i};
          8'h04: rdata_o <= CLK_FREQ_HZ[31:0];
          8'h08: rdata_o <= {30'd0, reset_cause_q};
          8'h0C: rdata_o <= 32'd0;
          8'h10: rdata_o <= SOC_CAP_WORD;
          8'h14: rdata_o <= uptime_us_q;
          8'h18: rdata_o <= scratch_q;
          8'h1C: rdata_o <= {29'd0, ENABLE_DEBUG, dbg_session_i, dbg_lock_o};
          8'h20: rdata_o <= {16'd0, MMIO_PRESENT};
          default: rdata_o <= 32'd0;
        endcase
      end else if (req_i && !we_i && is_sim_exit_i) begin
        rdata_o <= sim_exit_code_o;
      end

      if (req_i && we_i) begin
        if (is_sim_exit_i) begin
          sim_exit_valid_o <= 1'b1;
          sim_exit_code_o  <= wdata_i;
        end else if (addr_off_i == 8'h08 && wdata_i[0]) begin
          reset_cause_q <= 2'd0; // Allow firmware to clear cause after telemetry log
        end else if ((addr_off_i == 8'h0C) && (wdata_i == SOFT_RESET_MAGIC)) begin
          reset_cause_q  <= 2'd1;
          soft_rst_cnt_q <= 3'd4;
        end else if (addr_off_i == 8'h18) begin
          scratch_q <= wdata_i;
        end else if ((addr_off_i == 8'h1C) && wdata_i[0]) begin
          dbg_lock_q <= 1'b1;       // one-way: only a power-on reset clears it
        end
      end
    end
  end

endmodule

`endif // PERIPH_SYSCTRL_SV
