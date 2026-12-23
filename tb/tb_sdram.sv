// =============================================================================
// Nucleus: SDRAM controller against the timing-checking SDRAM model, wired as on the board:
// the SDRAM clock is the inverted system clock, and every pad adds a delay.
// Random word, halfword and byte accesses are compared with a reference memory.
//   make sim_sdram
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================
`timescale 1ns/1ps

module tb_sdram;
  parameter int unsigned CLK_FREQ_HZ = 25_000_000;
  localparam realtime HALF = 500_000_000.0 / CLK_FREQ_HZ;
  localparam realtime OUT_PAD = 5.0, IN_PAD = 3.0;
  localparam int N = 1500, WORDS = 512;

  logic clk = 1'b0, rst_n = 1'b0;
  always #(HALF) clk = ~clk;

  realtime clk_pad;
  int      clk_pad_ps;
  logic        req = 1'b0, we = 1'b0, gnt, rvalid;
  logic [3:0]  be = 4'd0;
  logic [25:0] addr = '0;
  logic [31:0] wdata = '0, rdata;
  logic        cke, cs_n, ras_n, cas_n, we_n, dq_oe;
  logic [1:0]  ba, dqm;
  logic [12:0] a;
  logic [15:0] dq_out, dq_model, dq_in_d;

  periph_sdram_ctrl #(.CLK_FREQ_HZ(CLK_FREQ_HZ)) dut (
    .clk_i(clk), .rst_ni(rst_n), .req_i(req), .we_i(we), .be_i(be), .addr_i(addr), .wdata_i(wdata),
    .gnt_o(gnt), .rvalid_o(rvalid), .rdata_o(rdata),
    .sdram_cke_o(cke), .sdram_cs_no(cs_n), .sdram_ras_no(ras_n), .sdram_cas_no(cas_n), .sdram_we_no(we_n),
    .sdram_ba_o(ba), .sdram_addr_o(a), .sdram_dqm_o(dqm),
    .sdram_dq_i(dq_in_d), .sdram_dq_o(dq_out), .sdram_dq_oe_o(dq_oe)
  );

  // Pads
  logic        sclk = 1'b0;
  logic [38:0] pins_d;
  always @(clk)      sclk    <= #(clk_pad) ~clk;
  always @(*)        pins_d  <= #(OUT_PAD) {cke, cs_n, ras_n, cas_n, we_n, ba, a, dqm, dq_oe, dq_out};
  always @(dq_model) dq_in_d <= #(IN_PAD) dq_model;

  sdram_model u_mem (
    .clk_i(sclk), .cke_i(pins_d[38]), .cs_ni(pins_d[37]), .ras_ni(pins_d[36]), .cas_ni(pins_d[35]),
    .we_ni(pins_d[34]), .ba_i(pins_d[33:32]), .addr_i(pins_d[31:19]), .dqm_i(pins_d[18:17]),
    .dq_oe_i(pins_d[16]), .dq_i(pins_d[15:0]), .dq_o(dq_model)
  );

  logic [31:0] ref_mem [0:WORDS-1];
  int errors = 0, cycles = 0;

  // Spread the words over all banks and distant rows and columns
  function automatic logic [25:0] place(input int i);
    place = 26'd0;
    place[9:2] = {i[8:6], i[4:0]};
    place[24:23] = i[1:0];
    place[22:10] = {i[8:5], 5'b10101, i[4:1]};
  endfunction

  task automatic access(input logic w, input logic [3:0] b, input logic [25:0] ad, input logic [31:0] d,
                        output logic [31:0] q);
    int t0;
    @(negedge clk);
    req = 1'b1; we = w; be = b; addr = ad; wdata = d; t0 = cycles;
    @(posedge clk);
    while (!gnt) @(posedge clk);
    @(negedge clk) req = 1'b0;
    while (!rvalid) begin
      @(negedge clk);
      if (cycles - t0 > 100000) $fatal(1, "[SDRAM-TB] FAIL: access to %h was granted but never answered", ad);
    end
    q = rdata;
  endtask

  always @(posedge clk) cycles <= cycles + 1;

  initial begin
    logic [31:0] q, d;
    logic [3:0]  b;
    int i, kind;
    clk_pad_ps = 5000;
    void'($value$plusargs("CLK_PAD_PS=%d", clk_pad_ps));
    clk_pad = clk_pad_ps / 1000.0;
    repeat (4) @(negedge clk);
    rst_n = 1'b1;
    for (i = 0; i < WORDS; i++) begin
      d = $urandom;
      ref_mem[i] = d;
      access(1'b1, 4'hF, place(i), d, q);
    end
    for (int n = 0; n < N; n++) begin
      i    = $urandom_range(WORDS - 1);
      kind = $urandom_range(9);
      d    = $urandom;
      case (kind)
        0, 1:    b = 4'b0001 << $urandom_range(3);
        2, 3:    b = 4'b0011 << (2 * $urandom_range(1));
        4:       b = 4'b1111;
        default: b = 4'b0000;                       // read
      endcase
      if (b != 4'd0) begin
        access(1'b1, b, place(i), d, q);
        for (int k = 0; k < 4; k++) if (b[k]) ref_mem[i][8*k +: 8] = d[8*k +: 8];
      end else begin
        access(1'b0, 4'hF, place(i), 32'd0, q);
        if (q !== ref_mem[i]) begin
          errors++;
          if (errors <= 3) $display("[SDRAM-TB] read %h: got %h, expected %h", place(i), q, ref_mem[i]);
        end
      end
      if (n % 100 == 0) repeat ($urandom_range(600)) @(posedge clk);   // idle through refreshes
    end
    if (errors != 0) $fatal(1, "[SDRAM-TB] FAIL: %0d wrong reads", errors);
    $display("[SDRAM-TB] PASS at %0d MHz, clock pad delay %0d ps: %0d accesses, %0d refreshes, no timing violation",
             CLK_FREQ_HZ / 1_000_000, clk_pad_ps, N + WORDS, u_mem.n_ref);
    $finish;
  end
endmodule
