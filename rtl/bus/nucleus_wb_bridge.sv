// =============================================================================
// Nucleus 32-bit CPU SoC - FPGA-Agnostic Wishbone B4 Master Bridge
// Enables seamless drop-in on Lattice, Xilinx, Intel, Gowin, FuseSoC & LiteX
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef NUCLEUS_WB_BRIDGE_SV
`define NUCLEUS_WB_BRIDGE_SV

module nucleus_wb_bridge (
  input  logic        clk_i,
  input  logic        rst_ni,

  // Native Nucleus Bus Port
  input  logic        req_valid_i,
  output logic        req_ready_o,
  input  logic [31:0] addr_i,
  input  logic        we_i,
  input  logic [3:0]  be_i,
  input  logic [31:0] wdata_i,
  input  logic        lock_i,
  input  logic        abort_i,       // the interconnect gave up on the pending transfer
  output logic        rsp_valid_o,
  output logic [31:0] rsp_rdata_o,
  output logic        rsp_err_o,

  // Standard Wishbone B4 Master Interface
  output logic        wb_cyc_o,
  output logic        wb_stb_o,
  output logic        wb_we_o,
  output logic [31:0] wb_adr_o,
  output logic [3:0]  wb_sel_o,
  output logic [31:0] wb_dat_o,
  output logic        wb_lock_o,
  input  logic        wb_ack_i,
  input  logic        wb_err_i,
  input  logic [31:0] wb_dat_i
);

  typedef enum logic {
    WB_IDLE = 1'b0,
    WB_WAIT = 1'b1
  } wb_state_t;

  wb_state_t   state_q;
  logic        we_q, lock_q;
  logic [31:0] adr_q, dat_q;
  logic [3:0]  sel_q;

  assign req_ready_o = (state_q == WB_IDLE);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q     <= WB_IDLE;
      we_q        <= 1'b0;
      lock_q      <= 1'b0;
      adr_q       <= 32'd0;
      dat_q       <= 32'd0;
      sel_q       <= 4'd0;
      rsp_valid_o <= 1'b0;
      rsp_rdata_o <= 32'd0;
      rsp_err_o   <= 1'b0;
    end else begin
      rsp_valid_o <= 1'b0;
      rsp_err_o   <= 1'b0;

      case (state_q)
        WB_IDLE: begin
          if (req_valid_i) begin
            state_q <= WB_WAIT;
            we_q    <= we_i;
            lock_q  <= lock_i;
            adr_q   <= addr_i;
            dat_q   <= wdata_i;
            sel_q   <= be_i;
          end
        end

        WB_WAIT: begin
          if (abort_i) begin
            state_q <= WB_IDLE;      // dropping CYC ends the cycle (Wishbone B4 section 3.1.3)
          end else if (wb_ack_i || wb_err_i) begin
            state_q     <= WB_IDLE;
            rsp_valid_o <= 1'b1;
            rsp_rdata_o <= wb_dat_i;
            rsp_err_o   <= wb_err_i;
          end
        end
      endcase
    end
  end

  assign wb_cyc_o  = (state_q == WB_WAIT);
  assign wb_stb_o  = (state_q == WB_WAIT);
  assign wb_we_o   = we_q;
  assign wb_adr_o  = adr_q;
  assign wb_sel_o  = sel_q;
  assign wb_dat_o  = dat_q;
  assign wb_lock_o = lock_q;

endmodule

`endif // NUCLEUS_WB_BRIDGE_SV
