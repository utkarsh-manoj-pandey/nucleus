// =============================================================================
// Nucleus 32-bit CPU SoC - Sipeed Tang Primer 25K Dock (GW5A-LV25MG121) Top
// Dual-board HIL capable: connect PMOD1 crossed + common GND (never 3.3V!)
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef TOP_TANG_PRIMER_25K_SV
`define TOP_TANG_PRIMER_25K_SV

module top_tang_primer_25k #(
  parameter int unsigned CLK_FREQ_HZ   = 50_000_000,
  parameter int          TCM_KB        = 96,
  parameter bit          ENABLE_FPU    = 1'b0,
  parameter bit          ENABLE_SDRAM  = 1'b0,
  parameter string       BOOT_HEX_FILE = "bootrom.word.hex"
) (
  input  logic        clk_50m_i,
  input  logic        btn_s1_i,          // S1 (H11): Active-high Reset button
  input  logic        btn_s2_i,          // S2 (H10): User Button -> GPIO[0]
  input  logic        board_id_strap_i,  // 0=Board #0 (GND), 1=Board #1 (3.3V)

  // USB-C BL616 UART Console (B3=RX, C3=TX)
  output logic        uart_tx_o,
  input  logic        uart_rx_i,

  // Status LEDs (Active-low or board-dependent)
  output logic        led_heartbeat_o,
  output logic        led_halted_o,

  // On-Board 64-Mbit (8 MB) SPI NOR Flash
  output logic        flash_sck_o,
  output logic        flash_mosi_o,
  input  logic        flash_miso_i,
  output logic        flash_cs_no,

  // PMOD1 Crossed Dual-Board HIL Link
  output logic        hil_tx_clk_o,
  output logic [3:0]  hil_tx_data_o,
  output logic        hil_tx_valid_o,
  input  logic        hil_rx_clk_i,
  input  logic [3:0]  hil_rx_data_i,
  input  logic        hil_rx_valid_i,

  // PMOD2 General-Purpose I/O + I2C
  inout  wire  [3:0]  pmod_gpio_io,
  inout  wire         i2c_scl_io,
  inout  wire         i2c_sda_io,

  // Optional 40-pin Dock SDRAM Header (used when ENABLE_SDRAM=1)
  output logic        sdram_clk_o,
  output logic        sdram_cke_o,
  output logic        sdram_cs_no,
  output logic        sdram_ras_no,
  output logic        sdram_cas_no,
  output logic        sdram_we_no,
  output logic [1:0]  sdram_ba_o,
  output logic [12:0] sdram_addr_o,
  output logic [1:0]  sdram_dqm_o,
  inout  wire  [15:0] sdram_dq_io
);

  logic sys_clk, pll_lock, rst_sync_n;

  // Baseline 50 MHz system clock (hook Gowin PLL_ADV here for 75/81/100 MHz)
  assign sys_clk  = clk_50m_i;
  assign pll_lock = 1'b1;

  rst_sync u_rst_sync (
    .clk_i        (sys_clk),
    .async_rst_ni (~btn_s1_i),
    .pll_lock_i   (pll_lock),
    .rst_sync_no  (rst_sync_n)
  );

  // Heartbeat LED counter (~1.5 Hz @ 50 MHz)
  logic [24:0] hb_cnt_q;
  always_ff @(posedge sys_clk or negedge rst_sync_n) begin
    if (!rst_sync_n) hb_cnt_q <= 25'd0;
    else             hb_cnt_q <= hb_cnt_q + 25'd1;
  end
  assign led_heartbeat_o = hb_cnt_q[24] ^ soc_pwm[0];

  // Bidirectional GPIO, I2C, and SDRAM tristates
  logic [31:0] gpio_in, gpio_out, gpio_oe;
  logic [3:0]  spi_cs_n;
  logic        i2c_scl_o, i2c_scl_oen, i2c_sda_o, i2c_sda_oen;
  logic [15:0] sdram_dq_o;
  logic        sdram_dq_oe;
  logic [3:0]  soc_pwm;
  logic        soc_halted, wdt_reset_req;

  assign flash_cs_no  = spi_cs_n[0];
  assign led_halted_o = soc_halted;
  assign sdram_clk_o  = ENABLE_SDRAM ? ~sys_clk : 1'b0;

  assign gpio_in[0]     = btn_s2_i;
  assign gpio_in[4:1]   = pmod_gpio_io;
  assign gpio_in[31:5]  = 27'd0;

  genvar gi;
  generate
    for (gi = 0; gi < 4; gi++) begin : g_pmod_gpio
      assign pmod_gpio_io[gi] = gpio_oe[gi + 1] ? gpio_out[gi + 1] : 1'bz;
    end
    for (gi = 0; gi < 16; gi++) begin : g_sdram_dq
      assign sdram_dq_io[gi] = (ENABLE_SDRAM && sdram_dq_oe) ? sdram_dq_o[gi] : 1'bz;
    end
  endgenerate

  assign i2c_scl_io = i2c_scl_oen ? i2c_scl_o : 1'bz;
  assign i2c_sda_io = i2c_sda_oen ? i2c_sda_o : 1'bz;

  // Unused SoC expansion / cosim ports terminated cleanly on FPGA top
  logic        wb_cyc, wb_stb, wb_we, wb_lock;
  logic [31:0] wb_adr, wb_dat;
  logic [3:0]  wb_sel;
  logic        m_axi_awvalid, m_axi_wvalid, m_axi_bready, m_axi_arvalid, m_axi_rready;
  logic [31:0] m_axi_awaddr, m_axi_wdata, m_axi_araddr;
  logic [2:0]  m_axi_awprot, m_axi_arprot;
  logic [3:0]  m_axi_wstrb;
  logic        dbg_halted, sim_exit_valid;
  logic [31:0] exit_code, sim_exit_code;
  logic        wb_commit_valid, wb_trap_valid, wb_priv, wb_mem_valid, wb_mem_we;
  logic [31:0] wb_pc, wb_instr, wb_rd_wdata, wb_mem_addr, wb_mem_val, wb_trap_cause, wb_trap_tval;
  logic [4:0]  wb_rd_addr;
  logic [1:0]  wb_mem_size;

  nucleus_soc_top #(
    .CLK_FREQ_HZ      (CLK_FREQ_HZ),
    .DEFAULT_BAUD     (115_200),
    .TCM_KB           (TCM_KB),
    .ENABLE_FPU       (ENABLE_FPU),
    .ENABLE_SDRAM     (ENABLE_SDRAM),
    .EXT_BUS_AXI4LITE (1'b0),
    .EXT_XIP_OVERRIDE (1'b0),
    .SIM_FAST_UART    (1'b0),
    .SDRAM_FAST_INIT  (1'b0),
    .BOOT_HEX_FILE    (BOOT_HEX_FILE)
  ) u_soc (
    .clk_i             (sys_clk),
    .rst_ni            (rst_sync_n),
    .board_id_i        ({7'd0, board_id_strap_i}),
    .uart_tx_o         (uart_tx_o),
    .uart_rx_i         (uart_rx_i),
    .gpio_in_i         (gpio_in),
    .gpio_out_o        (gpio_out),
    .gpio_oe_o         (gpio_oe),
    .spi_sck_o         (flash_sck_o),
    .spi_mosi_o        (flash_mosi_o),
    .spi_miso_i        (flash_miso_i),
    .spi_cs_no         (spi_cs_n),
    .i2c_scl_i         (i2c_scl_io),
    .i2c_scl_o         (i2c_scl_o),
    .i2c_scl_oen_o     (i2c_scl_oen),
    .i2c_sda_i         (i2c_sda_io),
    .i2c_sda_o         (i2c_sda_o),
    .i2c_sda_oen_o     (i2c_sda_oen),
    .hil_tx_clk_o      (hil_tx_clk_o),
    .hil_tx_data_o     (hil_tx_data_o),
    .hil_tx_valid_o    (hil_tx_valid_o),
    .hil_rx_clk_i      (hil_rx_clk_i),
    .hil_rx_data_i     (hil_rx_data_i),
    .hil_rx_valid_i    (hil_rx_valid_i),
    .pwm_o             (soc_pwm),
    .wdt_reset_req_o   (wdt_reset_req),
    .sdram_cke_o       (sdram_cke_o),
    .sdram_cs_no       (sdram_cs_no),
    .sdram_ras_no      (sdram_ras_no),
    .sdram_cas_no      (sdram_cas_no),
    .sdram_we_no       (sdram_we_no),
    .sdram_ba_o        (sdram_ba_o),
    .sdram_addr_o      (sdram_addr_o),
    .sdram_dqm_o       (sdram_dqm_o),
    .sdram_dq_i        (sdram_dq_io),
    .sdram_dq_o        (sdram_dq_o),
    .sdram_dq_oe_o     (sdram_dq_oe),
    .irq_ext_i         (24'd0),
    .wb_cyc_o          (wb_cyc),
    .wb_stb_o          (wb_stb),
    .wb_we_o           (wb_we),
    .wb_adr_o          (wb_adr),
    .wb_sel_o          (wb_sel),
    .wb_dat_o          (wb_dat),
    .wb_lock_o         (wb_lock),
    .wb_ack_i          (1'b0),
    .wb_err_i          (wb_cyc & wb_stb),
    .wb_dat_i          (32'd0),
    .m_axi_awvalid_o   (m_axi_awvalid),
    .m_axi_awready_i   (1'b0),
    .m_axi_awaddr_o    (m_axi_awaddr),
    .m_axi_awprot_o    (m_axi_awprot),
    .m_axi_wvalid_o    (m_axi_wvalid),
    .m_axi_wready_i    (1'b0),
    .m_axi_wdata_o     (m_axi_wdata),
    .m_axi_wstrb_o     (m_axi_wstrb),
    .m_axi_bvalid_i    (1'b0),
    .m_axi_bready_o    (m_axi_bready),
    .m_axi_bresp_i     (2'b00),
    .m_axi_arvalid_o   (m_axi_arvalid),
    .m_axi_arready_i   (1'b0),
    .m_axi_araddr_o    (m_axi_araddr),
    .m_axi_arprot_o    (m_axi_arprot),
    .m_axi_rvalid_i    (1'b0),
    .m_axi_rready_o    (m_axi_rready),
    .m_axi_rdata_i     (32'd0),
    .m_axi_rresp_i     (2'b00),
    .dbg_halt_req_i    (1'b0),
    .dbg_resume_req_i  (1'b0),
    .dbg_halted_o      (dbg_halted),
    .halted_o          (soc_halted),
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

`endif // TOP_TANG_PRIMER_25K_SV
