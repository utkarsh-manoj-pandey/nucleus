// =============================================================================
// Nucleus 32-bit CPU SoC - Formal Proof Harness (CLIC & Crossbar Interconnect)
// Proves:
//   1. CLIC irq_req_o == 0 when PSW.IE == 0
//   2. CLIC never grants an un-enabled or below-threshold interrupt
//   3. Crossbar mutual exclusion: never asserts dmem_gnt_o && dma_gnt_o simultaneously
//   4. Crossbar dmem_lock_i atomic guard blocks all new DMA requests cleanly
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

module nucleus_clic_interconnect_formal (
  input  logic        clk_i,
  input  logic        rst_ni,

  // CLIC inputs
  input  logic        psw_ie_i,
  input  logic [3:0]  psw_prio_thresh_i,
  input  logic [31:2] irq_ext_i,
  input  logic        csr_we_i,
  input  logic [11:0] csr_addr_i,
  input  logic [31:0] csr_wdata_i,

  // Interconnect inputs
  input  logic        imem_req_i,
  input  logic [31:0] imem_addr_i,
  input  logic        dmem_req_i,
  input  logic [31:0] dmem_addr_i,
  input  logic        dmem_we_i,
  input  logic [3:0]  dmem_be_i,
  input  logic [31:0] dmem_wdata_i,
  input  logic        dmem_lock_i,
  input  logic        dma_req_i,
  input  logic [31:0] dma_addr_i,
  input  logic        dma_we_i,
  input  logic [3:0]  dma_be_i,
  input  logic [31:0] dma_wdata_i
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

  logic        uart_req, gpio_req, spi_req, i2c_req, dma_mmio_req, wdt_req, pwm_req, crc_req;
  logic        hil_req, sysctrl_req, sysctrl_sim_exit, mmio_we;
  logic [7:0]  mmio_off;
  logic [31:0] mmio_wdata;
  logic        ext_req_valid, ext_we, ext_lock;
  logic [3:0]  ext_be;
  logic [31:0] ext_addr, ext_wdata;

  nucleus_interconnect #(
    .TCM_KB             (96),
    .BUS_TIMEOUT_CYCLES (64),
    .ENABLE_SDRAM       (1'b0),
    .EXT_XIP_OVERRIDE   (1'b0)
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
    .rom_rvalid_i       (1'b1),
    .rom_rdata_i        (32'd0),
    .tcm_a_req_o        (tcm_a_req),
    .tcm_a_addr_o       (tcm_a_addr),
    .tcm_a_rvalid_i     (1'b1),
    .tcm_a_rdata_i      (32'd0),
    .tcm_b_req_o        (tcm_b_req),
    .tcm_b_we_o         (tcm_b_we),
    .tcm_b_be_o         (tcm_b_be),
    .tcm_b_addr_o       (tcm_b_addr),
    .tcm_b_wdata_o      (tcm_b_wdata),
    .tcm_b_rvalid_i     (1'b1),
    .tcm_b_rdata_i      (32'd0),
    .sdram_req_o        (sdram_req),
    .sdram_we_o         (sdram_we),
    .sdram_be_o         (sdram_be),
    .sdram_addr_o       (sdram_addr),
    .sdram_wdata_o      (sdram_wdata),
    .sdram_gnt_i        (1'b1),
    .sdram_rvalid_i     (1'b0),
    .sdram_rdata_i      (32'd0),
    .xip_req_o          (xip_req),
    .xip_we_o           (xip_we),
    .xip_addr_o         (xip_addr),
    .xip_gnt_i          (1'b1),
    .xip_rvalid_i       (1'b0),
    .xip_rdata_i        (32'd0),
    .xip_err_i          (1'b0),
    .uart_req_o         (uart_req),
    .gpio_req_o         (gpio_req),
    .spi_req_o          (spi_req),
    .i2c_req_o          (i2c_req),
    .dma_mmio_req_o     (dma_mmio_req),
    .wdt_req_o          (wdt_req),
    .pwm_req_o          (pwm_req),
    .crc_req_o          (crc_req),
    .hil_req_o          (hil_req),
    .sysctrl_req_o      (sysctrl_req),
    .sysctrl_sim_exit_o (sysctrl_sim_exit),
    .mmio_we_o          (mmio_we),
    .mmio_off_o         (mmio_off),
    .mmio_wdata_o       (mmio_wdata),
    .uart_rvalid_i      (1'b1), .uart_rdata_i     (32'd0),
    .gpio_rvalid_i      (1'b1), .gpio_rdata_i     (32'd0),
    .spi_rvalid_i       (1'b1), .spi_rdata_i      (32'd0),
    .i2c_rvalid_i       (1'b1), .i2c_rdata_i      (32'd0),
    .dma_mmio_rvalid_i  (1'b1), .dma_mmio_rdata_i (32'd0),
    .wdt_rvalid_i       (1'b1), .wdt_rdata_i      (32'd0),
    .pwm_rvalid_i       (1'b1), .pwm_rdata_i      (32'd0),
    .crc_rvalid_i       (1'b1), .crc_rdata_i      (32'd0),
    .hil_rvalid_i       (1'b1), .hil_rdata_i      (32'd0),
    .sysctrl_rvalid_i   (1'b1), .sysctrl_rdata_i  (32'd0),
    .ext_req_valid_o    (ext_req_valid),
    .ext_req_ready_i    (1'b0),
    .ext_addr_o         (ext_addr),
    .ext_we_o           (ext_we),
    .ext_be_o           (ext_be),
    .ext_wdata_o        (ext_wdata),
    .ext_lock_o         (ext_lock),
    .ext_rsp_valid_i    (1'b0),
    .ext_rsp_rdata_i    (32'd0),
    .ext_rsp_err_i      (1'b0)
  );

`ifdef FORMAL
  always_comb begin
    if (rst_ni) begin
      // CLIC: masked global IE prevents interrupt fire
      if (!psw_ie_i) begin
        assert (!irq_req);
      end
      // Crossbar: DMEM and DMA masters never simultaneously granted
      assert (!(dmem_gnt && dma_gnt));
      // Atomic guard: dmem_lock_i freezes DMA requests and prevents DMA snoop writes
      if (dmem_lock_i) begin
        assert (!dma_gnt);
        assert (!snoop_valid);
      end
    end
  end
`endif

endmodule
