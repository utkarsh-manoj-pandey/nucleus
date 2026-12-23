// =============================================================================
// Nucleus 32-bit CPU SoC - Instruction Cache for slow memory (0x2000_0000..0x3FFF_FFFF)
//
// Sits between the core's fetch port and the interconnect. Boot ROM and TCM fetches pass
// straight through (they take one cycle anyway); fetches from SDRAM, XIP flash and the
// expansion bus are cached. Direct-mapped, 256 lines of 4 words (4 KB), hit in 2 cycles.
//
//   - Every word has its own valid bit. A miss fetches the requested word first, answers the
//     core, then keeps filling the rest of the line, which sequential SPI flash reads make
//     cheap. The fill stops as soon as the core wants something else.
//   - A bus error or timeout is reported for the word the core asked for and never cached.
//   - flush_i (FENCE.I, MS32 clause C-11) and reset invalidate everything (256 cycles).
//   - MPU and trigger checks happen in the core before the request, so a hit cannot bypass
//     them.
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef NUCLEUS_ICACHE_SV
`define NUCLEUS_ICACHE_SV

module nucleus_icache (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic        flush_i,

  // Core fetch port
  input  logic        req_i,
  input  logic [31:0] addr_i,
  output logic        gnt_o,
  output logic        rvalid_o,
  output logic [31:0] rdata_o,
  output logic        err_o,

  // Interconnect instruction port
  output logic        mem_req_o,
  output logic [31:0] mem_addr_o,
  input  logic        mem_gnt_i,
  input  logic        mem_rvalid_i,
  input  logic [31:0] mem_rdata_i,
  input  logic        mem_err_i
);

  typedef enum logic [2:0] { S_FLUSH, S_IDLE, S_LOOKUP, S_REQ, S_WAIT } state_t;
  state_t      state_q;
  logic [29:2] addr_q;             // word in progress
  logic [7:0]  walk_q;
  logic        owed_q;             // the core is waiting for the word in progress
  logic        flush_pend_q;
  logic [3:0]  mask_q;             // valid words of the line in progress
  logic        rsp_valid_q;
  logic [31:0] rsp_data_q;

  wire cacheable = (addr_i[31:29] == 3'b001);
  wire idle      = (state_q == S_IDLE) && !flush_i && !flush_pend_q;
  wire lookup    = idle && req_i && cacheable;
  wire same_word = req_i && cacheable && (addr_i[29:2] == addr_q);
  // The core asks for exactly the word that is being filled ahead: it joins the fill
  wire join_fill = ((state_q == S_REQ) || (state_q == S_WAIT)) && !owed_q && !flush_pend_q && !flush_i &&
                   !mem_rvalid_i && same_word;

  // ---- Memories (single-port block RAM) ----
  (* ram_style = "block", syn_ramstyle = "block_ram" *) logic [31:0] data_mem [0:1023];
  (* ram_style = "block", syn_ramstyle = "block_ram" *) logic [21:0] tag_mem  [0:255];
  logic [31:0] data_rd_q;
  logic [21:0] tag_rd_q;           // {tag[17:0], valid[3:0]}

  wire       fill_we = (state_q == S_WAIT) && mem_rvalid_i && !mem_err_i && !flush_pend_q && !flush_i;
  wire [3:0] mask_nx = mask_q | (4'b0001 << addr_q[3:2]);

  wire [9:0] data_a  = fill_we ? addr_q[11:2] : addr_i[11:2];
  wire [7:0] tag_a   = (state_q == S_FLUSH) ? walk_q : fill_we ? addr_q[11:4] : addr_i[11:4];
  always_ff @(posedge clk_i) begin
    if (fill_we)     data_mem[data_a] <= mem_rdata_i;
    else if (lookup) data_rd_q <= data_mem[data_a];
  end
  always_ff @(posedge clk_i) begin
    if (fill_we || (state_q == S_FLUSH)) tag_mem[tag_a] <= (state_q == S_FLUSH) ? 22'd0 : {addr_q[29:12], mask_nx};
    else if (lookup)                     tag_rd_q <= tag_mem[tag_a];
  end

  wire       tag_ok = (tag_rd_q[21:4] == addr_q[29:12]);
  wire [3:0] tag_val = tag_rd_q[3:0];
  wire       hit     = tag_ok && tag_val[addr_q[3:2]];

  // ---- Control ----
  wire line_end  = (addr_q[3:2] == 2'd3);
  wire next_have = mask_nx[addr_q[3:2] + 2'd1];     // irrelevant at the line end
  // After a word: go on with the next one unless it is cached or the core wants something else
  wire fill_next = fill_we && !line_end && !next_have;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q      <= S_FLUSH;
      addr_q       <= '0;
      walk_q       <= 8'd0;
      owed_q       <= 1'b0;
      flush_pend_q <= 1'b0;
      mask_q       <= 4'd0;
      rsp_valid_q  <= 1'b0;
      rsp_data_q   <= 32'd0;
    end else begin
      rsp_valid_q <= 1'b0;
      if (flush_i) flush_pend_q <= 1'b1;
      if (join_fill) owed_q <= 1'b1;

      case (state_q)
        S_FLUSH: begin
          walk_q <= walk_q + 8'd1;
          if (walk_q == 8'hFF) state_q <= S_IDLE;
        end

        S_IDLE: begin
          if (flush_pend_q) begin
            flush_pend_q <= flush_i;
            walk_q       <= 8'd0;
            state_q      <= S_FLUSH;
          end else if (lookup) begin
            addr_q  <= addr_i[29:2];
            state_q <= S_LOOKUP;
          end
        end

        S_LOOKUP: begin
          rsp_data_q <= data_rd_q;
          mask_q     <= tag_ok ? tag_rd_q[3:0] : 4'd0;
          if (hit) begin
            rsp_valid_q <= 1'b1;
            state_q     <= S_IDLE;
          end else begin
            owed_q  <= 1'b1;
            state_q <= S_REQ;
          end
        end

        S_REQ: begin
          if (mem_gnt_i) begin
            state_q <= S_WAIT;
          end else if (!owed_q && !join_fill && (req_i || flush_pend_q)) begin
            state_q <= S_IDLE;                      // nothing on the bus yet: drop the fill
          end
        end

        S_WAIT: begin
          if (mem_rvalid_i) begin
            owed_q <= 1'b0;
            mask_q <= mask_nx;
            if (fill_next) begin
              addr_q  <= addr_q + 28'd1;
              state_q <= S_REQ;
            end else begin
              state_q <= S_IDLE;
            end
          end
        end

        default: state_q <= S_IDLE;
      endcase
    end
  end

  // ---- Ports ----
  wire pass = idle && !cacheable;                   // ROM, TCM and unmapped addresses
  assign mem_req_o  = (state_q == S_REQ) || (pass && req_i);
  assign mem_addr_o = (state_q == S_REQ) ? {2'b00, addr_q, 2'b00} : addr_i;
  assign gnt_o      = lookup || join_fill || (pass && mem_gnt_i);

  // A pass-through response arrives in S_IDLE, or while the lookup of the next fetch starts
  wire fill_rsp  = (state_q == S_WAIT) && mem_rvalid_i;
  assign rvalid_o = rsp_valid_q || (fill_rsp ? owed_q : mem_rvalid_i);
  assign rdata_o  = rsp_valid_q ? rsp_data_q : mem_rdata_i;
  assign err_o    = !rsp_valid_q && mem_err_i;

endmodule

`endif // NUCLEUS_ICACHE_SV
