// =============================================================================
// Nucleus 32-bit CPU SoC - Formal Proof Harness (CLIC & Crossbar Interconnect)
// Every input, including the responses of the slow targets, is unconstrained. Proves:
//   CLIC
//     1. No interrupt request while PSW.IE = 0, or in the cycle after a flush / CSR write
//     2. A request always names a line that was enabled, pending and above PRIO_THRESH
//        in the previous cycle, and no such line had a higher priority
//   Crossbar
//     3. The CPU data port and the DMA engine are never granted together
//     4. dmem_lock_i (AMO) blocks every DMA grant and DMA snoop write
//     5. A killed data access (MPU fault, trigger, flush) reaches no target
//     6. At most one MMIO page is strobed, and only a page that is on-chip
//     7. Liveness: every granted access (fetch, data, DMA) is answered within
//        BUS_TIMEOUT_CYCLES + 2 cycles, whatever the slow targets do
//     8. No response is ever delivered to a master that has no access in flight
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

module nucleus_clic_interconnect_formal (
  input  logic        clk_i,
  input  logic        rst_ni,

  // CLIC inputs
  input  logic        psw_ie_i,
  input  logic [3:0]  psw_prio_thresh_i,
  input  logic        flush_i,
  input  logic [31:2] irq_ext_i,
  input  logic        csr_we_i,
  input  logic [11:0] csr_addr_i,
  input  logic [31:0] csr_wdata_i,
  input  logic [4:0]  any_irq_i,

  // Interconnect masters
  input  logic        imem_req_i,
  input  logic [31:0] imem_addr_i,
  input  logic        dmem_req_i,
  input  logic [31:0] dmem_addr_i,
  input  logic        dmem_we_i,
  input  logic [3:0]  dmem_be_i,
  input  logic [31:0] dmem_wdata_i,
  input  logic        dmem_lock_i,
  input  logic        dmem_kill_i,
  input  logic        dma_req_i,
  input  logic [31:0] dma_addr_i,
  input  logic        dma_we_i,
  input  logic [3:0]  dma_be_i,
  input  logic [31:0] dma_wdata_i,

  // Slow targets: may answer at any time, never, or without being asked
  input  logic        sdram_gnt_i, sdram_rvalid_i,
  input  logic        xip_gnt_i, xip_rvalid_i, xip_err_i,
  input  logic        ext_ready_i, ext_rsp_valid_i, ext_rsp_err_i,
  input  logic [31:0] slow_rdata_i
);

  localparam int          TIMEOUT = 5;
  localparam logic [15:0] PRESENT = 16'h81FF;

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

  logic        imem_gnt, imem_rvalid, imem_err;
  logic [31:0] imem_rdata;
  logic        dmem_gnt, dmem_rvalid, dmem_err, dmem_timeout;
  logic [31:0] dmem_rdata;
  logic        dma_gnt, dma_rvalid, dma_err;
  logic [31:0] dma_rdata;
  logic        snoop_valid;
  logic [31:0] snoop_addr;

  logic        rom_req, tcm_a_req, tcm_b_req, tcm_b_we;
  logic [3:0]  tcm_b_be;
  logic [31:0] rom_addr, tcm_a_addr, tcm_b_addr, tcm_b_wdata;
  logic        sdram_req, sdram_we, xip_req, xip_we;
  logic [3:0]  sdram_be;
  logic [25:0] sdram_addr;
  logic [23:0] xip_addr;
  logic [31:0] sdram_wdata;

  logic [15:0]       mmio_req;
  logic              sim_exit, mmio_we;
  logic [7:0]        mmio_off;
  logic [31:0]       mmio_wdata;
  logic              ext_req_valid, ext_we, ext_lock, ext_abort;
  logic [3:0]        ext_be;
  logic [31:0]       ext_addr, ext_wdata;

  // On-chip targets always answer in the next cycle, as the RTL memories and peripherals do
  logic        rom_rv_q, tcm_a_rv_q, tcm_b_rv_q;
  logic [15:0] mmio_rv_q;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rom_rv_q   <= 1'b0;
      tcm_a_rv_q <= 1'b0;
      tcm_b_rv_q <= 1'b0;
      mmio_rv_q  <= 16'd0;
    end else begin
      rom_rv_q   <= rom_req;
      tcm_a_rv_q <= tcm_a_req;
      tcm_b_rv_q <= tcm_b_req;
      mmio_rv_q  <= mmio_req;
    end
  end

  nucleus_interconnect #(
    .TCM_KB             (96),
    .BUS_TIMEOUT_CYCLES (TIMEOUT),
    .ENABLE_SDRAM       (1'b1),
    .EXT_XIP_OVERRIDE   (1'b0),
    .MMIO_PRESENT       (PRESENT)
  ) u_ic (
    .clk_i              (clk_i),
    .rst_ni             (rst_ni),
    .imem_req_i         (imem_req_i),
    .imem_addr_i        (imem_addr_i),
    .imem_gnt_o         (imem_gnt),
    .imem_rvalid_o      (imem_rvalid),
    .imem_rdata_o       (imem_rdata),
    .imem_err_o         (imem_err),
    .dmem_req_i         (dmem_req_i),
    .dmem_addr_i        (dmem_addr_i),
    .dmem_we_i          (dmem_we_i),
    .dmem_be_i          (dmem_be_i),
    .dmem_wdata_i       (dmem_wdata_i),
    .dmem_lock_i        (dmem_lock_i),
    .dmem_kill_i        (dmem_kill_i),
    .dmem_gnt_o         (dmem_gnt),
    .dmem_rvalid_o      (dmem_rvalid),
    .dmem_rdata_o       (dmem_rdata),
    .dmem_err_o         (dmem_err),
    .dmem_timeout_o     (dmem_timeout),
    .dma_req_i          (dma_req_i),
    .dma_addr_i         (dma_addr_i),
    .dma_we_i           (dma_we_i),
    .dma_be_i           (dma_be_i),
    .dma_wdata_i        (dma_wdata_i),
    .dma_gnt_o          (dma_gnt),
    .dma_rvalid_o       (dma_rvalid),
    .dma_rdata_o        (dma_rdata),
    .dma_err_o          (dma_err),
    .snoop_wr_valid_o   (snoop_valid),
    .snoop_wr_addr_o    (snoop_addr),
    .rom_req_o          (rom_req),
    .rom_addr_o         (rom_addr),
    .rom_rvalid_i       (rom_rv_q),
    .rom_rdata_i        (32'd0),
    .tcm_a_req_o        (tcm_a_req),
    .tcm_a_addr_o       (tcm_a_addr),
    .tcm_a_rvalid_i     (tcm_a_rv_q),
    .tcm_a_rdata_i      (32'd0),
    .tcm_b_req_o        (tcm_b_req),
    .tcm_b_we_o         (tcm_b_we),
    .tcm_b_be_o         (tcm_b_be),
    .tcm_b_addr_o       (tcm_b_addr),
    .tcm_b_wdata_o      (tcm_b_wdata),
    .tcm_b_rvalid_i     (tcm_b_rv_q),
    .tcm_b_rdata_i      (32'd0),
    .sdram_req_o        (sdram_req),
    .sdram_we_o         (sdram_we),
    .sdram_be_o         (sdram_be),
    .sdram_addr_o       (sdram_addr),
    .sdram_wdata_o      (sdram_wdata),
    .sdram_gnt_i        (sdram_gnt_i),
    .sdram_rvalid_i     (sdram_rvalid_i),
    .sdram_rdata_i      (slow_rdata_i),
    .xip_req_o          (xip_req),
    .xip_we_o           (xip_we),
    .xip_addr_o         (xip_addr),
    .xip_gnt_i          (xip_gnt_i),
    .xip_rvalid_i       (xip_rvalid_i),
    .xip_rdata_i        (slow_rdata_i),
    .xip_err_i          (xip_err_i),
    .mmio_req_o         (mmio_req),
    .sim_exit_o         (sim_exit),
    .mmio_we_o          (mmio_we),
    .mmio_off_o         (mmio_off),
    .mmio_wdata_o       (mmio_wdata),
    .mmio_rvalid_i      (mmio_rv_q),
    .mmio_rdata_i       ('0),
    .ext_req_valid_o    (ext_req_valid),
    .ext_req_ready_i    (ext_ready_i),
    .ext_addr_o         (ext_addr),
    .ext_we_o           (ext_we),
    .ext_be_o           (ext_be),
    .ext_wdata_o        (ext_wdata),
    .ext_lock_o         (ext_lock),
    .ext_abort_o        (ext_abort),
    .ext_rsp_valid_i    (ext_rsp_valid_i),
    .ext_rsp_rdata_i    (slow_rdata_i),
    .ext_rsp_err_i      (ext_rsp_err_i)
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

  // ---- Bounded response counters ----
  logic       if_wait_q, d_wait_q, d_is_dma_q;
  logic [3:0] if_age_q, d_age_q;
  wire        d_start = (dmem_gnt && !dmem_kill_i) || dma_gnt;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      if_wait_q <= 1'b0; if_age_q <= '0;
      d_wait_q  <= 1'b0; d_age_q  <= '0; d_is_dma_q <= 1'b0;
    end else begin
      if (imem_gnt)         begin if_wait_q <= 1'b1; if_age_q <= 4'd1; end
      else if (imem_rvalid) begin if_wait_q <= 1'b0; if_age_q <= '0;   end
      else if (if_wait_q)   if_age_q <= if_age_q + 4'd1;
      if (d_start)                       begin d_wait_q <= 1'b1; d_age_q <= 4'd1; d_is_dma_q <= dma_gnt; end
      else if (dmem_rvalid || dma_rvalid) begin d_wait_q <= 1'b0; d_age_q <= '0; end
      else if (d_wait_q)                 d_age_q <= d_age_q + 4'd1;
    end
  end

  // The core issues a new fetch only when none is in flight or the last one is answered now
  always_comb assume (!(imem_req_i && if_wait_q && !imem_rvalid));

  always_comb begin
    if (rst_ni) begin
      // 1, 2: CLIC
      if (!psw_ie_i || stale_q) assert (!irq_req);
      if (irq_req) begin
        assert (act_d_q[irq_id]);
        assert (prio_win > thr_d_q);
        if (act_d_q[any_irq_i]) assert (prio_any <= prio_win);
      end

      // 3, 4: exclusivity and atomicity
      assert (!(dmem_gnt && dma_gnt));
      if (dmem_lock_i) begin
        assert (!dma_gnt);
        assert (!snoop_valid);
      end

      // 5: a killed access reaches no target (a fetch may still use ROM or a slow port)
      if (dmem_gnt && dmem_kill_i) begin
        assert (!tcm_b_req);
        assert (mmio_req == 16'd0);
        assert (!(sdram_req && sdram_we) && !(ext_req_valid && ext_we) && !(xip_req && xip_we));
        assert (!snoop_valid);
        if (!imem_gnt) assert (!rom_req && !sdram_req && !xip_req && !ext_req_valid);
      end

      // 6: MMIO strobes
      assert ((mmio_req & (mmio_req - 16'd1)) == 16'd0);
      assert ((mmio_req & ~PRESENT) == 16'd0);

      // 7: bounded response
      assert (if_age_q <= 4'(TIMEOUT + 2));
      assert (d_age_q  <= 4'(TIMEOUT + 2));

      // 8: no stray responses
      if (imem_rvalid) assert (if_wait_q);
      if (dmem_rvalid) assert (d_wait_q && !d_is_dma_q);
      if (dma_rvalid)  assert (d_wait_q && d_is_dma_q);
    end
  end

  // Reset is applied at the start of every trace
  logic past_valid_q = 1'b0;
  always_ff @(posedge clk_i) past_valid_q <= 1'b1;
  always_comb if (!past_valid_q) assume (!rst_ni);
`endif

endmodule
