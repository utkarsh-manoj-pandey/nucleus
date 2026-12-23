// =============================================================================
// Nucleus 32-bit CPU SoC - Top-Level SystemVerilog Testbench & Cosim Tracer
// Simulates Boot ROM, ITCM/DTCM, behavioral Wishbone SDRAM/Flash, UART0,
// and writes CommitRecord JSONL compatible with `python3 -m manuscript cosim`
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`timescale 1ns/1ps

module tb_nucleus_soc #(
  parameter bit MUL_FAST = 1'b0,
  parameter bit ENABLE_FPU = 1'b0,
  parameter bit EXT_AXI  = 1'b0,  // 1: expansion port = AXI4-Lite, with random handshake delays
  parameter bit ENABLE_SDRAM = 1'b0  // 1: 0x2000_0000 is the on-chip controller and an SDRAM chip model
);

  logic        clk = 1'b0;
  logic        rst_n = 1'b0;
  logic [7:0]  board_id = 8'd0;

  always #10 clk = ~clk; // 50 MHz

  logic        uart_tx, uart_rx = 1'b1;
  logic [31:0] gpio_in = 32'd0, gpio_out, gpio_oe;
  logic        spi_sck, spi_mosi, spi_miso = 1'b1;
  logic [3:0]  spi_cs_n;
  logic        i2c_scl_o, i2c_scl_oen, i2c_sda_o, i2c_sda_oen;
  logic        hil_tx_clk, hil_tx_valid;
  logic [3:0]  hil_tx_data;

  logic        sdram_cke, sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n, sdram_dq_oe;
  logic [1:0]  sdram_ba, sdram_dqm;
  logic [12:0] sdram_addr;
  logic [15:0] sdram_dq_o, sdram_dq_i;

  // Wishbone B4 behavioral backing memory (64 KB SDRAM @ 0x2000_0000 + 64 KB XIP @ 0x3000_0000)
  logic        wb_cyc, wb_stb, wb_we, wb_lock, wb_ack, wb_err;
  logic [31:0] wb_adr, wb_dat_o, wb_dat_i;
  logic [3:0]  wb_sel;

  logic        m_axi_awvalid, m_axi_wvalid, m_axi_bready, m_axi_arvalid, m_axi_rready;
  logic [31:0] m_axi_awaddr, m_axi_wdata, m_axi_araddr;
  logic [2:0]  m_axi_awprot, m_axi_arprot;
  logic [3:0]  m_axi_wstrb;

  logic        dbg_halted, halted, sim_exit_valid, wdt_reset_req;
  logic        dbg_halt_req = 1'b0, dbg_resume_req = 1'b0;
  logic [3:0]  pwm_o;
  logic [31:0] exit_code, sim_exit_code;

  logic        wb_commit_valid, wb_trap_valid, wb_priv, wb_mem_valid, wb_mem_we;
  logic [31:0] wb_pc, wb_instr, wb_rd_wdata, wb_mem_addr, wb_mem_val, wb_trap_cause, wb_trap_tval;
  logic [4:0]  wb_rd_addr;
  logic [1:0]  wb_mem_size;

  // Behavioral Wishbone RAM backing 0x2000_0000 and 0x3000_0000 in RTL cosim
  logic [31:0] wb_sdram_mem [0:16383];
  logic [31:0] wb_flash_mem [0:16383];
  int          wb_wait   = 0;      // +WB_JITTER: random wait states on the expansion bus
  bit          wb_jitter = 1'b0;

  // Memory-side request: straight from Wishbone, or from the AXI4-Lite slave below
  logic        ax_cyc, ax_we;
  logic [31:0] ax_adr, ax_dat;
  logic [3:0]  ax_sel;
  wire         mem_cyc   = EXT_AXI ? ax_cyc : wb_cyc;
  wire         mem_stb   = EXT_AXI ? ax_cyc : wb_stb;
  wire         mem_we    = EXT_AXI ? ax_we  : wb_we;
  wire  [31:0] mem_adr   = EXT_AXI ? ax_adr : wb_adr;
  wire  [3:0]  mem_sel   = EXT_AXI ? ax_sel : wb_sel;
  wire  [31:0] mem_dat_o = EXT_AXI ? ax_dat : wb_dat_o;
  logic        mem_ack, mem_err;
  logic [31:0] mem_dat_i;
  assign wb_ack   = mem_ack & !EXT_AXI;
  assign wb_err   = mem_err & !EXT_AXI;
  assign wb_dat_i = mem_dat_i;

  // AXI4-Lite slave: address and data may arrive in either order; ready and response are
  // delayed at random. The assertions check the master: VALID and payload must hold until READY.
  logic        aw_got = 1'b0, w_got = 1'b0, ar_got = 1'b0;
  logic        axi_awready = 1'b0, axi_wready = 1'b0, axi_arready = 1'b0;
  logic        axi_bvalid = 1'b0, axi_rvalid = 1'b0, rsp_pend = 1'b0;
  logic [1:0]  axi_resp = 2'b00;
  logic [31:0] axi_rdata = 32'd0;
  logic [2:0]  prev_valid = 3'b000;
  logic [99:0] prev_payload = '0;
  int unsigned axi_transfers = 0;
  assign ax_cyc = ((aw_got & w_got) | ar_got) & !rsp_pend & !axi_bvalid & !axi_rvalid;
  assign ax_we  = !ar_got;
  if (EXT_AXI) begin : g_axi_slave
    always_ff @(posedge clk) begin
      axi_awready <= 1'($urandom_range(0, 1));
      axi_wready  <= 1'($urandom_range(0, 1));
      axi_arready <= 1'($urandom_range(0, 1));
      if (m_axi_awvalid && axi_awready) begin aw_got <= 1'b1; ax_adr <= m_axi_awaddr; end
      if (m_axi_wvalid && axi_wready)   begin w_got <= 1'b1; ax_dat <= m_axi_wdata; ax_sel <= m_axi_wstrb; end
      if (m_axi_arvalid && axi_arready) begin ar_got <= 1'b1; ax_adr <= m_axi_araddr; ax_sel <= 4'hF; end
      if (ax_cyc && (mem_ack || mem_err)) begin
        rsp_pend  <= 1'b1;
        axi_resp  <= mem_err ? 2'b10 : 2'b00;
        axi_rdata <= mem_dat_i;
      end
      if (rsp_pend && ($urandom_range(0, 2) == 0)) begin
        rsp_pend   <= 1'b0;
        axi_rvalid <= ar_got;
        axi_bvalid <= !ar_got;
      end
      if (axi_rvalid && m_axi_rready) begin axi_rvalid <= 1'b0; ar_got <= 1'b0; axi_transfers <= axi_transfers + 1; end
      if (axi_bvalid && m_axi_bready) begin axi_bvalid <= 1'b0; aw_got <= 1'b0; w_got <= 1'b0; axi_transfers <= axi_transfers + 1; end

      prev_valid   <= {m_axi_awvalid & !axi_awready, m_axi_wvalid & !axi_wready, m_axi_arvalid & !axi_arready};
      prev_payload <= {m_axi_awaddr, m_axi_wdata, m_axi_wstrb, m_axi_araddr};
      if (rst_n) begin
        if (prev_valid[2] && !(m_axi_awvalid && m_axi_awaddr == prev_payload[99:68]))
          $fatal(1, "AXI: AWVALID or AWADDR changed before AWREADY");
        if (prev_valid[1] && !(m_axi_wvalid && {m_axi_wdata, m_axi_wstrb} == prev_payload[67:32]))
          $fatal(1, "AXI: WVALID, WDATA or WSTRB changed before WREADY");
        if (prev_valid[0] && !(m_axi_arvalid && m_axi_araddr == prev_payload[31:0]))
          $fatal(1, "AXI: ARVALID or ARADDR changed before ARREADY");
        if ((m_axi_awvalid && aw_got) || (m_axi_wvalid && w_got) || (m_axi_arvalid && ar_got))
          $fatal(1, "AXI: new request while the previous one is unanswered");
      end
    end
    final $display("[TB] axi_transfers=%0d", axi_transfers);
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      mem_ack   <= 1'b0;
      mem_err   <= 1'b0;
      mem_dat_i <= 32'd0;
    end else begin
      mem_ack <= 1'b0;
      mem_err <= 1'b0;
      if (mem_cyc && mem_stb && !mem_ack && !mem_err && (wb_wait != 0)) begin
        wb_wait <= wb_wait - 1;
      end else if (mem_cyc && mem_stb && !mem_ack && !mem_err) begin
        if (wb_jitter) wb_wait <= $urandom_range(0, 1) * $urandom_range(0, 7);
        if (mem_adr[31:16] == 16'h2000) begin
          mem_ack <= 1'b1;
          if (mem_we) begin
            if (mem_sel[0]) wb_sdram_mem[mem_adr[15:2]][7:0]   <= mem_dat_o[7:0];
            if (mem_sel[1]) wb_sdram_mem[mem_adr[15:2]][15:8]  <= mem_dat_o[15:8];
            if (mem_sel[2]) wb_sdram_mem[mem_adr[15:2]][23:16] <= mem_dat_o[23:16];
            if (mem_sel[3]) wb_sdram_mem[mem_adr[15:2]][31:24] <= mem_dat_o[31:24];
          end else begin
            mem_dat_i <= wb_sdram_mem[mem_adr[15:2]];
          end
        end else if (mem_adr[31:23] == 9'h060) begin   // 0x3000_0000..0x307F_FFFF (8 MB XIP window, 64 KB aliased)
          mem_ack <= 1'b1;
          if (mem_we) begin
            if (mem_sel[0]) wb_flash_mem[mem_adr[15:2]][7:0]   <= mem_dat_o[7:0];
            if (mem_sel[1]) wb_flash_mem[mem_adr[15:2]][15:8]  <= mem_dat_o[15:8];
            if (mem_sel[2]) wb_flash_mem[mem_adr[15:2]][23:16] <= mem_dat_o[23:16];
            if (mem_sel[3]) wb_flash_mem[mem_adr[15:2]][31:24] <= mem_dat_o[31:24];
          end else begin
            mem_dat_i <= wb_flash_mem[mem_adr[15:2]];
          end
        end else begin
          mem_err <= 1'b1;
        end
      end
    end
  end

  nucleus_soc_top #(
    .CLK_FREQ_HZ      (50_000_000),
    .DEFAULT_BAUD     (115_200),
    .TCM_KB           (96),
    .ENABLE_FPU       (ENABLE_FPU),
    .MUL_FAST         (MUL_FAST),
    .ENABLE_SDRAM     (ENABLE_SDRAM),
    .EXT_BUS_AXI4LITE (EXT_AXI),
    .EXT_XIP_OVERRIDE (1'b1),
    .SIM_FAST_UART    (1'b1),
    .SDRAM_FAST_INIT  (1'b1),
    .BOOT_HEX_FILE    ("")
  ) dut (
    .clk_i             (clk),
    .rst_ni            (rst_n),
    .board_id_i        (board_id),
    .uart_tx_o         (uart_tx),
    .uart_rx_i         (uart_rx),
    .gpio_in_i         (gpio_in),
    .gpio_out_o        (gpio_out),
    .gpio_oe_o         (gpio_oe),
    .spi_sck_o         (spi_sck),
    .spi_mosi_o        (spi_mosi),
    .spi_miso_i        (spi_miso),
    .spi_cs_no         (spi_cs_n),
    .i2c_scl_i         (1'b1),
    .i2c_scl_o         (i2c_scl_o),
    .i2c_scl_oen_o     (i2c_scl_oen),
    .i2c_sda_i         (1'b1),
    .i2c_sda_o         (i2c_sda_o),
    .i2c_sda_oen_o     (i2c_sda_oen),
    .hil_tx_clk_o      (hil_tx_clk),
    .hil_tx_data_o     (hil_tx_data),
    .hil_tx_valid_o    (hil_tx_valid),
    .hil_rx_clk_i      (hil_tx_clk),   // External PMOD loopback
    .hil_rx_data_i     (hil_tx_data),
    .hil_rx_valid_i    (hil_tx_valid),
    .pwm_o             (pwm_o),
    .wdt_reset_req_o   (wdt_reset_req),
    .sdram_cke_o       (sdram_cke),
    .sdram_cs_no       (sdram_cs_n),
    .sdram_ras_no      (sdram_ras_n),
    .sdram_cas_no      (sdram_cas_n),
    .sdram_we_no       (sdram_we_n),
    .sdram_ba_o        (sdram_ba),
    .sdram_addr_o      (sdram_addr),
    .sdram_dqm_o       (sdram_dqm),
    .sdram_dq_i        (sdram_dq_i),
    .sdram_dq_o        (sdram_dq_o),
    .sdram_dq_oe_o     (sdram_dq_oe),
    .irq_ext_i         (24'd0),
    .wb_cyc_o          (wb_cyc),
    .wb_stb_o          (wb_stb),
    .wb_we_o           (wb_we),
    .wb_adr_o          (wb_adr),
    .wb_sel_o          (wb_sel),
    .wb_dat_o          (wb_dat_o),
    .wb_lock_o         (wb_lock),
    .wb_ack_i          (wb_ack),
    .wb_err_i          (wb_err),
    .wb_dat_i          (wb_dat_i),
    .m_axi_awvalid_o   (m_axi_awvalid),
    .m_axi_awready_i   (axi_awready),
    .m_axi_awaddr_o    (m_axi_awaddr),
    .m_axi_awprot_o    (m_axi_awprot),
    .m_axi_wvalid_o    (m_axi_wvalid),
    .m_axi_wready_i    (axi_wready),
    .m_axi_wdata_o     (m_axi_wdata),
    .m_axi_wstrb_o     (m_axi_wstrb),
    .m_axi_bvalid_i    (axi_bvalid),
    .m_axi_bready_o    (m_axi_bready),
    .m_axi_bresp_i     (axi_resp),
    .m_axi_arvalid_o   (m_axi_arvalid),
    .m_axi_arready_i   (axi_arready),
    .m_axi_araddr_o    (m_axi_araddr),
    .m_axi_arprot_o    (m_axi_arprot),
    .m_axi_rvalid_i    (axi_rvalid),
    .m_axi_rready_o    (m_axi_rready),
    .m_axi_rdata_i     (axi_rdata),
    .m_axi_rresp_i     (axi_resp),
    .dbg_halt_req_i    (dbg_halt_req),
    .dbg_resume_req_i  (dbg_resume_req),
    .dbg_halted_o      (dbg_halted),
    .halted_o          (halted),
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

  if (ENABLE_SDRAM) begin : g_sdram_chip
    sdram_model #(.T_INIT(300.0)) u_chip (              // SDRAM_FAST_INIT shortens the power-up delay
      .clk_i(!clk), .cke_i(sdram_cke), .cs_ni(sdram_cs_n), .ras_ni(sdram_ras_n), .cas_ni(sdram_cas_n),
      .we_ni(sdram_we_n), .ba_i(sdram_ba), .dqm_i(sdram_dqm), .addr_i(sdram_addr),
      .dq_i(sdram_dq_o), .dq_oe_i(sdram_dq_oe), .dq_o(sdram_dq_i)
    );
  end else begin : g_no_sdram_chip
    assign sdram_dq_i = 16'd0;
  end

  // +DBG_STORM: halt and resume the core at random moments. Architecturally invisible, so the
  // retirement trace must still match the golden model exactly.
  int          dbg_halts = 0;
  initial if ($test$plusargs("DBG_STORM")) begin
    wait (rst_n);
    forever begin
      repeat ($urandom_range(1, 150)) @(posedge clk);
      dbg_halt_req <= 1'b1;
      do @(posedge clk); while (!dbg_halted);
      dbg_halt_req <= 1'b0;
      dbg_halts++;
      repeat ($urandom_range(1, 12)) @(posedge clk);
      dbg_resume_req <= 1'b1;
      @(posedge clk);
      dbg_resume_req <= 1'b0;
    end
  end

  int          cosim_fd = 0;
  longint      sim_cycle = 0;
  longint      max_cycles = 200000;
  string       boot_hex_path = "";
  string       tcm_hex_path  = "";
  string       flash_hex_path = "";
  string       sdram_hex_path = "";
  string       cosim_path    = "";
  logic [31:0] term_exit_code = 32'd0;

  initial begin
    for (int i = 0; i < 16384; i++) begin
      wb_sdram_mem[i] = 32'd0;
      wb_flash_mem[i] = 32'd0;
    end
    if ($value$plusargs("BOOT_HEX=%s", boot_hex_path)) begin
      $readmemh(boot_hex_path, dut.u_boot_rom.rom_mem);
    end
    // Optional SPI-flash contents (64 KB window, aliased across 0x3000_0000..: so an
    // image at index 0 is seen at both 0x3020_0000 and 0x3030_0000 by the boot ROM)
    if ($value$plusargs("FLASH_HEX=%s", flash_hex_path)) begin
      $readmemh(flash_hex_path, wb_flash_mem);
    end
    if ($value$plusargs("SDRAM_HEX=%s", sdram_hex_path)) begin
      $readmemh(sdram_hex_path, wb_sdram_mem);
    end
    wb_jitter = $test$plusargs("WB_JITTER");
    if ($value$plusargs("TCM_HEX=%s", tcm_hex_path)) begin
      $readmemh(tcm_hex_path, dut.u_tcm_ram.g_bank[0].mem);
    end
    if ($value$plusargs("COSIM_LOG=%s", cosim_path)) begin
      cosim_fd = $fopen(cosim_path, "w");
    end
    void'($value$plusargs("MAX_CYCLES=%d", max_cycles));

    rst_n = 1'b0;
    repeat (5) @(posedge clk);
    rst_n = 1'b1;
  end

  function automatic string fmt_mem_op(input logic valid, input logic we, input logic [1:0] sz);
    if (!valid) return "";
    case ({we, sz})
      3'b0_00: return "R8";
      3'b0_01: return "R16";
      3'b0_10: return "R32";
      3'b1_00: return "W8";
      3'b1_01: return "W16";
      3'b1_10: return "W32";
      default: return "";
    endcase
  endfunction

  always_ff @(posedge clk) begin
    if (rst_n) begin
      sim_cycle <= sim_cycle + 1;

      if ((cosim_fd != 0) && (wb_commit_valid || wb_trap_valid)) begin
        $fwrite(
          cosim_fd,
          "{\"cycle\":%0d,\"pc\":%0d,\"word\":%0d,\"mnemonic\":\"\",\"priv\":%0d,\"rd\":%0d,\"rd_val\":%0d,\"mem_op\":\"%s\",\"mem_addr\":%0d,\"mem_val\":%0d,\"trap\":%s,\"trap_cause\":%0d,\"trap_tval\":%0d}\n",
          sim_cycle, wb_pc, wb_instr, wb_priv, wb_rd_addr, wb_rd_wdata,
          fmt_mem_op(wb_mem_valid, wb_mem_we, wb_mem_size),
          wb_mem_addr, wb_mem_val,
          wb_trap_valid ? "true" : "false",
          wb_trap_cause, wb_trap_tval
        );
      end

      if (halted || sim_exit_valid) begin
        term_exit_code = sim_exit_valid ? sim_exit_code : exit_code;
        if (cosim_fd != 0) $fclose(cosim_fd);
        $display("[NUCLEUS-TB] HALTED exit_code=%0d cycles=%0d pc=0x%08x debug_halts=%0d", term_exit_code, sim_cycle, wb_pc, dbg_halts);
        if (term_exit_code != 32'd0) $fatal(1, "Non-zero exit code %0d", term_exit_code);
        $finish;
      end else if (sim_cycle >= max_cycles) begin
        if (cosim_fd != 0) $fclose(cosim_fd);
        $fatal(1, "[NUCLEUS-TB] TIMEOUT after %0d cycles", sim_cycle);
      end
    end
  end

endmodule
