// =============================================================================
// Nucleus 32-bit CPU SoC - Hardware IEEE 802.3 CRC-32 & Entropy RNG (0xF000_7000)
// Features:
//   - Single-cycle 8-bit or 32-bit IEEE 802.3 CRC-32 (poly 0xEDB88320) accelerator
//   - Auto-inverting finalized CRC read port (matches zlib.crc32 bit-for-bit)
//   - Free-running 64-bit xorshift PRNG with cycle & external reseeding. It is NOT a
//     true entropy source: seed it externally before using it for anything secret
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef PERIPH_CRC_TRNG_SV
`define PERIPH_CRC_TRNG_SV

module periph_crc_trng (
  input  logic        clk_i,
  input  logic        rst_ni,

  // Register Bus Interface (0xF000_7000)
  input  logic        req_i,
  input  logic        we_i,
  input  logic [7:0]  addr_off_i,
  input  logic [31:0] wdata_i,
  output logic        rvalid_o,
  output logic [31:0] rdata_o
);

  function automatic logic [31:0] crc32_byte_step(
    input logic [31:0] crc_in,
    input logic [7:0]  data_byte
  );
    logic [31:0] c;
    c = crc_in ^ {24'd0, data_byte};
    for (int k = 0; k < 8; k++) begin
      c = c[0] ? ((c >> 1) ^ 32'hEDB8_8320) : (c >> 1);
    end
    crc32_byte_step = c;
  endfunction

  function automatic logic [31:0] crc32_word_step(
    input logic [31:0] crc_in,
    input logic [31:0] data_word
  );
    logic [31:0] c;
    c = crc32_byte_step(crc_in, data_word[7:0]);
    c = crc32_byte_step(c,      data_word[15:8]);
    c = crc32_byte_step(c,      data_word[23:16]);
    c = crc32_byte_step(c,      data_word[31:24]);
    crc32_word_step = c;
  endfunction

  logic [31:0] crc_state_q, byte_cnt_q;
  logic        rng_en_q;
  logic [63:0] rng_state_q, rng_ctr_q;

  // xorshift64 step (combinational). NOTE: a deterministic PRNG, not a true entropy
  // source; seed it externally before using it for anything secret.
  wire [63:0] rng_x1   = rng_state_q ^ (rng_state_q << 13);
  wire [63:0] rng_x2   = rng_x1 ^ (rng_x1 >> 7);
  wire [63:0] rng_next = rng_x2 ^ (rng_x2 << 17);

  wire [31:0] rng_step = rng_state_q[31:0] ^ {rng_state_q[47:32], rng_state_q[63:48]} ^ rng_ctr_q[31:0];

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      crc_state_q <= 32'hFFFF_FFFF;
      byte_cnt_q  <= 32'd0;
      rng_en_q    <= 1'b1;
      rng_state_q <= 64'h9E37_79B9_7F4A_7C15;
      rng_ctr_q   <= 64'h0123_4567_89AB_CDEF;
      rvalid_o    <= 1'b0;
      rdata_o     <= 32'd0;
    end else begin
      rvalid_o <= req_i;

      // Free-running PRNG/entropy whitening
      rng_ctr_q <= rng_ctr_q + 64'd1;
      if (rng_en_q) begin
        rng_state_q <= (rng_next == 64'd0) ? 64'hA5A5_5A5A_1357_2468 : rng_next;
      end

      // MMIO Reads
      if (req_i && !we_i) begin
        case (addr_off_i)
          8'h00: rdata_o <= crc_state_q;
          8'h04: rdata_o <= crc_state_q;
          8'h08: rdata_o <= crc_state_q;
          8'h0C: rdata_o <= ~crc_state_q;   // IEEE 802.3 finalized CRC32
          8'h10: rdata_o <= {16'h0100, 15'd0, rng_en_q};
          8'h14: rdata_o <= rng_step;
          8'h18: rdata_o <= byte_cnt_q;
          default: rdata_o <= 32'd0;
        endcase
      end

      // MMIO Writes
      if (req_i && we_i) begin
        case (addr_off_i)
          8'h00: begin
            crc_state_q <= wdata_i;
            byte_cnt_q  <= 32'd0;
          end
          8'h04: begin
            crc_state_q <= crc32_word_step(crc_state_q, wdata_i);
            byte_cnt_q  <= byte_cnt_q + 32'd4;
          end
          8'h08: begin
            crc_state_q <= crc32_byte_step(crc_state_q, wdata_i[7:0]);
            byte_cnt_q  <= byte_cnt_q + 32'd1;
          end
          8'h10: begin
            rng_en_q <= wdata_i[0];
            if (wdata_i[1]) begin
              rng_state_q <= rng_state_q ^ {wdata_i, rng_ctr_q[31:0]};
            end
          end
          8'h14: rng_state_q <= rng_state_q ^ {rng_ctr_q[31:0], wdata_i};
          8'h18: byte_cnt_q  <= wdata_i;
          default: ;
        endcase
      end
    end
  end

endmodule

`endif // PERIPH_CRC_TRNG_SV
