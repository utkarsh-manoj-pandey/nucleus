// =============================================================================
// Nucleus virtual board: the synthesizable SoC with a serial console and an SPI NOR flash,
// for Verilator. sim/virtual_board.cpp provides the clock, the flash contents and a
// pseudo-terminal, so scripts/nucleus_load.py and scripts/nucleus_dbg.py work on it exactly
// as they do on hardware. Same RTL, same boot ROM, no simulation shortcuts.
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

module virtual_board #(
  // 16 clocks per UART bit at 115200 baud: the fastest serial line the RTL supports well,
  // which keeps the simulated board responsive. Firmware reads this value from SYSCTRL.
  parameter int unsigned CLK_FREQ_HZ = 1_843_200,
  parameter int          TCM_KB      = 64,
  parameter bit          ENABLE_FPU  = 1'b0
) (
  input  logic        clk_i,
  input  logic        rst_ni,
  output logic        uart_tx_o,
  input  logic        uart_rx_i,
  output logic        flash_sck_o,
  output logic        flash_mosi_o,
  input  logic        flash_miso_i,
  output logic        flash_cs_no,
  input  logic [7:0]  gpio_in_i,
  output logic [31:0] gpio_out_o,
  output logic [3:0]  pwm_o,
  output logic        halted_o,
  output logic        dbg_halted_o,
  output logic [31:0] exit_code_o,
  output logic        sim_exit_valid_o,
  output logic [31:0] sim_exit_code_o
);

  logic [3:0] cs_n;
  logic       hil_clk, hil_valid, wb_cyc, wb_stb;
  logic [3:0] hil_data;
  logic [31:0] wb_adr;
  assign flash_cs_no = cs_n[0];

  /* verilator lint_off PINCONNECTEMPTY */
  nucleus_soc_top #(
    .CLK_FREQ_HZ  (CLK_FREQ_HZ),
    .DEFAULT_BAUD (115_200),
    .TCM_KB       (TCM_KB),
    .ENABLE_FPU   (ENABLE_FPU)
  ) u_soc (
    .clk_i, .rst_ni,
    .board_id_i        (8'h56),                       // 'V'
    .uart_tx_o, .uart_rx_i,
    .gpio_in_i         ({24'd0, gpio_in_i}), .gpio_out_o, .gpio_oe_o (),
    .spi_sck_o         (flash_sck_o), .spi_mosi_o (flash_mosi_o), .spi_miso_i (flash_miso_i), .spi_cs_no (cs_n),
    .i2c_scl_i         (1'b1), .i2c_scl_o (), .i2c_scl_oen_o (),
    .i2c_sda_i         (1'b1), .i2c_sda_o (), .i2c_sda_oen_o (),
    .hil_tx_clk_o      (hil_clk), .hil_tx_data_o (hil_data), .hil_tx_valid_o (hil_valid),
    .hil_rx_clk_i      (hil_clk), .hil_rx_data_i (hil_data), .hil_rx_valid_i (hil_valid),   // loopback cable
    .pwm_o, .wdt_reset_req_o (),
    .sdram_cke_o (), .sdram_cs_no (), .sdram_ras_no (), .sdram_cas_no (), .sdram_we_no (), .sdram_ba_o (),
    .sdram_addr_o (), .sdram_dqm_o (), .sdram_dq_i (16'd0), .sdram_dq_o (), .sdram_dq_oe_o (),
    .irq_ext_i         (24'd0),
    .wb_cyc_o          (wb_cyc), .wb_stb_o (wb_stb), .wb_we_o (), .wb_adr_o (wb_adr), .wb_sel_o (), .wb_dat_o (),
    // Nothing is on the expansion bus: a bus error, or no answer at all from 0xE000_0000 up
    .wb_lock_o         (), .wb_ack_i (1'b0), .wb_err_i (wb_cyc & wb_stb & (wb_adr[31:29] != 3'b111)), .wb_dat_i (32'd0),
    .m_axi_awvalid_o (), .m_axi_awready_i (1'b0), .m_axi_awaddr_o (), .m_axi_awprot_o (),
    .m_axi_wvalid_o (), .m_axi_wready_i (1'b0), .m_axi_wdata_o (), .m_axi_wstrb_o (),
    .m_axi_bvalid_i (1'b0), .m_axi_bready_o (), .m_axi_bresp_i (2'b00),
    .m_axi_arvalid_o (), .m_axi_arready_i (1'b0), .m_axi_araddr_o (), .m_axi_arprot_o (),
    .m_axi_rvalid_i (1'b0), .m_axi_rready_o (), .m_axi_rdata_i (32'd0), .m_axi_rresp_i (2'b00),
    .dbg_halt_req_i (1'b0), .dbg_resume_req_i (1'b0), .dbg_halted_o,
    .halted_o, .exit_code_o, .sim_exit_valid_o, .sim_exit_code_o,
    .wb_commit_valid_o (), .wb_trap_valid_o (), .wb_pc_o (), .wb_instr_o (), .wb_priv_o (), .wb_rd_addr_o (),
    .wb_rd_wdata_o (), .wb_mem_valid_o (), .wb_mem_we_o (), .wb_mem_size_o (), .wb_mem_addr_o (),
    .wb_mem_val_o (), .wb_trap_cause_o (), .wb_trap_tval_o ()
  );
  /* verilator lint_on PINCONNECTEMPTY */

  // Loaded on the first clock edge, after every memory has run its own initial block
  string boot_hex;
  bit    loaded = 1'b0;
  always @(posedge clk_i) if (!loaded) begin
    loaded <= 1'b1;
    if (!$value$plusargs("BOOT_HEX=%s", boot_hex)) $fatal(1, "+BOOT_HEX=<bootrom.word.hex> is required");
    $readmemh(boot_hex, u_soc.u_boot_rom.rom_mem);
  end

endmodule
