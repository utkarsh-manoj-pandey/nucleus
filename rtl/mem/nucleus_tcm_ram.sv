// =============================================================================
// Nucleus 32-bit CPU SoC - Banked Tightly-Coupled Memory (ITCM/DTCM @ 0x1000_0000)
//
// TCM_KB / 32 single-port banks of 32 KB (8192 x 32-bit words, 4 byte lanes).
// Port A (instruction fetch, read-only) and port B (data, read/write) are served in
// the same cycle whenever they address different banks. The interconnect never
// presents both ports to the same bank in one cycle (data wins, fetch retries), so
// each bank needs only a single-port block RAM: half the BSRAM of a true dual-port
// array on Gowin GW5A (32 blocks for 64 KB instead of 64).
//
// Link code low and data/stack high (the default linker script does) and fetch and
// data never collide. Read latency is 1 cycle on both ports.
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef NUCLEUS_TCM_RAM_SV
`define NUCLEUS_TCM_RAM_SV

module nucleus_tcm_ram #(
  parameter int    TCM_KB        = 64,   // 32, 64, 96 or 128 (multiple of 32)
  parameter string INIT_HEX_FILE = ""    // optional preload of bank 0 (simulation)
) (
  input  logic        clk_i,
  input  logic        rst_ni,

  input  logic        a_req_i,
  input  logic [31:0] a_addr_i,
  output logic        a_rvalid_o,
  output logic [31:0] a_rdata_o,

  input  logic        b_req_i,
  input  logic        b_we_i,
  input  logic [3:0]  b_be_i,
  input  logic [31:0] b_addr_i,
  input  logic [31:0] b_wdata_i,
  output logic        b_rvalid_o,
  output logic [31:0] b_rdata_o
);

  localparam int BANKS      = (TCM_KB + 31) / 32;
  localparam int BANK_WORDS = 8192;            // 32 KB per bank
  localparam int BSEL_W     = (BANKS > 1) ? $clog2(BANKS) : 1;

  wire _unused_addr = (|a_addr_i[31:17]) | (|a_addr_i[1:0]) | (|b_addr_i[31:17]) | (|b_addr_i[1:0]);

  wire [BSEL_W-1:0] a_bank = (BANKS > 1) ? BSEL_W'(a_addr_i[16:15]) : '0;
  wire [BSEL_W-1:0] b_bank = (BANKS > 1) ? BSEL_W'(b_addr_i[16:15]) : '0;
  wire [12:0]       a_word = a_addr_i[14:2];
  wire [12:0]       b_word = b_addr_i[14:2];

  logic [BANKS-1:0][31:0] bank_rdata;   // packed: keeps each read register inside its BSRAM
  logic [BSEL_W-1:0] a_bank_q, b_bank_q;

  for (genvar k = 0; k < BANKS; k++) begin : g_bank
    (* ram_style = "block", syn_ramstyle = "block_ram" *)
    logic [31:0] mem [0:BANK_WORDS-1];

`ifndef SYNTHESIS
    initial begin
      for (int i = 0; i < BANK_WORDS; i++) mem[i] = 32'h0000_0000;
      if ((k == 0) && (INIT_HEX_FILE != "")) $readmemh(INIT_HEX_FILE, mem);
    end
`endif

    // Single port: data (B) has priority; the interconnect guarantees A and B never
    // target the same bank in the same cycle, so A is only served when B is elsewhere.
    wire        b_hit = b_req_i && (b_bank == BSEL_W'(k));
    wire        a_hit = a_req_i && (a_bank == BSEL_W'(k));
    wire [12:0] addr  = b_hit ? b_word : a_word;

    wire        en    = b_hit || a_hit;
    wire        we    = b_hit && b_we_i;

    // Single-port, no-change template: the output is not updated by a write (nothing reads it
    // then), which block RAMs support natively. Asking for the old value instead makes the
    // tools build bypass registers and muxes around every block.
    always_ff @(posedge clk_i) begin
      if (en) begin
        if (we) begin
          if (b_be_i[0]) mem[addr][7:0]   <= b_wdata_i[7:0];
          if (b_be_i[1]) mem[addr][15:8]  <= b_wdata_i[15:8];
          if (b_be_i[2]) mem[addr][23:16] <= b_wdata_i[23:16];
          if (b_be_i[3]) mem[addr][31:24] <= b_wdata_i[31:24];
        end else begin
          bank_rdata[k] <= mem[addr];
        end
      end
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      a_rvalid_o <= 1'b0;
      b_rvalid_o <= 1'b0;
      a_bank_q   <= '0;
      b_bank_q   <= '0;
    end else begin
      a_rvalid_o <= a_req_i;
      b_rvalid_o <= b_req_i;
      a_bank_q   <= a_bank;
      b_bank_q   <= b_bank;
    end
  end

  assign a_rdata_o = bank_rdata[a_bank_q];
  assign b_rdata_o = bank_rdata[b_bank_q];

`ifndef SYNTHESIS
  // The interconnect contract this memory relies on
  always_ff @(posedge clk_i) begin
    if (a_req_i && b_req_i && (a_bank == b_bank)) begin
      $error("nucleus_tcm_ram: fetch and data hit bank %0d in the same cycle", a_bank);
    end
  end
`endif

endmodule

`endif // NUCLEUS_TCM_RAM_SV
