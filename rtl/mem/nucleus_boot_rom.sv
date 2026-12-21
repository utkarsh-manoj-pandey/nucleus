// =============================================================================
// Nucleus 32-bit CPU SoC - Synchronous Boot ROM (8 x 18Kb GW5A B-SRAM = 16 KB)
// Reset PC = 0x0000_0000, supports Verilog $readmemh (.word.hex) & Gowin .mi
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef NUCLEUS_BOOT_ROM_SV
`define NUCLEUS_BOOT_ROM_SV

module nucleus_boot_rom #(
  parameter int    WORDS         = 4096, // 4096 x 32-bit = 16 KB (8 B-SRAMs)
  parameter string INIT_HEX_FILE = ""
) (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic        req_i,
  input  logic [31:0] addr_i,
  output logic        rvalid_o,
  output logic [31:0] rdata_o
);

  localparam int ADDR_BITS = $clog2(WORDS);

  (* ram_style = "block", syn_ramstyle = "block_ram" *)
  logic [31:0] rom_mem [0:WORDS-1];

  initial begin
`ifndef SYNTHESIS
    // Unprogrammed words read as 0x00000000, the permanently-illegal sentinel (INV-4).
    // FPGA block RAM powers up as zero, so synthesis needs no explicit fill loop.
    for (int i = 0; i < WORDS; i++) begin
      rom_mem[i] = 32'h0000_0000;
    end
`endif
    if (INIT_HEX_FILE != "") begin
      $readmemh(INIT_HEX_FILE, rom_mem);
    end
  end

  wire _unused_rom_addr = (|addr_i[31:ADDR_BITS+2]) | (|addr_i[1:0]);
  wire [ADDR_BITS-1:0] word_addr = addr_i[ADDR_BITS+1:2];

  always_ff @(posedge clk_i) begin
    if (req_i) begin
      rdata_o <= rom_mem[word_addr];
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rvalid_o <= 1'b0;
    end else begin
      rvalid_o <= req_i;
    end
  end

endmodule

`endif // NUCLEUS_BOOT_ROM_SV
