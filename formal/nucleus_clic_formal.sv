// =============================================================================
// Nucleus 32-bit CPU SoC - Formal Proof Harness (CLIC Interrupt Arbiter)
// Every input is unconstrained; a reference model shadows the programmed state. Proves:
//   1. No interrupt request while PSW.IE = 0, or in the cycle after a flush / CSR write
//   2. A request always names a line that was enabled, pending and above PRIO_THRESH
//      in the previous cycle, and no such line had a higher priority
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

module nucleus_clic_formal (
  input  logic        clk_i,
  input  logic        rst_ni,

  input  logic        psw_ie_i,
  input  logic [3:0]  psw_prio_thresh_i,
  input  logic        flush_i,
  input  logic [31:2] irq_ext_i,
  input  logic        csr_we_i,
  input  logic [11:0] csr_addr_i,
  input  logic [31:0] csr_wdata_i,
  input  logic [4:0]  any_irq_i
);

  logic [31:0] clic_rdata;
  logic        clic_hit, irq_req, wfi_wake;
  logic [4:0]  irq_id;
  logic [63:0] time_val;

  ms32_clic u_clic (
    .clk_i             (clk_i),
    .rst_ni            (rst_ni),
    .psw_ie_i          (psw_ie_i),
    .psw_prio_thresh_i (psw_prio_thresh_i),
    .flush_i           (flush_i),
    .irq_ext_i         (irq_ext_i),
    .csr_we_i          (csr_we_i),
    .csr_addr_i        (csr_addr_i),
    .csr_wdata_i       (csr_wdata_i),
    .csr_raddr_i       (csr_addr_i),
    .csr_rdata_o       (clic_rdata),
    .csr_hit_o         (clic_hit),
    .irq_req_o         (irq_req),
    .wfi_wake_o        (wfi_wake),
    .irq_id_o          (irq_id),
    .time_o            (time_val)
  );

`ifdef FORMAL
  // ---- Reference model of the CLIC programming state ----
  logic [31:0]  en_q;
  logic         sw_q;
  logic [127:0] prio_q;
  logic [63:0]  time_q, cmp_q;
  logic         stale_q;
  // Verdict inputs as they were one cycle ago
  logic [31:0]  act_d_q;
  logic [127:0] prio_d_q;
  logic [3:0]   thr_d_q;

  wire [31:0] pend = {irq_ext_i, sw_q, (time_q >= cmp_q)};

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      en_q <= '0; sw_q <= 1'b0; prio_q <= {32{4'd1}}; time_q <= '0; cmp_q <= '1; stale_q <= 1'b0;
      act_d_q <= '0; prio_d_q <= {32{4'd1}}; thr_d_q <= '0;
    end else begin
      time_q   <= time_q + 64'd1;
      stale_q  <= flush_i || csr_we_i;
      act_d_q  <= pend & en_q;
      prio_d_q <= prio_q;
      thr_d_q  <= psw_prio_thresh_i;
      if (csr_we_i) begin
        case (csr_addr_i)
          12'h030: en_q           <= csr_wdata_i;
          12'h031: sw_q           <= csr_wdata_i[1];
          12'h032: prio_q[31:0]   <= csr_wdata_i;
          12'h033: prio_q[63:32]  <= csr_wdata_i;
          12'h034: prio_q[95:64]  <= csr_wdata_i;
          12'h035: prio_q[127:96] <= csr_wdata_i;
          12'h054: cmp_q[31:0]    <= csr_wdata_i;
          12'h055: cmp_q[63:32]   <= csr_wdata_i;
          default: ;
        endcase
      end
    end
  end

  wire [3:0] prio_win = prio_d_q[{irq_id, 2'b00} +: 4];
  wire [3:0] prio_any = prio_d_q[{any_irq_i, 2'b00} +: 4];

  always_comb begin
    if (rst_ni) begin
      if (!psw_ie_i || stale_q) assert (!irq_req);
      if (irq_req) begin
        assert (act_d_q[irq_id]);
        assert (prio_win > thr_d_q);
        if (act_d_q[any_irq_i]) assert (prio_any <= prio_win);
      end
      // The reference model and the design agree on the programmed state (needed for induction)
      assert (en_q   == u_clic.irq_en_q);
      assert (sw_q   == u_clic.irq_sw_q);
      assert (time_q == time_val);
      assert (cmp_q  == u_clic.timecmp_q);
      assert (prio_q == {u_clic.irq_prio_q[3], u_clic.irq_prio_q[2], u_clic.irq_prio_q[1], u_clic.irq_prio_q[0]});
      assert (stale_q == u_clic.stale_q);
    end
  end

  // Reset is applied at the start of every trace
  logic past_valid_q = 1'b0;
  always_ff @(posedge clk_i) past_valid_q <= 1'b1;
  always_comb if (!past_valid_q) assume (!rst_ni);
`endif

endmodule
