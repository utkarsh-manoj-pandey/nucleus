// =============================================================================
// Nucleus 32-bit CPU SoC - True Dual-Port ITCM/DTCM On-Chip B-SRAM
// Port A: Instruction Fetch (RO); Port B: Data MEM / DMA (RW with byte strobes)
// Configured as 64 KB Bank 0 + 32 KB Bank 1 = 96 KB (48 x 18Kb GW5A B-SRAMs)
// Optional TCM_KB = 64 or 96 for FPGA portability
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef NUCLEUS_TCM_RAM_SV
`define NUCLEUS_TCM_RAM_SV

module nucleus_tcm_ram #(
  parameter int    TCM_KB        = 96,   // 64 or 96 KB
  parameter string INIT_HEX_FILE = ""
) (
  input  logic        clk_i,
  input  logic        rst_ni,

  // Port A: Instruction Fetch (Read-Only)
  input  logic        a_req_i,
  input  logic [31:0] a_addr_i,
  output logic        a_rvalid_o,
  output logic [31:0] a_rdata_o,

  // Port B: Data Memory / DMA (Read-Write with 4-bit byte enables)
  input  logic        b_req_i,
  input  logic        b_we_i,
  input  logic [3:0]  b_be_i,
  input  logic [31:0] b_addr_i,
  input  logic [31:0] b_wdata_i,
  output logic        b_rvalid_o,
  output logic [31:0] b_rdata_o
);

  // Bank 0: 64 KB (16384 x 32-bit) -> 0x1000_0000 .. 0x1000_FFFF
  localparam int BANK0_WORDS = 16384;
  // Bank 1: 32 KB (8192 x 32-bit)  -> 0x1001_0000 .. 0x1001_7FFF
  localparam int BANK1_WORDS = 8192;

  (* ram_style = "block", syn_ramstyle = "block_ram" *)
  logic [31:0] bank0_mem [0:BANK0_WORDS-1];

  wire _unused_tcm_addr = (|a_addr_i[31:17]) | (|a_addr_i[1:0]) | (|b_addr_i[31:17]) | (|b_addr_i[1:0]);
  wire a_sel_b1 = (TCM_KB >= 96) && a_addr_i[16];
  wire b_sel_b1 = (TCM_KB >= 96) && b_addr_i[16];

  logic [31:0] a_rdata_b0, a_rdata_b1;
  logic [31:0] b_rdata_b0, b_rdata_b1;
  logic        a_sel_b1_q, b_sel_b1_q;

`ifndef SYNTHESIS
  initial begin
    for (int i = 0; i < BANK0_WORDS; i++) bank0_mem[i] = 32'h0000_0000;
    if (INIT_HEX_FILE != "") begin
      $readmemh(INIT_HEX_FILE, bank0_mem);
    end
  end
`endif

  // ---- Bank 0 True Dual-Port Inference (no reset on memory array!) ----
  always_ff @(posedge clk_i) begin
    if (a_req_i && !a_sel_b1) begin
      a_rdata_b0 <= bank0_mem[a_addr_i[15:2]];
    end
  end

  always_ff @(posedge clk_i) begin
    if (b_req_i && !b_sel_b1) begin
      if (b_we_i) begin
        if (b_be_i[0]) bank0_mem[b_addr_i[15:2]][7:0]   <= b_wdata_i[7:0];
        if (b_be_i[1]) bank0_mem[b_addr_i[15:2]][15:8]  <= b_wdata_i[15:8];
        if (b_be_i[2]) bank0_mem[b_addr_i[15:2]][23:16] <= b_wdata_i[23:16];
        if (b_be_i[3]) bank0_mem[b_addr_i[15:2]][31:24] <= b_wdata_i[31:24];
      end
      b_rdata_b0 <= bank0_mem[b_addr_i[15:2]];
    end
  end

  generate
    if (TCM_KB >= 96) begin : g_bank1
      (* ram_style = "block", syn_ramstyle = "block_ram" *)
      logic [31:0] bank1_mem [0:BANK1_WORDS-1];

`ifndef SYNTHESIS
      initial begin
        for (int i = 0; i < BANK1_WORDS; i++) bank1_mem[i] = 32'h0000_0000;
      end
`endif

      always_ff @(posedge clk_i) begin
        if (a_req_i && a_sel_b1) begin
          a_rdata_b1 <= bank1_mem[a_addr_i[14:2]];
        end
      end

      always_ff @(posedge clk_i) begin
        if (b_req_i && b_sel_b1) begin
          if (b_we_i) begin
            if (b_be_i[0]) bank1_mem[b_addr_i[14:2]][7:0]   <= b_wdata_i[7:0];
            if (b_be_i[1]) bank1_mem[b_addr_i[14:2]][15:8]  <= b_wdata_i[15:8];
            if (b_be_i[2]) bank1_mem[b_addr_i[14:2]][23:16] <= b_wdata_i[23:16];
            if (b_be_i[3]) bank1_mem[b_addr_i[14:2]][31:24] <= b_wdata_i[31:24];
          end
          b_rdata_b1 <= bank1_mem[b_addr_i[14:2]];
        end
      end
    end else begin : g_no_bank1
      assign a_rdata_b1 = 32'h0000_0000;
      assign b_rdata_b1 = 32'h0000_0000;
    end
  endgenerate

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      a_rvalid_o <= 1'b0;
      b_rvalid_o <= 1'b0;
      a_sel_b1_q <= 1'b0;
      b_sel_b1_q <= 1'b0;
    end else begin
      a_rvalid_o <= a_req_i;
      b_rvalid_o <= b_req_i;
      a_sel_b1_q <= a_sel_b1;
      b_sel_b1_q <= b_sel_b1;
    end
  end

  assign a_rdata_o = a_sel_b1_q ? a_rdata_b1 : a_rdata_b0;
  assign b_rdata_o = b_sel_b1_q ? b_rdata_b1 : b_rdata_b0;

endmodule

`endif // NUCLEUS_TCM_RAM_SV
