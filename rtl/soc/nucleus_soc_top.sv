// =============================================================================
// Nucleus 32-bit CPU SoC - Single-Chip System-on-Chip Top Module
// Integrates inside 1 chip:
//   - MS32IMAB_Zfx (+ optional F) 5-stage Processor Core
//   - 16 KB Boot ROM + 64/96 KB True Dual-Port ITCM/DTCM B-SRAM
//   - UART0 (0xF000_0000, IRQ2)
//   - GPIO  (0xF000_1000, IRQ3)
//   - SPI0 + 8 MB XIP NOR Flash (0xF000_2000 / 0x3000_0000, IRQ4)
//   - I2C0  (0xF000_3000, IRQ5)
//   - DMA0  (0xF000_4000, IRQ6)
//   - WDT   (0xF000_5000, IRQ8 + hardware reset)
//   - TIMER_PWM (0xF000_6000, IRQ9 + 4-ch PWM)
//   - CRC32_TRNG (0xF000_7000)
//   - Dual-Board Tang Primer 25K PMOD HIL_LINK (0xF000_8000, IRQ7)
//   - SYSCTRL + SIM_EXIT (0xF000_F000 / 0xF000_0FFC)
//   - Debug module on the UART0 pins (halt, step, registers, memory; lockable)
//   - Optional 16-bit SDR SDRAM Controller (0x2000_0000)
//   - External Expansion Port (Wishbone B4 or AMBA AXI4-Lite)
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef NUCLEUS_SOC_TOP_SV
`define NUCLEUS_SOC_TOP_SV

module nucleus_soc_top #(
  parameter int unsigned CLK_FREQ_HZ      = 50_000_000,
  parameter int unsigned DEFAULT_BAUD     = 115_200,
  parameter int          TCM_KB           = 96,
  parameter bit          ENABLE_FPU       = 1'b0,
  parameter bit          MUL_FAST         = 1'b0, // 1 = 2-cycle multiplier for flows with hard DSPs
  parameter bit          ENABLE_SDRAM     = 1'b0,
  parameter bit          EXT_BUS_AXI4LITE = 1'b0, // 0=Wishbone B4, 1=AXI4-Lite
  parameter bit          EXT_XIP_OVERRIDE = 1'b0, // 1=Route 0x3000_0000 to ext bus (sim)
  parameter bit          SIM_FAST_UART    = 1'b0,
  parameter bit          SDRAM_FAST_INIT  = 1'b0,
  parameter bit          ENABLE_ICACHE    = 1'b1, // 4 KB instruction cache for flash, SDRAM and expansion bus
  parameter bit          ENABLE_DEBUG     = 1'b1, // debug module on the UART0 pins (lockable by firmware)
  parameter string       BOOT_HEX_FILE    = ""
) (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic [7:0]  board_id_i,

  // UART0 Console
  output logic        uart_tx_o,
  input  logic        uart_rx_i,

  // 32-bit Bidirectional GPIO
  input  logic [31:0] gpio_in_i,
  output logic [31:0] gpio_out_o,
  output logic [31:0] gpio_oe_o,

  // SPI0 & On-Board 8 MB XIP Flash
  output logic        spi_sck_o,
  output logic        spi_mosi_o,
  input  logic        spi_miso_i,
  output logic [3:0]  spi_cs_no,

  // I2C0 Open-Drain Master
  input  logic        i2c_scl_i,
  output logic        i2c_scl_o,
  output logic        i2c_scl_oen_o,
  input  logic        i2c_sda_i,
  output logic        i2c_sda_o,
  output logic        i2c_sda_oen_o,

  // Dual-Board PMOD HIL_LINK (2 x Tang Primer 25K Dock)
  output logic        hil_tx_clk_o,
  output logic [3:0]  hil_tx_data_o,
  output logic        hil_tx_valid_o,
  input  logic        hil_rx_clk_i,
  input  logic [3:0]  hil_rx_data_i,
  input  logic        hil_rx_valid_i,

  // 4-Channel Industrial PWM & Watchdog Telemetry
  output logic [3:0]  pwm_o,
  output logic        wdt_reset_req_o,

  // Optional 16-bit SDR SDRAM Pins (Tang Primer 25K 40-pin header)
  output logic        sdram_cke_o,
  output logic        sdram_cs_no,
  output logic        sdram_ras_no,
  output logic        sdram_cas_no,
  output logic        sdram_we_no,
  output logic [1:0]  sdram_ba_o,
  output logic [12:0] sdram_addr_o,
  output logic [1:0]  sdram_dqm_o,
  input  logic [15:0] sdram_dq_i,
  output logic [15:0] sdram_dq_o,
  output logic        sdram_dq_oe_o,

  // External Interrupts (IRQ8..IRQ31)
  input  logic [31:8] irq_ext_i,

  // Wishbone B4 Master Expansion Port (active when EXT_BUS_AXI4LITE=0)
  output logic        wb_cyc_o,
  output logic        wb_stb_o,
  output logic        wb_we_o,
  output logic [31:0] wb_adr_o,
  output logic [3:0]  wb_sel_o,
  output logic [31:0] wb_dat_o,
  output logic        wb_lock_o,
  input  logic        wb_ack_i,
  input  logic        wb_err_i,
  input  logic [31:0] wb_dat_i,

  // AMBA AXI4-Lite Master Expansion Port (active when EXT_BUS_AXI4LITE=1)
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

  // Debug / Simulation / Halt Status & Cosim Trace Port
  input  logic        dbg_halt_req_i,
  input  logic        dbg_resume_req_i,
  output logic        dbg_halted_o,
  output logic        halted_o,
  output logic [31:0] exit_code_o,
  output logic        sim_exit_valid_o,
  output logic [31:0] sim_exit_code_o,

  output logic        wb_commit_valid_o,
  output logic        wb_trap_valid_o,
  output logic [31:0] wb_pc_o,
  output logic [31:0] wb_instr_o,
  output logic        wb_priv_o,
  output logic [4:0]  wb_rd_addr_o,
  output logic [31:0] wb_rd_wdata_o,
  output logic        wb_mem_valid_o,
  output logic        wb_mem_we_o,
  output logic [1:0]  wb_mem_size_o,
  output logic [31:0] wb_mem_addr_o,
  output logic [31:0] wb_mem_val_o,
  output logic [31:0] wb_trap_cause_o,
  output logic [31:0] wb_trap_tval_o
);

  // System reset: power-on reset, software/watchdog reset or debugger reset. One register
  // drives every reset pin, so they all see a clean, glitch-free signal released on a clock
  // edge. It has no asynchronous reset of its own (it powers up asserted) and is active-high:
  // FPGA timing analysis follows reset-pin-to-output arcs, and this keeps them short.
  localparam logic [15:0] MMIO_PRESENT = 16'h81FF;

  logic soft_reset_req;
  /* verilator lint_off PROCASSINIT */   // power-up value: the only state this register needs
  /* verilator lint_off SYNCASYNCNET */  // rst_ni is sampled here on purpose
  logic sys_rst_q = 1'b1;
  always_ff @(posedge clk_i) sys_rst_q <= !rst_ni || soft_reset_req;
  /* verilator lint_on SYNCASYNCNET */
  /* verilator lint_on PROCASSINIT */
  wire  sys_rst_n = !sys_rst_q;

  // Core <-> Interconnect Wires
  logic        imem_req, imem_gnt, imem_rvalid, imem_err;
  logic [31:0] imem_addr, imem_rdata;
  logic        icache_flush, ifb_req, ifb_gnt, ifb_rvalid, ifb_err;   // instruction side of the bus
  logic [31:0] ifb_addr, ifb_rdata;
  logic        dmem_req, dmem_we, dmem_lock, dmem_kill, dmem_gnt, dmem_rvalid, dmem_err, dmem_timeout;
  logic [3:0]  dmem_be;
  logic [31:0] dmem_addr, dmem_wdata, dmem_rdata;
  logic        snoop_wr_valid;
  logic [31:0] snoop_wr_addr;

  // DMA0 <-> Interconnect Wires
  logic        dma_m_req, dma_m_we, dma_m_gnt, dma_m_rvalid, dma_m_err;
  logic [3:0]  dma_m_be;
  logic [31:0] dma_m_addr, dma_m_wdata, dma_m_rdata;

  // Memories
  logic        rom_req, rom_rvalid;
  logic [31:0] rom_addr, rom_rdata;
  logic        tcm_a_req, tcm_a_rvalid, tcm_b_req, tcm_b_we, tcm_b_rvalid;
  logic [3:0]  tcm_b_be;
  logic [31:0] tcm_a_addr, tcm_a_rdata, tcm_b_addr, tcm_b_wdata, tcm_b_rdata;

  // SDRAM & XIP
  logic        sdram_req, sdram_we, sdram_gnt, sdram_rvalid;
  logic [3:0]  sdram_be;
  logic [25:0] sdram_addr;
  logic [31:0] sdram_wdata, sdram_rdata;
  logic        xip_req, xip_we, xip_gnt, xip_rvalid, xip_err;
  logic [23:0] xip_addr;
  logic [31:0] xip_rdata;

  // MMIO: one request strobe and one response per 4 KB page (index n = 0xF000_n000)
  localparam int PG_UART = 0, PG_GPIO = 1, PG_SPI = 2, PG_I2C = 3, PG_DMA = 4, PG_WDT = 5,
                 PG_PWM  = 6, PG_CRC  = 7, PG_HIL = 8, PG_SYSCTRL = 15;
  logic [15:0]       mmio_req, mmio_rvalid;
  logic [15:0][31:0] mmio_rdata;
  logic              mmio_we, sim_exit_sel;
  logic [7:0]        mmio_off;
  logic [31:0]       mmio_wdata;
  for (genvar p = 9; p < 15; p++) begin : g_no_page
    assign mmio_rvalid[p] = 1'b0;
    assign mmio_rdata[p]  = 32'd0;
  end
  wire _unused_mmio = |mmio_req[14:9];

  // Debug module <-> core, UART0, SYSCTRL
  logic        dm_halt_req, dm_resume_req, dm_exec_valid, dm_exec_done, dm_exec_err, dm_data_we;
  logic [31:0] dm_exec_instr, dm_data_wr, dm_data_rd;
  logic [2:0]  dbg_cause;
  logic        dm_session, dm_console_hold, dm_putc, dm_tx, dm_tx_active, dm_reset_req, dbg_lock;
  logic [7:0]  dm_putc_data;
  logic        uart_tx, uart_tx_busy;

  // Interrupts IRQ2..IRQ31
  logic        irq_uart, irq_gpio, irq_spi, irq_i2c, irq_dma, irq_wdt, irq_pwm, irq_hil;
  logic        wdt_reset_req;
  assign wdt_reset_req_o = wdt_reset_req;
  wire [31:2]  irq_bus = {
    irq_ext_i[31:10],
    (irq_ext_i[9] | irq_pwm),
    (irq_ext_i[8] | irq_wdt),
    irq_hil,
    irq_dma,
    irq_i2c,
    irq_spi,
    irq_gpio,
    irq_uart
  };

  // External Bus Native <-> Bridge
  logic        ext_abort, ext_req_valid, ext_req_ready, ext_we, ext_lock, ext_rsp_valid, ext_rsp_err;
  logic [31:0] ext_addr, ext_wdata, ext_rsp_rdata;
  logic [3:0]  ext_be;

  // ---- Core ----
  ms32_core #(
    .RESET_PC   (32'h0000_0000),
    .ENABLE_FPU (ENABLE_FPU),
    .MUL_FAST   (MUL_FAST)
  ) u_core (
    .clk_i             (clk_i),
    .rst_ni            (sys_rst_n),
    .hart_id_i         (board_id_i),
    .imem_req_o        (imem_req),
    .imem_addr_o       (imem_addr),
    .imem_gnt_i        (imem_gnt),
    .imem_rvalid_i     (imem_rvalid),
    .imem_rdata_i      (imem_rdata),
    .imem_err_i        (imem_err),
    .icache_flush_o    (icache_flush),
    .dmem_req_o        (dmem_req),
    .dmem_addr_o       (dmem_addr),
    .dmem_we_o         (dmem_we),
    .dmem_be_o         (dmem_be),
    .dmem_wdata_o      (dmem_wdata),
    .dmem_lock_o       (dmem_lock),
    .dmem_kill_o       (dmem_kill),
    .dmem_gnt_i        (dmem_gnt),
    .dmem_rvalid_i     (dmem_rvalid),
    .dmem_rdata_i      (dmem_rdata),
    .dmem_err_i        (dmem_err),
    .dmem_timeout_i    (dmem_timeout),
    .snoop_wr_valid_i  (snoop_wr_valid),
    .snoop_wr_addr_i   (snoop_wr_addr),
    .irq_ext_i         (irq_bus),
    .dbg_halt_req_i    (dbg_halt_req_i || dm_halt_req),
    .dbg_resume_req_i  (dbg_resume_req_i || dm_resume_req),
    .dbg_halted_o      (dbg_halted_o),
    .dbg_exec_valid_i  (dm_exec_valid),
    .dbg_exec_instr_i  (dm_exec_instr),
    .dbg_exec_done_o   (dm_exec_done),
    .dbg_exec_err_o    (dm_exec_err),
    .dbg_data_we_i     (dm_data_we),
    .dbg_data_i        (dm_data_wr),
    .dbg_data_o        (dm_data_rd),
    .dbg_cause_o       (dbg_cause),
    .halted_o          (halted_o),
    .exit_code_o       (exit_code_o),
    .wb_commit_valid_o (wb_commit_valid_o),
    .wb_trap_valid_o   (wb_trap_valid_o),
    .wb_pc_o           (wb_pc_o),
    .wb_instr_o        (wb_instr_o),
    .wb_priv_o         (wb_priv_o),
    .wb_rd_addr_o      (wb_rd_addr_o),
    .wb_rd_wdata_o     (wb_rd_wdata_o),
    .wb_mem_valid_o    (wb_mem_valid_o),
    .wb_mem_we_o       (wb_mem_we_o),
    .wb_mem_size_o     (wb_mem_size_o),
    .wb_mem_addr_o     (wb_mem_addr_o),
    .wb_mem_val_o      (wb_mem_val_o),
    .wb_trap_cause_o   (wb_trap_cause_o),
    .wb_trap_tval_o    (wb_trap_tval_o)
  );

  // ---- Instruction Cache ----
  generate
    if (ENABLE_ICACHE) begin : g_icache
      nucleus_icache u_icache (
        .clk_i        (clk_i),
        .rst_ni       (sys_rst_n),
        .flush_i      (icache_flush),
        .req_i        (imem_req),
        .addr_i       (imem_addr),
        .gnt_o        (imem_gnt),
        .rvalid_o     (imem_rvalid),
        .rdata_o      (imem_rdata),
        .err_o        (imem_err),
        .mem_req_o    (ifb_req),
        .mem_addr_o   (ifb_addr),
        .mem_gnt_i    (ifb_gnt),
        .mem_rvalid_i (ifb_rvalid),
        .mem_rdata_i  (ifb_rdata),
        .mem_err_i    (ifb_err)
      );
    end else begin : g_no_icache
      wire _unused_flush = icache_flush;
      assign ifb_req     = imem_req;
      assign ifb_addr    = imem_addr;
      assign imem_gnt    = ifb_gnt;
      assign imem_rvalid = ifb_rvalid;
      assign imem_rdata  = ifb_rdata;
      assign imem_err    = ifb_err;
    end
  endgenerate

  // ---- Interconnect ----
  nucleus_interconnect #(
    .TCM_KB           (TCM_KB),
    .ENABLE_SDRAM     (ENABLE_SDRAM),
    .EXT_XIP_OVERRIDE (EXT_XIP_OVERRIDE),
    .MMIO_PRESENT     (MMIO_PRESENT)
  ) u_ic (
    .clk_i              (clk_i),
    .rst_ni             (sys_rst_n),
    .imem_req_i         (ifb_req),
    .imem_addr_i        (ifb_addr),
    .imem_gnt_o         (ifb_gnt),
    .imem_rvalid_o      (ifb_rvalid),
    .imem_rdata_o       (ifb_rdata),
    .imem_err_o         (ifb_err),
    .dmem_req_i         (dmem_req),
    .dmem_addr_i        (dmem_addr),
    .dmem_we_i          (dmem_we),
    .dmem_be_i          (dmem_be),
    .dmem_wdata_i       (dmem_wdata),
    .dmem_lock_i        (dmem_lock),
    .dmem_kill_i        (dmem_kill),
    .dmem_gnt_o         (dmem_gnt),
    .dmem_rvalid_o      (dmem_rvalid),
    .dmem_rdata_o       (dmem_rdata),
    .dmem_err_o         (dmem_err),
    .dmem_timeout_o     (dmem_timeout),
    .dma_req_i          (dma_m_req),
    .dma_addr_i         (dma_m_addr),
    .dma_we_i           (dma_m_we),
    .dma_be_i           (dma_m_be),
    .dma_wdata_i        (dma_m_wdata),
    .dma_gnt_o          (dma_m_gnt),
    .dma_rvalid_o       (dma_m_rvalid),
    .dma_rdata_o        (dma_m_rdata),
    .dma_err_o          (dma_m_err),
    .snoop_wr_valid_o   (snoop_wr_valid),
    .snoop_wr_addr_o    (snoop_wr_addr),
    .rom_req_o          (rom_req),
    .rom_addr_o         (rom_addr),
    .rom_rvalid_i       (rom_rvalid),
    .rom_rdata_i        (rom_rdata),
    .tcm_a_req_o        (tcm_a_req),
    .tcm_a_addr_o       (tcm_a_addr),
    .tcm_a_rvalid_i     (tcm_a_rvalid),
    .tcm_a_rdata_i      (tcm_a_rdata),
    .tcm_b_req_o        (tcm_b_req),
    .tcm_b_we_o         (tcm_b_we),
    .tcm_b_be_o         (tcm_b_be),
    .tcm_b_addr_o       (tcm_b_addr),
    .tcm_b_wdata_o      (tcm_b_wdata),
    .tcm_b_rvalid_i     (tcm_b_rvalid),
    .tcm_b_rdata_i      (tcm_b_rdata),
    .sdram_req_o        (sdram_req),
    .sdram_we_o         (sdram_we),
    .sdram_be_o         (sdram_be),
    .sdram_addr_o       (sdram_addr),
    .sdram_wdata_o      (sdram_wdata),
    .sdram_gnt_i        (sdram_gnt),
    .sdram_rvalid_i     (sdram_rvalid),
    .sdram_rdata_i      (sdram_rdata),
    .xip_req_o          (xip_req),
    .xip_we_o           (xip_we),
    .xip_addr_o         (xip_addr),
    .xip_gnt_i          (xip_gnt),
    .xip_rvalid_i       (xip_rvalid),
    .xip_rdata_i        (xip_rdata),
    .xip_err_i          (xip_err),
    .mmio_req_o         (mmio_req),
    .sim_exit_o         (sim_exit_sel),
    .mmio_we_o          (mmio_we),
    .mmio_off_o         (mmio_off),
    .mmio_wdata_o       (mmio_wdata),
    .mmio_rvalid_i      (mmio_rvalid),
    .mmio_rdata_i       (mmio_rdata),
    .ext_req_valid_o    (ext_req_valid),
    .ext_req_ready_i    (ext_req_ready),
    .ext_addr_o         (ext_addr),
    .ext_we_o           (ext_we),
    .ext_be_o           (ext_be),
    .ext_wdata_o        (ext_wdata),
    .ext_lock_o         (ext_lock),
    .ext_abort_o        (ext_abort),
    .ext_rsp_valid_i    (ext_rsp_valid),
    .ext_rsp_rdata_i    (ext_rsp_rdata),
    .ext_rsp_err_i      (ext_rsp_err)
  );

  // ---- On-Chip Memories ----
  nucleus_boot_rom #(
    .WORDS         (4096),
    .INIT_HEX_FILE (BOOT_HEX_FILE)
  ) u_boot_rom (
    .clk_i    (clk_i),
    .rst_ni   (sys_rst_n),
    .req_i    (rom_req),
    .addr_i   (rom_addr),
    .rvalid_o (rom_rvalid),
    .rdata_o  (rom_rdata)
  );

  nucleus_tcm_ram #(
    .TCM_KB (TCM_KB)
  ) u_tcm_ram (
    .clk_i      (clk_i),
    .rst_ni     (sys_rst_n),
    .a_req_i    (tcm_a_req),
    .a_addr_i   (tcm_a_addr),
    .a_rvalid_o (tcm_a_rvalid),
    .a_rdata_o  (tcm_a_rdata),
    .b_req_i    (tcm_b_req),
    .b_we_i     (tcm_b_we),
    .b_be_i     (tcm_b_be),
    .b_addr_i   (tcm_b_addr),
    .b_wdata_i  (tcm_b_wdata),
    .b_rvalid_o (tcm_b_rvalid),
    .b_rdata_o  (tcm_b_rdata)
  );

  // ---- Integrated Peripherals ----
  periph_uart #(
    .CLK_FREQ_HZ   (CLK_FREQ_HZ),
    .DEFAULT_BAUD  (DEFAULT_BAUD),
    .SIM_FAST_UART (SIM_FAST_UART)
  ) u_uart0 (
    .clk_i      (clk_i),
    .rst_ni     (sys_rst_n),
    .req_i      (mmio_req[PG_UART]),
    .we_i       (mmio_we),
    .addr_off_i (mmio_off),
    .wdata_i    (mmio_wdata),
    .rvalid_o   (mmio_rvalid[PG_UART]),
    .rdata_o    (mmio_rdata[PG_UART]),
    .uart_tx_o  (uart_tx),
    .uart_rx_i  (uart_rx_i || dm_session),     // line looks idle while a debug session owns it
    .tx_hold_i  (dm_console_hold),
    .tx_busy_o  (uart_tx_busy),
    .rx_inject_i      (dm_putc),
    .rx_inject_data_i (dm_putc_data),
    .irq_o      (irq_uart)
  );

  // ---- Debug Module (shares the UART0 pins) ----
  assign uart_tx_o = dm_tx_active ? dm_tx : uart_tx;
  generate
    if (ENABLE_DEBUG) begin : g_debug
      nucleus_debug #(
        .CLK_FREQ_HZ (CLK_FREQ_HZ),
        .BAUD        (DEFAULT_BAUD)
      ) u_debug (
        .clk_i           (clk_i),
        .rst_por_ni      (rst_ni),
        .lock_i          (dbg_lock),
        .rx_i            (uart_rx_i),
        .tx_o            (dm_tx),
        .tx_active_o     (dm_tx_active),
        .session_o       (dm_session),
        .console_hold_o  (dm_console_hold),
        .console_busy_i  (uart_tx_busy),
        .putc_valid_o    (dm_putc),
        .putc_data_o     (dm_putc_data),
        .halt_req_o      (dm_halt_req),
        .resume_req_o    (dm_resume_req),
        .halted_i        (dbg_halted_o),
        .core_stopped_i  (halted_o),
        .exec_valid_o    (dm_exec_valid),
        .exec_instr_o    (dm_exec_instr),
        .exec_done_i     (dm_exec_done),
        .exec_err_i      (dm_exec_err),
        .data_we_o       (dm_data_we),
        .data_o          (dm_data_wr),
        .data_i          (dm_data_rd),
        .sys_reset_req_o (dm_reset_req)
      );
    end else begin : g_no_debug
      wire _unused_dm = dbg_lock | uart_tx_busy | dm_exec_done | dm_exec_err | (|dm_data_rd);
      assign {dm_halt_req, dm_resume_req, dm_exec_valid, dm_data_we, dm_putc, dm_reset_req} = '0;
      assign {dm_exec_instr, dm_data_wr, dm_putc_data} = '0;
      assign {dm_session, dm_console_hold, dm_tx_active} = '0;
      assign dm_tx = 1'b1;
    end
  endgenerate
  wire _unused_dbg_cause = |dbg_cause;

  periph_gpio u_gpio (
    .clk_i      (clk_i),
    .rst_ni     (sys_rst_n),
    .req_i      (mmio_req[PG_GPIO]),
    .we_i       (mmio_we),
    .addr_off_i (mmio_off),
    .wdata_i    (mmio_wdata),
    .rvalid_o   (mmio_rvalid[PG_GPIO]),
    .rdata_o    (mmio_rdata[PG_GPIO]),
    .gpio_in_i  (gpio_in_i),
    .gpio_out_o (gpio_out_o),
    .gpio_oe_o  (gpio_oe_o),
    .irq_o      (irq_gpio)
  );

  periph_spi_xip u_spi0 (
    .clk_i         (clk_i),
    .rst_ni        (sys_rst_n),
    .mmio_req_i    (mmio_req[PG_SPI]),
    .mmio_we_i     (mmio_we),
    .mmio_off_i    (mmio_off),
    .mmio_wdata_i  (mmio_wdata),
    .mmio_rvalid_o (mmio_rvalid[PG_SPI]),
    .mmio_rdata_o  (mmio_rdata[PG_SPI]),
    .xip_req_i     (xip_req),
    .xip_we_i      (xip_we),
    .xip_addr_i    (xip_addr),
    .xip_gnt_o     (xip_gnt),
    .xip_rvalid_o  (xip_rvalid),
    .xip_rdata_o   (xip_rdata),
    .xip_err_o     (xip_err),
    .spi_sck_o     (spi_sck_o),
    .spi_mosi_o    (spi_mosi_o),
    .spi_miso_i    (spi_miso_i),
    .spi_cs_no     (spi_cs_no),
    .irq_o         (irq_spi)
  );

  periph_i2c u_i2c0 (
    .clk_i         (clk_i),
    .rst_ni        (sys_rst_n),
    .req_i         (mmio_req[PG_I2C]),
    .we_i          (mmio_we),
    .addr_off_i    (mmio_off),
    .wdata_i       (mmio_wdata),
    .rvalid_o      (mmio_rvalid[PG_I2C]),
    .rdata_o       (mmio_rdata[PG_I2C]),
    .i2c_scl_i     (i2c_scl_i),
    .i2c_scl_o     (i2c_scl_o),
    .i2c_scl_oen_o (i2c_scl_oen_o),
    .i2c_sda_i     (i2c_sda_i),
    .i2c_sda_o     (i2c_sda_o),
    .i2c_sda_oen_o (i2c_sda_oen_o),
    .irq_o         (irq_i2c)
  );

  periph_dma u_dma0 (
    .clk_i      (clk_i),
    .rst_ni     (sys_rst_n),
    .req_i      (mmio_req[PG_DMA]),
    .we_i       (mmio_we),
    .addr_off_i (mmio_off),
    .wdata_i    (mmio_wdata),
    .rvalid_o   (mmio_rvalid[PG_DMA]),
    .rdata_o    (mmio_rdata[PG_DMA]),
    .m_req_o    (dma_m_req),
    .m_addr_o   (dma_m_addr),
    .m_we_o     (dma_m_we),
    .m_be_o     (dma_m_be),
    .m_wdata_o  (dma_m_wdata),
    .m_gnt_i    (dma_m_gnt),
    .m_rvalid_i (dma_m_rvalid),
    .m_rdata_i  (dma_m_rdata),
    .m_err_i    (dma_m_err),
    .irq_o      (irq_dma)
  );

  periph_wdt u_wdt (
    .clk_i           (clk_i),
    .rst_ni          (sys_rst_n),
    .freeze_i        (dbg_halted_o),
    .req_i           (mmio_req[PG_WDT]),
    .we_i            (mmio_we),
    .addr_off_i      (mmio_off),
    .wdata_i         (mmio_wdata),
    .rvalid_o        (mmio_rvalid[PG_WDT]),
    .rdata_o         (mmio_rdata[PG_WDT]),
    .irq_o           (irq_wdt),
    .wdt_reset_req_o (wdt_reset_req)
  );

  periph_timer_pwm u_timer_pwm (
    .clk_i      (clk_i),
    .rst_ni     (sys_rst_n),
    .req_i      (mmio_req[PG_PWM]),
    .we_i       (mmio_we),
    .addr_off_i (mmio_off),
    .wdata_i    (mmio_wdata),
    .rvalid_o   (mmio_rvalid[PG_PWM]),
    .rdata_o    (mmio_rdata[PG_PWM]),
    .pwm_o      (pwm_o),
    .irq_o      (irq_pwm)
  );

  periph_crc_trng u_crc_trng (
    .clk_i      (clk_i),
    .rst_ni     (sys_rst_n),
    .req_i      (mmio_req[PG_CRC]),
    .we_i       (mmio_we),
    .addr_off_i (mmio_off),
    .wdata_i    (mmio_wdata),
    .rvalid_o   (mmio_rvalid[PG_CRC]),
    .rdata_o    (mmio_rdata[PG_CRC])
  );

  periph_hil_link u_hil_link (
    .clk_i          (clk_i),
    .rst_ni         (sys_rst_n),
    .req_i          (mmio_req[PG_HIL]),
    .we_i           (mmio_we),
    .addr_off_i     (mmio_off),
    .wdata_i        (mmio_wdata),
    .rvalid_o       (mmio_rvalid[PG_HIL]),
    .rdata_o        (mmio_rdata[PG_HIL]),
    .hil_tx_clk_o   (hil_tx_clk_o),
    .hil_tx_data_o  (hil_tx_data_o),
    .hil_tx_valid_o (hil_tx_valid_o),
    .hil_rx_clk_i   (hil_rx_clk_i),
    .hil_rx_data_i  (hil_rx_data_i),
    .hil_rx_valid_i (hil_rx_valid_i),
    .irq_o          (irq_hil)
  );

  periph_sysctrl #(
    .CLK_FREQ_HZ  (CLK_FREQ_HZ),
    .TCM_KB       (TCM_KB),
    .ENABLE_FPU   (ENABLE_FPU),
    .ENABLE_SDRAM (ENABLE_SDRAM),
    .ENABLE_DEBUG  (ENABLE_DEBUG),
    .ENABLE_ICACHE (ENABLE_ICACHE),
    .MMIO_PRESENT  (MMIO_PRESENT)
  ) u_sysctrl (
    .clk_i            (clk_i),
    .rst_por_ni       (rst_ni),
    .board_id_i       (board_id_i),
    .wdt_reset_req_i  (wdt_reset_req),
    .dbg_reset_req_i  (dm_reset_req),
    .dbg_session_i    (dm_session),
    .dbg_lock_o       (dbg_lock),
    .req_i            (mmio_req[PG_SYSCTRL]),
    .we_i             (mmio_we),
    .is_sim_exit_i    (sim_exit_sel),
    .addr_off_i       (mmio_off),
    .wdata_i          (mmio_wdata),
    .rvalid_o         (mmio_rvalid[PG_SYSCTRL]),
    .rdata_o          (mmio_rdata[PG_SYSCTRL]),
    .soft_reset_req_o (soft_reset_req),
    .sim_exit_valid_o (sim_exit_valid_o),
    .sim_exit_code_o  (sim_exit_code_o)
  );

  // ---- Optional SDRAM Controller ----
  generate
    if (ENABLE_SDRAM) begin : g_sdram
      periph_sdram_ctrl #(
        .CLK_FREQ_HZ   (CLK_FREQ_HZ),
        .SIM_FAST_INIT (SDRAM_FAST_INIT)
      ) u_sdram (
        .clk_i         (clk_i),
        .rst_ni        (sys_rst_n),
        .req_i         (sdram_req),
        .we_i          (sdram_we),
        .be_i          (sdram_be),
        .addr_i        (sdram_addr),
        .wdata_i       (sdram_wdata),
        .gnt_o         (sdram_gnt),
        .rvalid_o      (sdram_rvalid),
        .rdata_o       (sdram_rdata),
        .sdram_cke_o   (sdram_cke_o),
        .sdram_cs_no   (sdram_cs_no),
        .sdram_ras_no  (sdram_ras_no),
        .sdram_cas_no  (sdram_cas_no),
        .sdram_we_no   (sdram_we_no),
        .sdram_ba_o    (sdram_ba_o),
        .sdram_addr_o  (sdram_addr_o),
        .sdram_dqm_o   (sdram_dqm_o),
        .sdram_dq_i    (sdram_dq_i),
        .sdram_dq_o    (sdram_dq_o),
        .sdram_dq_oe_o (sdram_dq_oe_o)
      );
    end else begin : g_no_sdram
      wire _unused_sdram = sdram_req | sdram_we | (|sdram_be) | (|sdram_addr) | (|sdram_wdata) | (|sdram_dq_i);
      assign sdram_gnt     = 1'b1;
      assign sdram_rvalid  = 1'b0;
      assign sdram_rdata   = 32'd0;
      assign sdram_cke_o   = 1'b0;
      assign sdram_cs_no   = 1'b1;
      assign sdram_ras_no  = 1'b1;
      assign sdram_cas_no  = 1'b1;
      assign sdram_we_no   = 1'b1;
      assign sdram_ba_o    = 2'd0;
      assign sdram_addr_o  = 13'd0;
      assign sdram_dqm_o   = 2'b11;
      assign sdram_dq_o    = 16'd0;
      assign sdram_dq_oe_o = 1'b0;
    end
  endgenerate

  // ---- FPGA-Agnostic External Bus Bridge (Wishbone B4 or AXI4-Lite) ----
  generate
    if (EXT_BUS_AXI4LITE) begin : g_ext_axi
      wire _unused_wb = wb_ack_i | wb_err_i | (|wb_dat_i);
      assign wb_cyc_o  = 1'b0;
      assign wb_stb_o  = 1'b0;
      assign wb_we_o   = 1'b0;
      assign wb_adr_o  = 32'd0;
      assign wb_sel_o  = 4'd0;
      assign wb_dat_o  = 32'd0;
      assign wb_lock_o = 1'b0;

      nucleus_axi4lite_bridge u_axi_bridge (
        .clk_i           (clk_i),
        .rst_ni          (sys_rst_n),
        .req_valid_i     (ext_req_valid),
        .req_ready_o     (ext_req_ready),
        .abort_i         (ext_abort),
        .addr_i          (ext_addr),
        .we_i            (ext_we),
        .be_i            (ext_be),
        .wdata_i         (ext_wdata),
        .rsp_valid_o     (ext_rsp_valid),
        .rsp_rdata_o     (ext_rsp_rdata),
        .rsp_err_o       (ext_rsp_err),
        .m_axi_awvalid_o (m_axi_awvalid_o),
        .m_axi_awready_i (m_axi_awready_i),
        .m_axi_awaddr_o  (m_axi_awaddr_o),
        .m_axi_awprot_o  (m_axi_awprot_o),
        .m_axi_wvalid_o  (m_axi_wvalid_o),
        .m_axi_wready_i  (m_axi_wready_i),
        .m_axi_wdata_o   (m_axi_wdata_o),
        .m_axi_wstrb_o   (m_axi_wstrb_o),
        .m_axi_bvalid_i  (m_axi_bvalid_i),
        .m_axi_bready_o  (m_axi_bready_o),
        .m_axi_bresp_i   (m_axi_bresp_i),
        .m_axi_arvalid_o (m_axi_arvalid_o),
        .m_axi_arready_i (m_axi_arready_i),
        .m_axi_araddr_o  (m_axi_araddr_o),
        .m_axi_arprot_o  (m_axi_arprot_o),
        .m_axi_rvalid_i  (m_axi_rvalid_i),
        .m_axi_rready_o  (m_axi_rready_o),
        .m_axi_rdata_i   (m_axi_rdata_i),
        .m_axi_rresp_i   (m_axi_rresp_i)
      );
    end else begin : g_ext_wb
      wire _unused_axi = m_axi_awready_i | m_axi_wready_i | m_axi_bvalid_i | (|m_axi_bresp_i) |
                         m_axi_arready_i | m_axi_rvalid_i | (|m_axi_rdata_i) | (|m_axi_rresp_i);
      assign m_axi_awvalid_o = 1'b0;
      assign m_axi_awaddr_o  = 32'd0;
      assign m_axi_awprot_o  = 3'd0;
      assign m_axi_wvalid_o  = 1'b0;
      assign m_axi_wdata_o   = 32'd0;
      assign m_axi_wstrb_o   = 4'd0;
      assign m_axi_bready_o  = 1'b0;
      assign m_axi_arvalid_o = 1'b0;
      assign m_axi_araddr_o  = 32'd0;
      assign m_axi_arprot_o  = 3'd0;
      assign m_axi_rready_o  = 1'b0;

      nucleus_wb_bridge u_wb_bridge (
        .clk_i       (clk_i),
        .rst_ni      (sys_rst_n),
        .req_valid_i (ext_req_valid),
        .req_ready_o (ext_req_ready),
        .abort_i     (ext_abort),
        .addr_i      (ext_addr),
        .we_i        (ext_we),
        .be_i        (ext_be),
        .wdata_i     (ext_wdata),
        .lock_i      (ext_lock),
        .rsp_valid_o (ext_rsp_valid),
        .rsp_rdata_o (ext_rsp_rdata),
        .rsp_err_o   (ext_rsp_err),
        .wb_cyc_o    (wb_cyc_o),
        .wb_stb_o    (wb_stb_o),
        .wb_we_o     (wb_we_o),
        .wb_adr_o    (wb_adr_o),
        .wb_sel_o    (wb_sel_o),
        .wb_dat_o    (wb_dat_o),
        .wb_lock_o   (wb_lock_o),
        .wb_ack_i    (wb_ack_i),
        .wb_err_i    (wb_err_i),
        .wb_dat_i    (wb_dat_i)
      );
    end
  endgenerate

endmodule

`endif // NUCLEUS_SOC_TOP_SV
