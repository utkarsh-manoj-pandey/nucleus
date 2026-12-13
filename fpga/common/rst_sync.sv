// =============================================================================
// Nucleus 32-bit CPU SoC - Asynchronous-Assert, Synchronous-Deassert Reset Sync
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef NUCLEUS_RST_SYNC_SV
`define NUCLEUS_RST_SYNC_SV

module rst_sync (
  input  logic clk_i,
  input  logic async_rst_ni,
  input  logic pll_lock_i,
  output logic rst_sync_no
);
  logic [1:0] sync_q;

  wire raw_rst_n = async_rst_ni & pll_lock_i;

  always_ff @(posedge clk_i or negedge raw_rst_n) begin
    if (!raw_rst_n) begin
      sync_q <= 2'b00;
    end else begin
      sync_q <= {sync_q[0], 1'b1};
    end
  end

  assign rst_sync_no = sync_q[1];

endmodule

`endif // NUCLEUS_RST_SYNC_SV
