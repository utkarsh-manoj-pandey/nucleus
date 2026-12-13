// =============================================================================
// Nucleus 32-bit CPU SoC - Dual-Board Tang Primer 25K PMOD HIL Testbench
// Instantiates Board #0 (Initiator, 50.0 MHz) & Board #1 (Responder, ~49.5 MHz)
// wired over physical crossed PMOD HIL_LINK (0xF000_8000 + IRQ7)
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`timescale 1ns/1ps

module tb_dual_board_hil;

  logic clk_b0 = 1'b0;
  logic clk_b1 = 1'b0;
  logic rst_n  = 1'b0;

  // Independent slightly asynchronous crystal oscillators (50.0 MHz vs 49.5 MHz)
  always #10.000 clk_b0 = ~clk_b0;
  always #10.101 clk_b1 = ~clk_b1;

  // Crossed PMOD HIL wires
  logic       b0_tx_clk, b0_tx_valid;
  logic [3:0] b0_tx_data;
  logic       b1_tx_clk, b1_tx_valid;
  logic [3:0] b1_tx_data;

  logic b0_halted, b1_halted;
  logic [31:0] b0_exit, b1_exit;
  logic b0_uart_tx, b1_uart_tx;
  logic [31:0] b0_gpio_out, b0_gpio_oe, b1_gpio_out, b1_gpio_oe;
  logic b0_sck, b0_mosi, b1_sck, b1_mosi;
  logic [3:0] b0_cs, b1_cs;
  logic b0_scl_o, b0_scl_oen, b0_sda_o, b0_sda_oen;
  logic b1_scl_o, b1_scl_oen, b1_sda_o, b1_sda_oen;

  logic [3:0]  unused_pwm0, unused_pwm1;
  logic        unused_wdt0, unused_wdt1;
  logic [15:0] unused_dq0, unused_dq1;
  logic [12:0] unused_a0, unused_a1;
  logic [1:0]  unused_ba0, unused_dqm0, unused_ba1, unused_dqm1;
  logic        unused_cke0, unused_cs0, unused_ras0, unused_cas0, unused_we0, unused_oe0;
  logic        unused_cke1, unused_cs1, unused_ras1, unused_cas1, unused_we1, unused_oe1;

  nucleus_soc_top #(
    .CLK_FREQ_HZ   (50_000_000),
    .SIM_FAST_UART (1'b1)
  ) u_board0 (
    .clk_i             (clk_b0),
    .rst_ni            (rst_n),
    .board_id_i        (8'd0),
    .uart_tx_o         (b0_uart_tx),
    .uart_rx_i         (1'b1),
    .gpio_in_i         (32'd0),
    .gpio_out_o        (b0_gpio_out),
    .gpio_oe_o         (b0_gpio_oe),
    .spi_sck_o         (b0_sck),
    .spi_mosi_o        (b0_mosi),
    .spi_miso_i        (1'b1),
    .spi_cs_no         (b0_cs),
    .i2c_scl_i         (1'b1), .i2c_scl_o(b0_scl_o), .i2c_scl_oen_o(b0_scl_oen),
    .i2c_sda_i         (1'b1), .i2c_sda_o(b0_sda_o), .i2c_sda_oen_o(b0_sda_oen),
    .hil_tx_clk_o      (b0_tx_clk),
    .hil_tx_data_o     (b0_tx_data),
    .hil_tx_valid_o    (b0_tx_valid),
    .hil_rx_clk_i      (b1_tx_clk),
    .hil_rx_data_i     (b1_tx_data),
    .hil_rx_valid_i    (b1_tx_valid),
    .pwm_o             (unused_pwm0),
    .wdt_reset_req_o   (unused_wdt0),
    .sdram_cke_o(unused_cke0), .sdram_cs_no(unused_cs0), .sdram_ras_no(unused_ras0),
    .sdram_cas_no(unused_cas0), .sdram_we_no(unused_we0), .sdram_ba_o(unused_ba0),
    .sdram_addr_o(unused_a0), .sdram_dqm_o(unused_dqm0), .sdram_dq_i(16'd0),
    .sdram_dq_o(unused_dq0), .sdram_dq_oe_o(unused_oe0),
    .irq_ext_i         (24'd0),
    .wb_ack_i(1'b0), .wb_err_i(1'b0), .wb_dat_i(32'd0),
    .m_axi_awready_i(1'b0), .m_axi_wready_i(1'b0), .m_axi_bvalid_i(1'b0), .m_axi_bresp_i(2'b0),
    .m_axi_arready_i(1'b0), .m_axi_rvalid_i(1'b0), .m_axi_rdata_i(32'd0), .m_axi_rresp_i(2'b0),
    .dbg_halt_req_i(1'b0), .dbg_resume_req_i(1'b0),
    .halted_o(b0_halted), .exit_code_o(b0_exit)
  );

  nucleus_soc_top #(
    .CLK_FREQ_HZ   (49_500_000),
    .SIM_FAST_UART (1'b1)
  ) u_board1 (
    .clk_i             (clk_b1),
    .rst_ni            (rst_n),
    .board_id_i        (8'd1),
    .uart_tx_o         (b1_uart_tx),
    .uart_rx_i         (1'b1),
    .gpio_in_i         (32'd0),
    .gpio_out_o        (b1_gpio_out),
    .gpio_oe_o         (b1_gpio_oe),
    .spi_sck_o         (b1_sck),
    .spi_mosi_o        (b1_mosi),
    .spi_miso_i        (1'b1),
    .spi_cs_no         (b1_cs),
    .i2c_scl_i         (1'b1), .i2c_scl_o(b1_scl_o), .i2c_scl_oen_o(b1_scl_oen),
    .i2c_sda_i         (1'b1), .i2c_sda_o(b1_sda_o), .i2c_sda_oen_o(b1_sda_oen),
    .hil_tx_clk_o      (b1_tx_clk),
    .hil_tx_data_o     (b1_tx_data),
    .hil_tx_valid_o    (b1_tx_valid),
    .hil_rx_clk_i      (b0_tx_clk),
    .hil_rx_data_i     (b0_tx_data),
    .hil_rx_valid_i    (b0_tx_valid),
    .pwm_o             (unused_pwm1),
    .wdt_reset_req_o   (unused_wdt1),
    .sdram_cke_o(unused_cke1), .sdram_cs_no(unused_cs1), .sdram_ras_no(unused_ras1),
    .sdram_cas_no(unused_cas1), .sdram_we_no(unused_we1), .sdram_ba_o(unused_ba1),
    .sdram_addr_o(unused_a1), .sdram_dqm_o(unused_dqm1), .sdram_dq_i(16'd0),
    .sdram_dq_o(unused_dq1), .sdram_dq_oe_o(unused_oe1),
    .irq_ext_i         (24'd0),
    .wb_ack_i(1'b0), .wb_err_i(1'b0), .wb_dat_i(32'd0),
    .m_axi_awready_i(1'b0), .m_axi_wready_i(1'b0), .m_axi_bvalid_i(1'b0), .m_axi_bresp_i(2'b0),
    .m_axi_arready_i(1'b0), .m_axi_rvalid_i(1'b0), .m_axi_rdata_i(32'd0), .m_axi_rresp_i(2'b0),
    .dbg_halt_req_i(1'b0), .dbg_resume_req_i(1'b0),
    .halted_o(b1_halted), .exit_code_o(b1_exit)
  );

  string boot_hex = "";
  int    cyc = 0;

  initial begin
    if ($value$plusargs("BOOT_HEX=%s", boot_hex)) begin
      $readmemh(boot_hex, u_board0.u_boot_rom.rom_mem);
      $readmemh(boot_hex, u_board1.u_boot_rom.rom_mem);
    end
    rst_n = 1'b0;
    repeat (6) @(posedge clk_b0);
    rst_n = 1'b1;
  end

  always_ff @(posedge clk_b0) begin
    if (rst_n) begin
      cyc <= cyc + 1;
      if (b0_halted && b1_halted) begin
        if (b0_exit == 32'd0 && b1_exit == 32'd0) begin
          $display("[DUAL-HIL-TB] PASS: Board #0 and Board #1 completed PMOD PING-PONG in %0d cycles!", cyc);
          $finish;
        end else begin
          $fatal(1, "[DUAL-HIL-TB] FAIL: b0_exit=%0d b1_exit=%0d", b0_exit, b1_exit);
        end
      end else if (cyc > 50000) begin
        $fatal(1, "[DUAL-HIL-TB] TIMEOUT (b0_halted=%0b b1_halted=%0b)", b0_halted, b1_halted);
      end
    end
  end

endmodule
