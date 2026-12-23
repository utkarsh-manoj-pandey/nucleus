// =============================================================================
// Nucleus 32-bit CPU SoC - Radiona ULX3S board top (Lattice ECP5 LFE5U-12F..85F, CABGA381)
//
// Pins follow the board's published constraint file (github.com/emard/ulx3s, ulx3s_v20.lpf).
//   25 MHz oscillator = SoC clock    FT231X USB-UART = UART0 (console, loader, debugger)
//   BTN_PWRn = reset, FIRE1 = GPIO[0] (serial boot when held)    LED[7:0] = GPIO[15:8] / status
//   GP/GN[0..6] = I2C0, PWM, GPIO[4:1], HIL-Link    config flash = SPI0 / XIP
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

module top_ulx3s #(
  parameter int    TCM_KB        = 96,
  parameter bit    MUL_FAST      = 1'b1,          // ECP5 has hard 18x18 multipliers
  parameter string BOOT_HEX_FILE = "build/fw/bootrom.word.hex"
) (
  input  logic       clk_25mhz,
  input  logic [1:0] btn,
  output logic [7:0] led,
  output logic       ftdi_rxd,                    // FPGA transmits
  input  logic       ftdi_txd,                    // FPGA receives
  output logic       flash_csn,
  output logic       flash_mosi,
  input  logic       flash_miso,
  output logic       flash_holdn,
  output logic       flash_wpn,
  output logic       wifi_gpio0,                  // high keeps the board powered and the ESP32 quiet
  inout  wire  [6:0] gp,
  inout  wire  [6:0] gn
);

  logic rst_n;
  logic [16:0] por_cnt_q = 17'd0;
  always_ff @(posedge clk_25mhz) if (!por_cnt_q[16]) por_cnt_q <= por_cnt_q + 17'd1;

  rst_sync u_rst_sync (.clk_i (clk_25mhz), .async_rst_ni (btn[0]), .pll_lock_i (por_cnt_q[16]), .rst_sync_no (rst_n));

  logic [1:0] fire1_q;
  always_ff @(posedge clk_25mhz) fire1_q <= {fire1_q[0], btn[1]};

  logic [23:0] hb_q;
  always_ff @(posedge clk_25mhz or negedge rst_n) if (!rst_n) hb_q <= '0; else hb_q <= hb_q + 24'd1;

  logic [31:0] gpio_out, gpio_oe;
  logic [3:0]  spi_cs_n, pwm, hil_txd;
  logic        flash_sck, halted, dbg_halted, hil_txc, hil_txv;
  logic        scl_o, scl_oen, sda_o, sda_oen;
  logic        wb_cyc, wb_stb;

  // The configuration clock pin is reachable only through this primitive
  USRMCLK u_mclk (.USRMCLKI (flash_sck), .USRMCLKTS (1'b0));

  assign flash_csn   = spi_cs_n[0];
  assign flash_holdn = 1'b1;
  assign flash_wpn   = 1'b1;
  assign wifi_gpio0  = 1'b1;
  assign led         = {hb_q[23] & ~halted, halted | dbg_halted, gpio_out[13:8]};

  assign gp[0] = (scl_oen && !scl_o) ? 1'b0 : 1'bz;
  assign gn[0] = (sda_oen && !sda_o) ? 1'b0 : 1'bz;
  assign gp[1] = pwm[0];
  assign gn[1] = pwm[1];
  assign gp[2] = gpio_oe[1] ? gpio_out[1] : 1'bz;
  assign gn[2] = gpio_oe[2] ? gpio_out[2] : 1'bz;
  assign gp[3] = gpio_oe[3] ? gpio_out[3] : 1'bz;
  assign gn[3] = gpio_oe[4] ? gpio_out[4] : 1'bz;
  assign {gn[6:4], gp[6:4]} = {hil_txd, hil_txv, hil_txc};   // HIL-Link out; looped back inside

  /* verilator lint_off PINCONNECTEMPTY */
  nucleus_soc_top #(
    .CLK_FREQ_HZ   (25_000_000),
    .TCM_KB        (TCM_KB),
    .MUL_FAST      (MUL_FAST),
    .BOOT_HEX_FILE (BOOT_HEX_FILE)
  ) u_soc (
    .clk_i (clk_25mhz), .rst_ni (rst_n), .board_id_i (8'd0),
    .uart_tx_o (ftdi_rxd), .uart_rx_i (ftdi_txd),
    .gpio_in_i ({27'd0, gn[3], gp[3], gn[2], gp[2], fire1_q[1]}), .gpio_out_o (gpio_out), .gpio_oe_o (gpio_oe),
    .spi_sck_o (flash_sck), .spi_mosi_o (flash_mosi), .spi_miso_i (flash_miso), .spi_cs_no (spi_cs_n),
    .i2c_scl_i (gp[0]), .i2c_scl_o (scl_o), .i2c_scl_oen_o (scl_oen),
    .i2c_sda_i (gn[0]), .i2c_sda_o (sda_o), .i2c_sda_oen_o (sda_oen),
    .hil_tx_clk_o (hil_txc), .hil_tx_data_o (hil_txd), .hil_tx_valid_o (hil_txv),
    .hil_rx_clk_i (hil_txc), .hil_rx_data_i (hil_txd), .hil_rx_valid_i (hil_txv),
    .pwm_o (pwm), .wdt_reset_req_o (),
    .sdram_cke_o (), .sdram_cs_no (), .sdram_ras_no (), .sdram_cas_no (), .sdram_we_no (), .sdram_ba_o (),
    .sdram_addr_o (), .sdram_dqm_o (), .sdram_dq_i (16'd0), .sdram_dq_o (), .sdram_dq_oe_o (),
    .irq_ext_i (24'd0),
    .wb_cyc_o (wb_cyc), .wb_stb_o (wb_stb), .wb_we_o (), .wb_adr_o (), .wb_sel_o (), .wb_dat_o (), .wb_lock_o (),
    .wb_ack_i (1'b0), .wb_err_i (wb_cyc & wb_stb), .wb_dat_i (32'd0),
    .m_axi_awvalid_o (), .m_axi_awready_i (1'b0), .m_axi_awaddr_o (), .m_axi_awprot_o (),
    .m_axi_wvalid_o (), .m_axi_wready_i (1'b0), .m_axi_wdata_o (), .m_axi_wstrb_o (),
    .m_axi_bvalid_i (1'b0), .m_axi_bready_o (), .m_axi_bresp_i (2'b00),
    .m_axi_arvalid_o (), .m_axi_arready_i (1'b0), .m_axi_araddr_o (), .m_axi_arprot_o (),
    .m_axi_rvalid_i (1'b0), .m_axi_rready_o (), .m_axi_rdata_i (32'd0), .m_axi_rresp_i (2'b00),
    .dbg_halt_req_i (1'b0), .dbg_resume_req_i (1'b0), .dbg_halted_o (dbg_halted),
    .halted_o (halted), .exit_code_o (), .sim_exit_valid_o (), .sim_exit_code_o (),
    .wb_commit_valid_o (), .wb_trap_valid_o (), .wb_pc_o (), .wb_instr_o (), .wb_priv_o (), .wb_rd_addr_o (),
    .wb_rd_wdata_o (), .wb_mem_valid_o (), .wb_mem_we_o (), .wb_mem_size_o (), .wb_mem_addr_o (),
    .wb_mem_val_o (), .wb_trap_cause_o (), .wb_trap_tval_o ()
  );
  /* verilator lint_on PINCONNECTEMPTY */

endmodule
