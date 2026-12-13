// =============================================================================
// Nucleus 32-bit CPU SoC - Vendor-Agnostic AMBA AXI4-Lite Portable FPGA Top
// Drop-in wrapper for Xilinx Vivado / Zynq / Intel Quartus / Lattice Propel
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef TOP_GENERIC_AXI_SV
`define TOP_GENERIC_AXI_SV

module top_generic_axi #(
  parameter int unsigned CLK_FREQ_HZ   = 100_000_000,
  parameter int          TCM_KB        = 64,
  parameter bit          ENABLE_FPU    = 1'b0,
  parameter string       BOOT_HEX_FILE = "bootrom.word.hex"
) (
  input  logic        aclk_i,
  input  logic        areset_ni,
  input  logic [7:0]  board_id_i,

  output logic        uart_tx_o,
  input  logic        uart_rx_i,

  input  logic [31:0] gpio_in_i,
  output logic [31:0] gpio_out_o,
  output logic [31:0] gpio_oe_o,

  output logic        spi_sck_o,
  output logic        spi_mosi_o,
  input  logic        spi_miso_i,
  output logic [3:0]  spi_cs_no,

  input  logic [31:8] irq_ext_i,

  // AMBA AXI4-Lite Master Expansion Port
  output logic        m_axi_awvalid_o,
  input  logic        m_axi_awready_i,
  output logic [31:0] m_axi_awaddr_o,
  output logic [2:0]  m_axi_awprot_o,
  output logic        m_axi_wvalid_o,
  input  logic        m_axi_wready_i,
  output logic [31:0] m_axi_wdata_o,
  output logic [3:0]  m_axi_wstrb_o,
  input  logic        m_axi_bvalid_i,
  output logic        m_axi_bready_o,
  input  logic [1:0]  m_axi_bresp_i,
  output logic        m_axi_arvalid_o,
  input  logic        m_axi_arready_i,
  output logic [31:0] m_axi_araddr_o,
  output logic [2:0]  m_axi_arprot_o,
  input  logic        m_axi_rvalid_i,
  output logic        m_axi_rready_o,
  input  logic [31:0] m_axi_rdata_i,
  input  logic [1:0]  m_axi_rresp_i,

  output logic [3:0]  pwm_o,
  output logic        wdt_reset_req_o,
  output logic        halted_o
);

  logic        hil_tx_clk, hil_tx_valid, i2c_scl_o, i2c_scl_oen, i2c_sda_o, i2c_sda_oen;
  logic [3:0]  hil_tx_data;
  logic        sdram_cke, sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n, sdram_dq_oe;
  logic [1:0]  sdram_ba, sdram_dqm;
  logic [12:0] sdram_addr;
  logic [15:0] sdram_dq_o;
  logic        wb_cyc, wb_stb, wb_we, wb_lock;
  logic [31:0] wb_adr, wb_dat, exit_code, sim_exit_code;
  logic [3:0]  wb_sel;
  logic        dbg_halted, sim_exit_valid;
  logic        wb_commit_valid, wb_trap_valid, wb_priv, wb_mem_valid, wb_mem_we;
  logic [31:0] wb_pc, wb_instr, wb_rd_wdata, wb_mem_addr, wb_mem_val, wb_trap_cause, wb_trap_tval;
  logic [4:0]  wb_rd_addr;
  logic [1:0]  wb_mem_size;

  nucleus_soc_top #(
    .CLK_FREQ_HZ      (CLK_FREQ_HZ),
    .DEFAULT_BAUD     (115_200),
    .TCM_KB           (TCM_KB),
    .ENABLE_FPU       (ENABLE_FPU),
    .ENABLE_SDRAM     (1'b0),
    .EXT_BUS_AXI4LITE (1'b1),
    .EXT_XIP_OVERRIDE (1'b0),
    .SIM_FAST_UART    (1'b0),
    .SDRAM_FAST_INIT  (1'b0),
    .BOOT_HEX_FILE    (BOOT_HEX_FILE)
  ) u_soc (
    .clk_i             (aclk_i),
    .rst_ni            (areset_ni),
    .board_id_i        (board_id_i),
    .uart_tx_o         (uart_tx_o),
    .uart_rx_i         (uart_rx_i),
    .gpio_in_i         (gpio_in_i),
    .gpio_out_o        (gpio_out_o),
    .gpio_oe_o         (gpio_oe_o),
    .spi_sck_o         (spi_sck_o),
    .spi_mosi_o        (spi_mosi_o),
    .spi_miso_i        (spi_miso_i),
    .spi_cs_no         (spi_cs_no),
    .i2c_scl_i         (1'b1),
    .i2c_scl_o         (i2c_scl_o),
    .i2c_scl_oen_o     (i2c_scl_oen),
    .i2c_sda_i         (1'b1),
    .i2c_sda_o         (i2c_sda_o),
    .i2c_sda_oen_o     (i2c_sda_oen),
    .hil_tx_clk_o      (hil_tx_clk),
    .hil_tx_data_o     (hil_tx_data),
    .hil_tx_valid_o    (hil_tx_valid),
    .hil_rx_clk_i      (1'b0),
    .hil_rx_data_i     (4'd0),
    .hil_rx_valid_i    (1'b0),
    .pwm_o             (pwm_o),
    .wdt_reset_req_o   (wdt_reset_req_o),
    .sdram_cke_o       (sdram_cke),
    .sdram_cs_no       (sdram_cs_n),
    .sdram_ras_no      (sdram_ras_n),
    .sdram_cas_no      (sdram_cas_n),
    .sdram_we_no       (sdram_we_n),
    .sdram_ba_o        (sdram_ba),
    .sdram_addr_o      (sdram_addr),
    .sdram_dqm_o       (sdram_dqm),
    .sdram_dq_i        (16'd0),
    .sdram_dq_o        (sdram_dq_o),
    .sdram_dq_oe_o     (sdram_dq_oe),
    .irq_ext_i         (irq_ext_i),
    .wb_cyc_o          (wb_cyc),
    .wb_stb_o          (wb_stb),
    .wb_we_o           (wb_we),
    .wb_adr_o          (wb_adr),
    .wb_sel_o          (wb_sel),
    .wb_dat_o          (wb_dat),
    .wb_lock_o         (wb_lock),
    .wb_ack_i          (1'b0),
    .wb_err_i          (1'b0),
    .wb_dat_i          (32'd0),
    .m_axi_awvalid_o   (m_axi_awvalid_o),
    .m_axi_awready_i   (m_axi_awready_i),
    .m_axi_awaddr_o    (m_axi_awaddr_o),
    .m_axi_awprot_o    (m_axi_awprot_o),
    .m_axi_wvalid_o    (m_axi_wvalid_o),
    .m_axi_wready_i    (m_axi_wready_i),
    .m_axi_wdata_o     (m_axi_wdata_o),
    .m_axi_wstrb_o     (m_axi_wstrb_o),
    .m_axi_bvalid_i    (m_axi_bvalid_i),
    .m_axi_bready_o    (m_axi_bready_o),
    .m_axi_bresp_i     (m_axi_bresp_i),
    .m_axi_arvalid_o   (m_axi_arvalid_o),
    .m_axi_arready_i   (m_axi_arready_i),
    .m_axi_araddr_o    (m_axi_araddr_o),
    .m_axi_arprot_o    (m_axi_arprot_o),
    .m_axi_rvalid_i    (m_axi_rvalid_i),
    .m_axi_rready_o    (m_axi_rready_o),
    .m_axi_rdata_i     (m_axi_rdata_i),
    .m_axi_rresp_i     (m_axi_rresp_i),
    .dbg_halt_req_i    (1'b0),
    .dbg_resume_req_i  (1'b0),
    .dbg_halted_o      (dbg_halted),
    .halted_o          (halted_o),
    .exit_code_o       (exit_code),
    .sim_exit_valid_o  (sim_exit_valid),
    .sim_exit_code_o   (sim_exit_code),
    .wb_commit_valid_o (wb_commit_valid),
    .wb_trap_valid_o   (wb_trap_valid),
    .wb_pc_o           (wb_pc),
    .wb_instr_o        (wb_instr),
    .wb_priv_o         (wb_priv),
    .wb_rd_addr_o      (wb_rd_addr),
    .wb_rd_wdata_o     (wb_rd_wdata),
    .wb_mem_valid_o    (wb_mem_valid),
    .wb_mem_we_o       (wb_mem_we),
    .wb_mem_size_o     (wb_mem_size),
    .wb_mem_addr_o     (wb_mem_addr),
    .wb_mem_val_o      (wb_mem_val),
    .wb_trap_cause_o   (wb_trap_cause),
    .wb_trap_tval_o    (wb_trap_tval)
  );

endmodule

`endif // TOP_GENERIC_AXI_SV
