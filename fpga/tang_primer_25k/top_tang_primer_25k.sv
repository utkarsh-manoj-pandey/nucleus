// =============================================================================
// Nucleus 32-bit CPU SoC - Sipeed Tang Primer 25K Dock Board Top (GW5A-LV25MG121)
//
// Every pin used here is cross-checked against Sipeed's own constraint files
// (github.com/sipeed/TangPrimer-25K-example) and the LiteX board definition
// (litex-boards: sipeed_tang_primer_25k.py + extensions/sipeed.py).
//
//   E2        50 MHz oscillator
//   H11 / H10 Dock buttons S1 / S2 (active-low, board pull-up)  S1 = reset
//   B3  / C3  BL616 USB-C UART RX / TX (115200 8N1)
//   E8  / D7  READY / DONE LEDs (dual-purpose config pins, active-low)
//   E6 E7 D6 E5 D5 E4  On-module SPI NOR flash CS/SCK/MOSI/MISO/WP/HOLD (MSPI pins)
//   PMOD J4   HIL-Link TX   (pin n of J4 on board A -> pin n of J5 on board B)
//   PMOD J5   HIL-Link RX
//   PMOD J6   I2C0, GPIO[4:1], PWM0, board-ID strap
//   J3 header Optional Sipeed 32 MB SDR SDRAM module (ENABLE_SDRAM=1)
//
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef TOP_TANG_PRIMER_25K_SV
`define TOP_TANG_PRIMER_25K_SV

module top_tang_primer_25k #(
  parameter int unsigned SYS_CLK_DIV   = 2,            // 1, 2 or 4: SoC clock = 50 MHz / SYS_CLK_DIV
  parameter int unsigned CLK_FREQ_HZ   = 50_000_000 / SYS_CLK_DIV,
  parameter int          TCM_KB        = 64,   // 64 KB uses 43 of the 56 BSRAMs with ROM and I-cache
  parameter bit          ENABLE_FPU    = 1'b0,
  parameter bit          ENABLE_SDRAM  = 1'b0,
  parameter string       BOOT_HEX_FILE = "build/fw/bootrom.word.hex"
) (
  input  logic        clk_50m_i,
  input  logic        btn_s1_ni,         // S1: reset (active-low)
  input  logic        btn_s2_ni,         // S2: user button -> GPIO[0] (reads 1 when pressed)

  output logic        uart_tx_o,
  input  logic        uart_rx_i,

  output logic        led_ready_no,      // heartbeat (blinks while the core runs)
  output logic        led_done_no,       // lit when the core has halted or is in debug halt

  output logic        flash_cs_no,
  output logic        flash_sck_o,
  output logic        flash_mosi_o,
  input  logic        flash_miso_i,
  output logic        flash_wp_no,       // held high: never write-protect asserted by the SoC
  output logic        flash_hold_no,     // held high: never pause the flash

  // PMOD J4: HIL-Link transmit
  output logic        hil_tx_clk_o,
  output logic [3:0]  hil_tx_data_o,
  output logic        hil_tx_valid_o,
  // PMOD J5: HIL-Link receive
  input  logic        hil_rx_clk_i,
  input  logic [3:0]  hil_rx_data_i,
  input  logic        hil_rx_valid_i,

  // PMOD J6: I2C0, GPIO[4:1], PWM0 and the board-ID strap
  inout  wire         i2c_scl_io,
  inout  wire         i2c_sda_io,
  inout  wire  [3:0]  pmod_gpio_io,
  output logic        pwm0_o,
  input  logic        board_id_strap_i,  // open = board #0, jumper to 3V3 = board #1

  // J3: optional Sipeed SDR SDRAM module, 32 MB (CKE is tied high on the module)
  output logic        sdram_clk_o,
  output logic        sdram_cs_no,
  output logic        sdram_ras_no,
  output logic        sdram_cas_no,
  output logic        sdram_we_no,
  output logic [1:0]  sdram_ba_o,
  output logic [12:0] sdram_addr_o,
  output logic [1:0]  sdram_dqm_o,
  inout  wire  [15:0] sdram_dq_io
);

  // SoC clock: the 50 MHz crystal divided by SYS_CLK_DIV (2 -> 25 MHz, 4 -> 12.5 MHz) with a
  // hard CLKDIV. Measured timing is in docs/FPGA_BRINGUP_AND_HIL_GUIDE.md.
  logic sys_clk, rst_sync_n;
  generate
    if (SYS_CLK_DIV == 1) begin : g_div1
      assign sys_clk = clk_50m_i;
    end else begin : g_clkdiv
      // Gowin hard clock divider: the output is a real clock network (no skew, no hold
      // problems), unlike a flip-flop-generated clock.
      CLKDIV #(.DIV_MODE(SYS_CLK_DIV == 2 ? "2" : "4")) u_clkdiv (
        .HCLKIN (clk_50m_i),
        .RESETN (1'b1),
        .CALIB  (1'b0),
        .CLKOUT (sys_clk)
      );
    end
  endgenerate

  // Power-on reset stretcher: holds reset for 2^16 cycles (2.6 ms) after configuration
  // so the SPI flash and BL616 UART bridge are ready before the boot ROM talks to them.
  logic [16:0] por_cnt_q = 17'd0;
  always_ff @(posedge sys_clk) begin
    if (!por_cnt_q[16]) por_cnt_q <= por_cnt_q + 17'd1;
  end

  rst_sync u_rst_sync (
    .clk_i        (sys_clk),
    .async_rst_ni (btn_s1_ni),        // S1 is active-low: released = 1 = run
    .pll_lock_i   (por_cnt_q[16]),
    .rst_sync_no  (rst_sync_n)
  );

  // 2-FF synchronizers for asynchronous inputs that are not already synchronized in RTL
  logic [1:0] btn_s2_sync_q, strap_sync_q;
  always_ff @(posedge sys_clk) begin
    strap_sync_q  <= {strap_sync_q[0], board_id_strap_i};
  end
  // These two sit next to the chip's GSR cell on purpose. That cell takes the reset wire
  // LSR0 of tile X89Y28, but nextpnr does not know it and may place flip-flops with another
  // reset there; routing then stops with "attempting to reserve sink input path wire
  // 'X89Y28/LSR0'". Flip-flops without a reset are safe there. The Gowin IDE ignores BEL.
  (* BEL = "X89Y28/DFF0" *) DFF u_btn_s2_sync0 (.CLK(sys_clk), .D(~btn_s2_ni),       .Q(btn_s2_sync_q[0]));
  (* BEL = "X89Y28/DFF1" *) DFF u_btn_s2_sync1 (.CLK(sys_clk), .D(btn_s2_sync_q[0]), .Q(btn_s2_sync_q[1]));

  logic [24:0] hb_cnt_q;
  always_ff @(posedge sys_clk or negedge rst_sync_n) begin
    if (!rst_sync_n) hb_cnt_q <= 25'd0;
    else             hb_cnt_q <= hb_cnt_q + 25'd1;
  end

  logic [31:0] gpio_in, gpio_out, gpio_oe;
  logic [3:0]  spi_cs_n;
  logic        i2c_scl_o, i2c_scl_oen, i2c_sda_o, i2c_sda_oen;
  logic [15:0] sdram_dq_o;
  logic        sdram_dq_oe, sdram_cke_unused;
  logic [3:0]  soc_pwm;
  logic        soc_halted, dbg_halted, wdt_reset_req;

  assign led_ready_no  = ~(hb_cnt_q[23] & ~soc_halted);   // ~1.5 Hz blink at 25 MHz while running
  assign led_done_no   = ~(soc_halted | dbg_halted);
  assign flash_cs_no   = spi_cs_n[0];
  assign flash_wp_no   = 1'b1;
  assign flash_hold_no = 1'b1;
  assign pwm0_o        = soc_pwm[0];

  // The SDRAM's clock is the inverted SoC clock. It has to leave through an output DDR cell:
  // CLKDIV reaches only the clock network, so a plain "~sys_clk" can never be routed.
  // D0 is driven while the clock is high, D1 while it is low.
  generate
    if (ENABLE_SDRAM) begin : g_sdram_clk
      ODDR u_oddr (.CLK (sys_clk), .D0 (1'b0), .D1 (1'b1), .TX (1'b0), .Q0 (sdram_clk_o), .Q1 ());
    end else begin : g_no_sdram_clk
      assign sdram_clk_o = 1'b0;
    end
  endgenerate

  assign gpio_in[0]    = btn_s2_sync_q[1];
  assign gpio_in[4:1]  = pmod_gpio_io;               // synchronized inside periph_gpio
  assign gpio_in[31:5] = 27'd0;

  genvar gi;
  generate
    for (gi = 0; gi < 4; gi++) begin : g_pmod_gpio
      assign pmod_gpio_io[gi] = gpio_oe[gi + 1] ? gpio_out[gi + 1] : 1'bz;
    end
    for (gi = 0; gi < 16; gi++) begin : g_sdram_dq
      assign sdram_dq_io[gi] = (ENABLE_SDRAM && sdram_dq_oe) ? sdram_dq_o[gi] : 1'bz;
    end
  endgenerate

  // Open-drain I2C: drive low only, release to the external pull-up otherwise
  assign i2c_scl_io = (i2c_scl_oen && !i2c_scl_o) ? 1'b0 : 1'bz;
  assign i2c_sda_io = (i2c_sda_oen && !i2c_sda_o) ? 1'b0 : 1'bz;

  // Unused expansion-bus and trace outputs
  logic        wb_cyc, wb_stb, wb_we, wb_lock;
  logic [31:0] wb_adr, wb_dat;
  logic [3:0]  wb_sel;
  logic        m_axi_awvalid, m_axi_wvalid, m_axi_bready, m_axi_arvalid, m_axi_rready;
  logic [31:0] m_axi_awaddr, m_axi_wdata, m_axi_araddr;
  logic [2:0]  m_axi_awprot, m_axi_arprot;
  logic [3:0]  m_axi_wstrb;
  logic        sim_exit_valid;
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
    .board_id_i        ({7'd0, strap_sync_q[1]}),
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
    .sdram_cke_o       (sdram_cke_unused),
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
    .wb_err_i          (wb_cyc & wb_stb),   // no expansion bus on this board: bus error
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
