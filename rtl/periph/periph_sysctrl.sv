// =============================================================================
// Nucleus 32-bit CPU SoC - SYSCTRL & Simulation Exit (0xF000_F000 / 0xF000_0FFC)
// Exposes BOARD_ID, CLK_FREQ_HZ, RESET_CAUSE (POR/SOFT/WDT), SOFT_RESET,
// SOC_CAPABILITY, UPTIME_US monotonic microsecond counter, & retention SCRATCH
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef PERIPH_SYSCTRL_SV
`define PERIPH_SYSCTRL_SV

module periph_sysctrl #(
  parameter int unsigned CLK_FREQ_HZ  = 50_000_000,
  parameter int          TCM_KB       = 96,
  parameter bit          ENABLE_FPU   = 1'b0,
  parameter bit          ENABLE_SDRAM = 1'b0
) (
  input  logic        clk_i,
  input  logic        rst_por_ni,
  input  logic [7:0]  board_id_i,
  input  logic        wdt_reset_req_i,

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

  // Capability Word: [31:24]="N", [23:16]="1", [10]=CRC, [9]=PWM, [8]=WDT, [7]=SDRAM, [6]=FPU, [5:0]=TCM_KB/4
  localparam logic [31:0] SOC_CAP_WORD = {
    8'h4E,
    8'h31,
    5'd0,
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
  logic        wdt_req_d_q;

  assign soft_reset_req_o = (soft_rst_cnt_q != 3'd0);

  always_ff @(posedge clk_i or negedge rst_por_ni) begin
    if (!rst_por_ni) begin
      reset_cause_q    <= 2'd0;
      soft_rst_cnt_q   <= 3'd0;
      us_div_cnt_q     <= 32'd0;
      uptime_us_q      <= 32'd0;
      scratch_q        <= 32'd0;
      wdt_req_d_q      <= 1'b0;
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
        end
      end
    end
  end

endmodule

`endif // PERIPH_SYSCTRL_SV
