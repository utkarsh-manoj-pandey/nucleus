// =============================================================================
// Nucleus 32-bit CPU SoC - Zero-Mux 2R1W Register File & AUTO_SP_SWAP Shadow
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef MS32_REGFILE_SV
`define MS32_REGFILE_SV

module ms32_regfile (
  input  logic        clk_i,
  input  logic        rst_ni,

  // Combinational 2-Read ports (direct from IF/ID bit-slices -> Distributed S-SRAM)
  input  logic [4:0]  raddr1_i,
  output logic [31:0] rdata1_o,

  input  logic [4:0]  raddr2_i,
  output logic [31:0] rdata2_o,

  // Single 1-Write port (WB stage or hardware AUTO_SP_SWAP)
  input  logic        we_i,
  input  logic [4:0]  waddr_i,
  input  logic [31:0] wdata_i,

  // Mirror of r2 (sp) so WB trap/ERET AUTO_SP_SWAP needs no 3rd RAM read port
  output logic [31:0] sp_shadow_o
);

  // Distributed S-SRAM inference on Gowin GW5A / Xilinx / Lattice (no async reset on RAM)
  (* ram_style = "distributed", syn_ramstyle = "distributed_ram" *)
  logic [31:0] gpr_mem [1:31];

  logic [31:0] sp_shadow_q;

`ifndef SYNTHESIS
  initial begin
    for (int idx = 1; idx < 32; idx++) begin
      gpr_mem[idx] = 32'h0000_0000;
    end
  end
`endif

  always_ff @(posedge clk_i) begin
    if (we_i && (waddr_i != 5'd0)) begin
      gpr_mem[waddr_i] <= wdata_i;
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      sp_shadow_q <= 32'h0000_0000;
    end else if (we_i && (waddr_i == 5'd2)) begin
      sp_shadow_q <= wdata_i;
    end
  end

  // Architectural r2 value *before* this cycle's write. AUTO_SP_SWAP saves the old
  // r2 into USP/KSP in the same cycle it writes the new r2, so this must not bypass
  // the in-flight write (doing so stored the new SP into the bank register).
  assign sp_shadow_o = sp_shadow_q;

  // Combinational read with r0=0 and same-cycle write-first bypass
  always_comb begin
    if (raddr1_i == 5'd0) begin
      rdata1_o = 32'h0000_0000;
    end else if (we_i && (waddr_i == raddr1_i)) begin
      rdata1_o = wdata_i;
    end else begin
      rdata1_o = gpr_mem[raddr1_i];
    end

    if (raddr2_i == 5'd0) begin
      rdata2_o = 32'h0000_0000;
    end else if (we_i && (waddr_i == raddr2_i)) begin
      rdata2_o = wdata_i;
    end else begin
      rdata2_o = gpr_mem[raddr2_i];
    end
  end

endmodule

`endif // MS32_REGFILE_SV
