// =============================================================================
// Nucleus 32-bit CPU SoC - MS32IMAB_Zfx (+ optional F) 5-Stage Processor Core
// Pipeline: IF -> ID -> EX -> MEM -> WB
// Features:
//   - Instantiates Manuscript ms32_decoder_ref + formal SVA assertions
//   - Zero-mux 2R1W register file with hardware AUTO_SP_SWAP (USP/KSP)
//   - EX->EX and MEM->EX forwarding, 1-cycle load-use interlock, 2-entry fetch buffer
//   - 4x 18x18 DSP multiplier + 64-bit Zfx accumulator + 32-cycle divider
//   - 8-region 256B Hardware MPU (Region 0 priority + LOCK)
//   - 32-line CLIC prioritized interrupts + 64-bit TIMECMP + WFI
//   - LR.W/SC.W reservation monitor (with DMA write snoop) + locked AMO*.W
//   - 4 hardware triggers, debug mode (halt, resume, single-step, instruction injection)
//   - Bounded interrupt latency: div/rem/mul/FPU operations are abandoned (C-02)
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef MS32_CORE_SV
`define MS32_CORE_SV

module ms32_core #(
  parameter logic [31:0] RESET_PC   = 32'h0000_0000,
  parameter bit          ENABLE_FPU = 1'b0,
  parameter bit          MUL_FAST   = 1'b0   // 1: 2-cycle 4x18x18 multiplier (hard-DSP flows)
) (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic [7:0]  hart_id_i,

  // Instruction Fetch Port (BOOT_ROM / ITCM Port A / External Bus)
  output logic        imem_req_o,
  output logic [31:0] imem_addr_o,
  input  logic        imem_gnt_i,
  input  logic        imem_rvalid_i,
  input  logic [31:0] imem_rdata_i,
  input  logic        imem_err_i,
  output logic        icache_flush_o,    // FENCE.I retired: drop every cached instruction (C-11)

  // Data Memory & MMIO Port (DTCM Port B / Interconnect)
  output logic        dmem_req_o,
  output logic [31:0] dmem_addr_o,
  output logic        dmem_we_o,
  output logic [3:0]  dmem_be_o,
  output logic [31:0] dmem_wdata_o,
  output logic        dmem_lock_o,
  output logic        dmem_kill_o,       // this cycle's request must have no effect (late: MPU, trigger, flush)
  input  logic        dmem_gnt_i,
  input  logic        dmem_rvalid_i,
  input  logic [31:0] dmem_rdata_i,
  input  logic        dmem_err_i,
  input  logic        dmem_timeout_i,

  // External DMA Write Snoop (invalidates LR/SC reservation on matching word)
  input  logic        snoop_wr_valid_i,
  input  logic [31:0] snoop_wr_addr_i,

  // Peripheral Interrupts (IRQ2..IRQ31)
  input  logic [31:2] irq_ext_i,

  // External Debug (driven by nucleus_debug): hold halt_req until halted_o; resume, exec and
  // data_we are pulses, valid only while halted. exec injects one instruction, which runs with
  // Kernel rights and the MPU and triggers off; exec_done reports completion, exec_err that it
  // would have trapped (no architectural trap is taken). DSCRATCH is the data channel.
  input  logic        dbg_halt_req_i,
  input  logic        dbg_resume_req_i,
  output logic        dbg_halted_o,
  input  logic        dbg_exec_valid_i,
  input  logic [31:0] dbg_exec_instr_i,
  output logic        dbg_exec_done_o,
  output logic        dbg_exec_err_o,
  input  logic        dbg_data_we_i,
  input  logic [31:0] dbg_data_i,
  output logic [31:0] dbg_data_o,
  output logic [2:0]  dbg_cause_o,

  // Core Halt Status (HALT instruction)
  output logic        halted_o,
  output logic [31:0] exit_code_o,

  // Cycle-Exact Differential Co-Simulation Trace Port (WB Retirement)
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
  import ms32_isa_pkg::*;

  localparam logic [31:0] IMPL_ID_VAL = 32'h4E55_0100; // Nucleus v1.0
  localparam logic [31:0] EXT_MASK_VAL = ENABLE_FPU ? 32'h0000_007F : 32'h0000_003F;

  // ===========================================================================
  // Architectural CSR State
  // ===========================================================================
  logic [31:0] psw_q, epsw_q, epc_q, ecause_q, etval_q, vtbase_q;
  logic [31:0] ksp_q, usp_q;
  logic [31:0] kscratch_q [0:3];
  logic [63:0] cycle_q, instret_q, acc_q;
  logic [7:0]  fcsr_q;
  logic [31:0] dcsr_q, dpc_q, dscratch_q;

  logic        res_valid_q;
  logic [29:0] res_addr_q;

  logic        halted_q, wfi_sleep_q, dbg_halted_q;
  logic [31:0] exit_code_q;
  logic [31:0] a0_shadow_q;
  logic        step_inflight_q;   // DCSR.STEP: the one instruction allowed to run has been fetched

  assign halted_o     = halted_q;
  assign exit_code_o  = exit_code_q;
  assign dbg_halted_o = dbg_halted_q;
  assign dbg_data_o   = dscratch_q;
  assign dbg_cause_o  = dcsr_q[8:6];

  // Privilege for permission checks: injected debug instructions have Kernel rights.
  wire cur_priv      = psw_q[PSW_BIT_PRIV] || dbg_halted_q;
  wire psw_ie        = psw_q[PSW_BIT_IE];
  wire psw_fpu_en    = ENABLE_FPU && psw_q[PSW_BIT_FPU_EN];
  wire psw_mpu_en    = psw_q[PSW_BIT_MPU_EN] && !dbg_halted_q;
  wire psw_auto_sp   = psw_q[PSW_BIT_AUTO_SP];
  wire psw_kmpu_en   = psw_q[PSW_BIT_KMPU_EN] && !dbg_halted_q;
  wire [3:0] psw_prio_thresh = psw_q[PSW_PRIO_THRESH_MSB:PSW_PRIO_THRESH_LSB];

  // ===========================================================================
  // Pipeline Control Signals
  // ===========================================================================
  logic mem_stall, ex_stall, load_use_stall;
  logic wb_waiting_rsp;             // the load/store in WB has no bus response yet
  logic ex_redirect, wb_redirect;
  logic [31:0] ex_redirect_pc, wb_redirect_pc;

  // An interrupt (or a debugger halt request) stops the issue of new instructions from ID,
  // squashes a multi-cycle operation waiting in EX (C-02), and is taken as soon as MEM and WB
  // are empty. EPC is the oldest instruction that has not been issued.
  logic irq_hold;

  // ===========================================================================
  // Submodule: 8-Region Hardware MPU
  // ===========================================================================
  logic [31:0] pc_q;
  logic        if_mpu_fault, if_mpu_ready;
  logic [3:0]  if_mpu_region;

  logic [31:0] mem_eff_addr;
  logic        mem_mpu_req_r, mem_mpu_req_w;
  logic        mem_mpu_fault;
  logic [3:0]  mem_mpu_kind, mem_mpu_region;

  logic        wb_csr_we;
  logic [11:0] wb_csr_addr;
  logic [11:0] ex_csr_raddr;     // EX-stage CSR read address (submodule read ports)
  logic [31:0] wb_csr_wdata;
  logic [31:0] mpu_csr_rdata;
  logic        mpu_csr_hit;
  logic        wb_mpu_fault_commit;
  logic [3:0]  wb_mpu_fault_kind_w, wb_mpu_fault_region_w;

  ms32_mpu u_mpu (
    .clk_i                 (clk_i),
    .rst_ni                (rst_ni),
    .priv_i                (cur_priv),
    .psw_mpu_en_i          (psw_mpu_en),
    .psw_kmpu_en_i         (psw_kmpu_en),
    .csr_we_i              (wb_csr_we),
    .csr_addr_i            (wb_csr_addr),
    .csr_wdata_i           (wb_csr_wdata),
    .csr_raddr_i           (ex_csr_raddr),
    .csr_rdata_o           (mpu_csr_rdata),
    .csr_hit_o             (mpu_csr_hit),
    .wb_mpu_fault_commit_i (wb_mpu_fault_commit),
    .wb_mpu_fault_kind_i   (wb_mpu_fault_kind_w),
    .wb_mpu_fault_region_i (wb_mpu_fault_region_w),
    .if_addr_i             (pc_q),
    .if_inval_i            (wb_redirect),
    .if_ready_o            (if_mpu_ready),
    .if_fault_o            (if_mpu_fault),
    .if_fault_region_o     (if_mpu_region),
    .mem_addr_i            (mem_eff_addr),
    .mem_read_i            (mem_mpu_req_r),
    .mem_write_i           (mem_mpu_req_w),
    .mem_fault_o           (mem_mpu_fault),
    .mem_fault_kind_o      (mem_mpu_kind),
    .mem_fault_region_o    (mem_mpu_region)
  );

  // ===========================================================================
  // Submodule: CLIC Interrupt Arbiter & 64-bit TIMECMP
  // ===========================================================================
  logic [31:0] clic_csr_rdata;
  logic        clic_csr_hit;
  logic        clic_irq_req, clic_wfi_wake;
  logic [4:0]  clic_irq_id;
  logic [63:0] time_val;

  ms32_clic u_clic (
    .clk_i             (clk_i),
    .rst_ni            (rst_ni),
    .psw_ie_i          (psw_ie),
    .psw_prio_thresh_i (psw_prio_thresh),
    .irq_ext_i         (irq_ext_i),
    .flush_i           (wb_redirect),
    .csr_we_i          (wb_csr_we),
    .csr_addr_i        (wb_csr_addr),
    .csr_wdata_i       (wb_csr_wdata),
    .csr_raddr_i       (ex_csr_raddr),
    .csr_rdata_o       (clic_csr_rdata),
    .csr_hit_o         (clic_csr_hit),
    .irq_req_o         (clic_irq_req),
    .wfi_wake_o        (clic_wfi_wake),
    .irq_id_o          (clic_irq_id),
    .time_o            (time_val)
  );

  // ===========================================================================
  // Submodule: 4x Hardware Debug Address Triggers
  // ===========================================================================
  logic [31:0] trig_csr_rdata;
  logic        trig_csr_hit;
  logic        if_trig_hit, if_trig_dbg;
  logic        mem_trig_req_r, mem_trig_req_w;
  logic        mem_trig_hit, mem_trig_dbg;

  ms32_triggers u_triggers (
    .clk_i          (clk_i),
    .rst_ni         (rst_ni),
    .csr_we_i       (wb_csr_we),
    .csr_addr_i     (wb_csr_addr),
    .csr_wdata_i    (wb_csr_wdata),
    .csr_raddr_i    (ex_csr_raddr),
    .csr_rdata_o    (trig_csr_rdata),
    .csr_hit_o      (trig_csr_hit),
    .if_addr_i      (pc_q),
    .if_trig_hit_o  (if_trig_hit),
    .if_trig_dbg_o  (if_trig_dbg),
    .mem_addr_i     (mem_eff_addr),
    .mem_read_i     (mem_trig_req_r),
    .mem_write_i    (mem_trig_req_w),
    .mem_trig_hit_o (mem_trig_hit),
    .mem_trig_dbg_o (mem_trig_dbg)
  );

  // ===========================================================================
  // Stage IF: Instruction Fetch, 2-entry Fetch Buffer, Local Fetch Fault Detection
  //
  // The decision to fetch uses registered state only (buffer occupancy), never the stall or
  // redirect of the current cycle: a fetch issued while a redirect happens is simply dropped
  // (if_discard_q). Two entries are exactly enough for one instruction per cycle.
  // ===========================================================================
  wire core_frozen = halted_q || wfi_sleep_q || dbg_halted_q;

  logic        if_outstanding_q;
  logic [31:0] if_pending_pc_q;
  logic        if_discard_q;

  typedef struct packed {
    logic        err;
    logic [31:0] pc;
    logic [31:0] instr;
  } fetch_t;
  fetch_t      fb0_q, fb1_q;               // fb0 is the older entry
  logic [1:0]  fb_cnt_q;

  // Registered local IF trap (misalign / MPU X / trigger)
  logic        if_ltrap_valid_q;
  logic [31:0] if_ltrap_pc_q;
  logic [15:0] if_ltrap_cause_q;
  logic [3:0]  if_ltrap_mpu_reg_q;
  logic        if_ltrap_dbg_q;

  wire id_stall = load_use_stall || ex_stall || mem_stall || irq_hold;

  wire if_pc_misalign = (pc_q[1:0] != 2'b00);
  // Fault priority at fetch: misaligned PC > MPU execute > trigger. The MPU verdict
  // for a new 256-byte page may take a cycle (shared evaluator), so MPU and trigger
  // faults are only raised, and fetches only issued, once it is known.
  wire if_local_fault = if_pc_misalign || (if_mpu_ready && (if_mpu_fault || if_trig_hit));

  // DCSR.STEP: fetch exactly one instruction, then nothing until the debugger resumes
  wire step_mode = dcsr_q[2];
  wire step_ok   = !step_mode || !step_inflight_q;

  // Bus response arrives for the non-discarded inflight request
  wire bus_rsp_usable = if_outstanding_q && !if_discard_q && imem_rvalid_i;
  wire if_enable      = !core_frozen && !irq_hold && !if_ltrap_valid_q && step_ok;
  wire fb_room        = (fb_cnt_q == 2'd0) || ((fb_cnt_q == 2'd1) && !if_outstanding_q);

  assign imem_req_o  = if_enable && if_mpu_ready && !if_local_fault && fb_room &&
                       (!if_outstanding_q || imem_rvalid_i);
  assign imem_addr_o = pc_q;

  wire imem_accepted  = imem_req_o && imem_gnt_i;
  // Local faults are reported in program order: only once everything older has left IF
  wire if_ltrap_take  = if_enable && if_local_fault && !if_outstanding_q && (fb_cnt_q == 2'd0);

  wire    fb_pop    = (fb_cnt_q != 2'd0) && !id_stall;
  wire    fb_push   = bus_rsp_usable && ((fb_cnt_q != 2'd0) || id_stall);
  fetch_t fb_in;
  assign  fb_in     = '{err: imem_err_i, pc: if_pending_pc_q, instr: imem_rdata_i};

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      pc_q               <= RESET_PC;
      if_outstanding_q   <= 1'b0;
      if_pending_pc_q    <= 32'd0;
      if_discard_q       <= 1'b0;
      fb0_q              <= '0;
      fb1_q              <= '0;
      fb_cnt_q           <= 2'd0;
      if_ltrap_valid_q   <= 1'b0;
      if_ltrap_pc_q      <= 32'd0;
      if_ltrap_cause_q   <= 16'd0;
      if_ltrap_mpu_reg_q <= 4'd0;
      if_ltrap_dbg_q     <= 1'b0;
    end else begin
      // Inflight fetch
      if (imem_accepted) begin
        if_outstanding_q <= 1'b1;
        if_pending_pc_q  <= pc_q;
      end else if (imem_rvalid_i) begin
        if_outstanding_q <= 1'b0;
      end

      // Fetch buffer
      if (fb_pop) fb0_q <= fb1_q;
      if (fb_push) begin
        if ((fb_cnt_q - {1'b0, fb_pop}) == 2'd0) fb0_q <= fb_in;
        else                                     fb1_q <= fb_in;
      end
      fb_cnt_q <= fb_cnt_q + {1'b0, fb_push} - {1'b0, fb_pop};

      // Local IF trap entry (misaligned / MPU X / trigger)
      if (if_ltrap_valid_q) begin
        if (!id_stall) if_ltrap_valid_q <= 1'b0;
      end else if (if_ltrap_take) begin
        if_ltrap_valid_q   <= 1'b1;
        if_ltrap_pc_q      <= pc_q;
        if_ltrap_mpu_reg_q <= if_mpu_region;
        if_ltrap_dbg_q     <= !if_pc_misalign && !if_mpu_fault && if_trig_dbg;
        if_ltrap_cause_q   <= if_pc_misalign ? EXC_INSTR_MISALIGN :
                              if_mpu_fault   ? EXC_MPU_FAULT      : EXC_BREAKPOINT;
      end

      // Next PC. A redirect empties the buffer and marks a fetch still in flight, or
      // accepted in this very cycle, as wrong-path.
      if (wb_redirect || ex_redirect) begin
        pc_q             <= wb_redirect ? wb_redirect_pc : ex_redirect_pc;
        fb_cnt_q         <= 2'd0;
        if_ltrap_valid_q <= 1'b0;
        if_discard_q     <= imem_accepted || (if_outstanding_q && !imem_rvalid_i);
      end else begin
        if (imem_accepted || if_ltrap_take) pc_q <= pc_q + 32'd4;
        if (imem_rvalid_i || imem_accepted) if_discard_q <= 1'b0;
      end
    end
  end

  // Oldest instruction that ID has not issued: EPC of an interrupt, DPC of a debug halt
  wire [31:0] oldest_pc = if_ltrap_valid_q                    ? if_ltrap_pc_q   :
                          (fb_cnt_q != 2'd0)                  ? fb0_q.pc        :
                          (if_outstanding_q && !if_discard_q) ? if_pending_pc_q : pc_q;

  // ===========================================================================
  // Stage ID: Decode, Privilege/Fixed Checks & 2R1W Register File Read
  // ===========================================================================
  logic        id_valid;
  logic [31:0] id_pc, id_instr;
  logic        id_if_trap_valid;
  logic [15:0] id_if_trap_cause;
  logic [3:0]  id_if_mpu_reg;
  logic        id_if_dbg_trig;

  always_comb begin
    id_valid         = !core_frozen && (if_ltrap_valid_q || (fb_cnt_q != 2'd0) || bus_rsp_usable);
    id_pc            = if_pending_pc_q;
    id_instr         = imem_rdata_i;
    id_if_trap_valid = imem_err_i;
    id_if_trap_cause = EXC_INSTR_FAULT;
    id_if_mpu_reg    = 4'd0;
    id_if_dbg_trig   = 1'b0;

    if (dbg_halted_q) begin
      id_valid         = dbg_exec_valid_i;        // instruction injected by the debugger
      id_pc            = dpc_q;
      id_instr         = dbg_exec_instr_i;
      id_if_trap_valid = 1'b0;
    end else if (if_ltrap_valid_q) begin
      id_pc            = if_ltrap_pc_q;
      id_instr         = 32'd0;
      id_if_trap_valid = 1'b1;
      id_if_trap_cause = if_ltrap_cause_q;
      id_if_mpu_reg    = if_ltrap_mpu_reg_q;
      id_if_dbg_trig   = if_ltrap_dbg_q;
    end else if (fb_cnt_q != 2'd0) begin
      id_pc            = fb0_q.pc;
      id_instr         = fb0_q.instr;
      id_if_trap_valid = fb0_q.err;
    end
  end

  // Instantiate Manuscript Contract Reference Decoder
  logic        dec_valid, dec_illegal;
  logic [4:0]  dec_rd, dec_rs1, dec_rs2;
  logic [31:0] dec_imm;
  logic        dec_gpr_we, dec_fpr_we;
  logic        dec_mem_read, dec_mem_write;
  logic [1:0]  dec_mem_size;
  logic        dec_mem_signed;
  logic        dec_is_branch, dec_is_jump, dec_is_atomic, dec_is_csr, dec_is_priv, dec_is_fpu;
  logic [3:0]  dec_exec_unit;

  ms32_decoder_ref u_dec (
    .instr_i       (id_instr),
    .fpu_enabled_i (psw_fpu_en),
    .valid_o       (dec_valid),
    .illegal_o     (dec_illegal),
    .rd_o          (dec_rd),
    .rs1_o         (dec_rs1),
    .rs2_o         (dec_rs2),
    .imm_o         (dec_imm),
    .gpr_we_o      (dec_gpr_we),
    .fpr_we_o      (dec_fpr_we),
    .mem_read_o    (dec_mem_read),
    .mem_write_o   (dec_mem_write),
    .mem_size_o    (dec_mem_size),
    .mem_signed_o  (dec_mem_signed),
    .is_branch_o   (dec_is_branch),
    .is_jump_o     (dec_is_jump),
    .is_atomic_o   (dec_is_atomic),
    .is_csr_o      (dec_is_csr),
    .is_priv_o     (dec_is_priv),
    .is_fpu_o      (dec_is_fpu),
    .exec_unit_o   (dec_exec_unit)
  );

  // Enforce exact spec/ms32_isa.json fixed fields on OP_DSP_R accumulator sub-ops
  wire [5:0]  id_opcode  = id_instr[31:26];
  wire [10:0] id_funct11 = id_instr[10:0];
  logic id_dsp_fixed_bad;
  always_comb begin
    id_dsp_fixed_bad = 1'b0;
    if (id_opcode == OP_DSP_R) begin
      if ((id_funct11 >= F11_MACC) && (id_funct11 <= F11_MSUBU)) begin
        id_dsp_fixed_bad = (dec_rd != 5'd0);
      end else if (id_funct11 == F11_CLRACC) begin
        id_dsp_fixed_bad = (dec_rd != 5'd0) || (dec_rs1 != 5'd0) || (dec_rs2 != 5'd0);
      end else if ((id_funct11 == F11_MFACCLO) || (id_funct11 == F11_MFACCHI)) begin
        id_dsp_fixed_bad = (dec_rs1 != 5'd0) || (dec_rs2 != 5'd0);
      end else if ((id_funct11 == F11_MTACCLO) || (id_funct11 == F11_MTACCHI)) begin
        id_dsp_fixed_bad = (dec_rd != 5'd0) || (dec_rs2 != 5'd0);
      end
    end
  end

  // ERET, WFI and HALT make no sense inside debug mode: report them as an execution error
  wire id_dbg_bad = dbg_halted_q && (id_opcode == OP_SYS) &&
                    ((id_instr[15:12] == SYS4_ERET) || (id_instr[15:12] == SYS4_WFI) || (id_instr[15:12] == SYS4_HALT));

  wire id_illegal = dec_illegal || id_dsp_fixed_bad || id_dbg_bad;
  wire id_gpr_we  = !id_illegal && dec_gpr_we;
  wire id_fpr_we  = !id_illegal && dec_fpr_we;

  // Register File (2R1W Distributed S-SRAM + r2/sp shadow)
  logic        rf_we;
  logic [4:0]  rf_waddr;
  logic [31:0] rf_wdata;
  logic [31:0] id_rs1_data, id_rs2_data, sp_shadow_val;

  ms32_regfile u_regfile (
    .clk_i       (clk_i),
    .rst_ni      (rst_ni),
    .raddr1_i    (dec_rs1),
    .rdata1_o    (id_rs1_data),
    .raddr2_i    (dec_rs2),
    .rdata2_o    (id_rs2_data),
    .we_i        (rf_we),
    .waddr_i     (rf_waddr),
    .wdata_i     (rf_wdata),
    .sp_shadow_o (sp_shadow_val)
  );

  // ===========================================================================
  // ID/EX Pipeline Registers & Load-Use Hazard Interlock
  // ===========================================================================
  logic        id_ex_valid_q;
  logic [31:0] id_ex_pc_q, id_ex_instr_q, id_ex_imm_q;
  logic [4:0]  id_ex_rd_q, id_ex_rs1_q, id_ex_rs2_q;
  logic [31:0] id_ex_rs1_data_q, id_ex_rs2_data_q;
  logic        id_ex_gpr_we_q, id_ex_fpr_we_q;
  logic        id_ex_mem_read_q, id_ex_mem_write_q;
  logic [1:0]  id_ex_mem_size_q;
  logic        id_ex_mem_signed_q;
  logic        id_ex_is_branch_q, id_ex_is_atomic_q;
  logic        id_ex_is_csr_q;
  logic        id_ex_trap_valid_q, id_ex_trap_dbg_q;
  logic [15:0] id_ex_trap_cause_q;
  logic [31:0] id_ex_trap_tval_q;
  logic [3:0]  id_ex_mpu_reg_q;

  // Load-use stall: load in EX writes rd matched by ID's GPR/FPR source
  wire id_needs_gpr_rs1 = !id_illegal && !(id_opcode == OP_LUI || id_opcode == OP_AUIPC ||
                          id_opcode == OP_MOVHI || id_opcode == OP_JAL || id_opcode == OP_SYS ||
                          id_opcode == OP_SYSCALL || id_opcode == OP_BREAK ||
                          (id_opcode == OP_CSR && id_instr[14])) &&
                          !(dec_is_fpu && id_opcode == OP_FP_R &&
                            id_instr[10:0] != F11_FCVT_S_W && id_instr[10:0] != F11_FCVT_S_WU &&
                            id_instr[10:0] != F11_FMV_W_X);

  wire id_needs_gpr_rs2 = !id_illegal && (
                          id_opcode == OP_ALU_R || id_opcode == OP_MULDIV_R ||
                          (id_opcode == OP_BITMANIP_R && id_funct11 >= F11_ROL) ||
                          (id_opcode == OP_DSP_R && id_funct11 <= F11_MSUBU) ||
                          id_opcode == OP_SB || id_opcode == OP_SH || id_opcode == OP_SW ||
                          (id_opcode >= OP_BEQ && id_opcode <= OP_BGEU) ||
                          (id_opcode == OP_ATOMIC_R && id_instr[10:2] != AMO_LR_W));

  wire gpr_load_use = id_ex_valid_q && !id_ex_trap_valid_q && id_ex_mem_read_q &&
                      id_ex_gpr_we_q && (id_ex_rd_q != 5'd0) &&
                      ((id_needs_gpr_rs1 && (dec_rs1 == id_ex_rd_q)) ||
                       (id_needs_gpr_rs2 && (dec_rs2 == id_ex_rd_q)));

  wire fpr_load_use = id_ex_valid_q && !id_ex_trap_valid_q && id_ex_mem_read_q &&
                      id_ex_fpr_we_q && dec_is_fpu &&
                      ((dec_rs1 == id_ex_rd_q) || (dec_rs2 == id_ex_rd_q));

  assign load_use_stall = id_valid && !id_if_trap_valid && (gpr_load_use || fpr_load_use);

  // Forwarding values declared early for ID/EX stall refresh
  logic [31:0] ex_op_a, ex_op_b;
  logic [63:0] acc_fwd;          // DSP accumulator with EX/MEM and MEM/WB forwarding

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      id_ex_valid_q      <= 1'b0;
      id_ex_pc_q         <= 32'd0;
      id_ex_instr_q      <= 32'd0;
      id_ex_imm_q        <= 32'd0;
      id_ex_rd_q         <= 5'd0;
      id_ex_rs1_q        <= 5'd0;
      id_ex_rs2_q        <= 5'd0;
      id_ex_rs1_data_q   <= 32'd0;
      id_ex_rs2_data_q   <= 32'd0;
      id_ex_gpr_we_q     <= 1'b0;
      id_ex_fpr_we_q     <= 1'b0;
      id_ex_mem_read_q   <= 1'b0;
      id_ex_mem_write_q  <= 1'b0;
      id_ex_mem_size_q   <= 2'd0;
      id_ex_mem_signed_q <= 1'b0;
      id_ex_is_branch_q  <= 1'b0;
      id_ex_is_atomic_q  <= 1'b0;
      id_ex_is_csr_q     <= 1'b0;
      id_ex_trap_valid_q <= 1'b0;
      id_ex_trap_dbg_q   <= 1'b0;
      id_ex_trap_cause_q <= 16'd0;
      id_ex_trap_tval_q  <= 32'd0;
      id_ex_mpu_reg_q    <= 4'd0;
    end else if (wb_redirect || ex_redirect) begin
      id_ex_valid_q <= 1'b0;
    end else if (ex_stall || mem_stall) begin
      // Keep EX operand latches refreshed with latest forwarded WB values during multi-cycle stalls
      if (id_ex_valid_q) begin
        id_ex_rs1_data_q <= ex_op_a;
        id_ex_rs2_data_q <= ex_op_b;
      end
    end else if (load_use_stall || irq_hold || !id_valid) begin
      id_ex_valid_q <= 1'b0;
    end else begin
      id_ex_valid_q      <= 1'b1;
      id_ex_pc_q         <= id_pc;
      id_ex_instr_q      <= id_instr;
      id_ex_imm_q        <= dec_imm;
      id_ex_rd_q         <= dec_rd;
      id_ex_rs1_q        <= dec_rs1;
      id_ex_rs2_q        <= dec_rs2;
      id_ex_rs1_data_q   <= id_rs1_data;
      id_ex_rs2_data_q   <= id_rs2_data;
      id_ex_gpr_we_q     <= id_gpr_we && !id_if_trap_valid && !(dec_is_priv && !cur_priv);
      id_ex_fpr_we_q     <= id_fpr_we && !id_if_trap_valid && !(dec_is_priv && !cur_priv);
      id_ex_mem_read_q   <= !id_illegal && dec_mem_read  && !id_if_trap_valid;
      id_ex_mem_write_q  <= !id_illegal && dec_mem_write && !id_if_trap_valid;
      id_ex_mem_size_q   <= dec_mem_size;
      id_ex_mem_signed_q <= dec_mem_signed;
      id_ex_is_branch_q  <= !id_illegal && dec_is_branch && !id_if_trap_valid;
      id_ex_is_atomic_q  <= !id_illegal && dec_is_atomic && !id_if_trap_valid;
      id_ex_is_csr_q     <= !id_illegal && dec_is_csr    && !id_if_trap_valid;
      id_ex_mpu_reg_q    <= id_if_mpu_reg;

      if (id_if_trap_valid) begin
        id_ex_trap_valid_q <= 1'b1;
        id_ex_trap_dbg_q   <= id_if_dbg_trig;
        id_ex_trap_cause_q <= id_if_trap_cause;
        id_ex_trap_tval_q  <= id_pc;
      end else if (id_illegal) begin
        id_ex_trap_valid_q <= 1'b1;
        id_ex_trap_dbg_q   <= 1'b0;
        id_ex_trap_cause_q <= EXC_ILLEGAL_INSTR;
        id_ex_trap_tval_q  <= id_instr;
      end else if (dec_is_priv && !cur_priv) begin
        id_ex_trap_valid_q <= 1'b1;
        id_ex_trap_dbg_q   <= 1'b0;
        id_ex_trap_cause_q <= EXC_PRIV_VIOLATION;
        id_ex_trap_tval_q  <= id_instr;
      end else begin
        id_ex_trap_valid_q <= 1'b0;
        id_ex_trap_dbg_q   <= 1'b0;
        id_ex_trap_cause_q <= 16'd0;
        id_ex_trap_tval_q  <= 32'd0;
      end
    end
  end

  // ===========================================================================
  // Stage EX: Forwarding, Execution Units, CSR Decode/Read, Branches
  // ===========================================================================
  logic [31:0] ex_mem_pc_q, ex_mem_instr_q, ex_mem_store_data_q;
  logic [31:0] ex_mem_fpr_res_q;
  logic [4:0]  ex_mem_fpu_flags_q;
  logic        ex_mem_mem_read_q, ex_mem_mem_write_q;
  logic [1:0]  ex_mem_mem_size_q;
  logic        ex_mem_mem_signed_q, ex_mem_is_atomic_q;
  logic        ex_mem_csr_we_q;
  logic [11:0] ex_mem_csr_addr_q;
  logic [31:0] ex_mem_csr_wdata_q;
  logic        ex_mem_acc_we_q;
  logic [63:0] ex_mem_acc_wdata_q;
  logic        ex_mem_is_eret_q, ex_mem_is_wfi_q, ex_mem_is_fencei_q, ex_mem_is_mpuinv_q, ex_mem_is_halt_q;
  logic        ex_mem_trap_dbg_q;
  logic [15:0] ex_mem_trap_cause_q;
  logic [31:0] ex_mem_trap_tval_q;
  logic [3:0]  ex_mem_mpu_reg_q;
  // MEM/WB pipeline register declarations (declared early: used for EX/MEM forwarding)
  logic [31:0] mem_wb_pc_q, mem_wb_instr_q, mem_wb_alu_res_q, mem_wb_fpr_res_q;
  logic [4:0]  mem_wb_fpu_flags_q;
  logic        mem_wb_mem_read_q, mem_wb_mem_write_q, mem_wb_mem_wait_q;
  logic [1:0]  mem_wb_mem_size_q;
  logic        mem_wb_mem_signed_q;
  logic        mem_wb_is_lr_q, mem_wb_is_sc_q, mem_wb_sc_ok_q, mem_wb_is_amo_q;
  logic [31:0] mem_wb_mem_addr_q, mem_wb_store_val_q, mem_wb_amo_old_q;
  logic        mem_wb_csr_we_q;
  logic [11:0] mem_wb_csr_addr_q;
  logic [31:0] mem_wb_csr_wdata_q;
  logic        mem_wb_acc_we_q;
  logic [63:0] mem_wb_acc_wdata_q;
  logic        mem_wb_is_eret_q, mem_wb_is_wfi_q, mem_wb_is_fencei_q, mem_wb_is_mpuinv_q, mem_wb_is_halt_q;
  logic        mem_wb_trap_dbg_q;
  logic [15:0] mem_wb_trap_cause_q;
  logic [31:0] mem_wb_trap_tval_q;
  logic [3:0]  mem_wb_mpu_reg_q, mem_wb_mpu_kind_q;
  logic        mem_wb_is_mpu_fault_q;
  logic        ex_mem_valid_q, ex_mem_gpr_we_q, ex_mem_fpr_we_q;
  logic [4:0]  ex_mem_rd_q;
  logic [31:0] ex_mem_alu_res_q;
  logic        ex_mem_trap_valid_q;

  logic        mem_wb_valid_q, mem_wb_gpr_we_q, mem_wb_fpr_we_q;
  logic [4:0]  mem_wb_rd_q;
  logic [31:0] mem_wb_fwd_val;
  logic        mem_wb_trap_valid_q;

  // EX->EX & MEM->EX GPR bypass
  always_comb begin
    if (ex_mem_valid_q && !ex_mem_trap_valid_q && ex_mem_gpr_we_q &&
        (ex_mem_rd_q != 5'd0) && (ex_mem_rd_q == id_ex_rs1_q)) begin
      ex_op_a = ex_mem_alu_res_q;
    end else if (mem_wb_valid_q && !mem_wb_trap_valid_q && mem_wb_gpr_we_q &&
                 (mem_wb_rd_q != 5'd0) && (mem_wb_rd_q == id_ex_rs1_q)) begin
      ex_op_a = mem_wb_fwd_val;
    end else begin
      ex_op_a = id_ex_rs1_data_q;
    end

    if (ex_mem_valid_q && !ex_mem_trap_valid_q && ex_mem_gpr_we_q &&
        (ex_mem_rd_q != 5'd0) && (ex_mem_rd_q == id_ex_rs2_q)) begin
      ex_op_b = ex_mem_alu_res_q;
    end else if (mem_wb_valid_q && !mem_wb_trap_valid_q && mem_wb_gpr_we_q &&
                 (mem_wb_rd_q != 5'd0) && (mem_wb_rd_q == id_ex_rs2_q)) begin
      ex_op_b = mem_wb_fwd_val;
    end else begin
      ex_op_b = id_ex_rs2_data_q;
    end
  end

  wire [5:0]  ex_opcode  = id_ex_instr_q[31:26];
  wire [10:0] ex_funct11 = id_ex_instr_q[10:0];
  wire [5:0]  ex_funct6  = id_ex_instr_q[5:0];
  wire [4:0]  ex_imm5a   = id_ex_instr_q[15:11];
  wire [4:0]  ex_imm5b   = id_ex_instr_q[10:6];
  wire [3:0]  ex_subop4  = id_ex_instr_q[15:12];
  wire [11:0] ex_csr12   = id_ex_instr_q[11:0];
  assign ex_csr_raddr = ex_csr12;

  // Not gated by wb_redirect: every consumer is flushed by it with priority (register or kill_i)
  wire ex_active = id_ex_valid_q && !id_ex_trap_valid_q;

  // ALU / Shifter / BitManip
  logic [31:0] alu_shift_res;
  ms32_alu_shift u_alu_shift (
    .opcode_i  (ex_opcode),
    .funct11_i (ex_funct11),
    .funct6_i  (ex_funct6),
    .imm5a_i   (ex_imm5a),
    .imm5b_i   (ex_imm5b),
    .pc_i      (id_ex_pc_q),
    .op_a_i    (ex_op_a),
    .op_b_i    (ex_op_b),
    .imm_i     (id_ex_imm_q),
    .result_o  (alu_shift_res)
  );

  // C-02: an operation still waiting in EX has no side effects yet, so an interrupt squashes
  // it and it runs again from scratch after ERET. Interrupt latency is then independent of
  // the 32-cycle divider and of the multi-cycle multiplier and FPU.
  wire ex_abandon = irq_hold && ex_stall;

  // Multi-cycle units latch their operands when they start. While a load in WB still waits for
  // its data (SDRAM, XIP flash, expansion bus), a forwarded operand is not valid yet, so none
  // of them may start.
  wire ex_ops_valid = !wb_waiting_rsp;

  // DSP Multiplier & Zfx Accumulator
  wire ex_is_mul_dsp_req = ex_active && ex_ops_valid && ((ex_opcode == OP_MULDIV_R && ex_funct11 <= F11_MULHU) ||
                                         (ex_opcode == OP_DSP_R));
  logic        mul_dsp_busy;
  logic [31:0] mul_dsp_res;
  logic        mul_dsp_acc_we;
  logic [63:0] mul_dsp_acc_wdata;

  ms32_mul_dsp #(
    .MUL_FAST(MUL_FAST)
  ) u_mul_dsp (
    .clk_i       (clk_i),
    .rst_ni      (rst_ni),
    .req_valid_i (ex_is_mul_dsp_req),
    .mem_stall_i (mem_stall),
    .kill_i      (wb_redirect || ex_abandon),
    .opcode_i    (ex_opcode),
    .funct11_i   (ex_funct11),
    .op_a_i      (ex_op_a),
    .op_b_i      (ex_op_b),
    .acc_q_i     (acc_fwd),
    .busy_o      (mul_dsp_busy),
    .result_o    (mul_dsp_res),
    .acc_we_o    (mul_dsp_acc_we),
    .acc_wdata_o (mul_dsp_acc_wdata)
  );

  // 32-Cycle Divider
  wire ex_is_div_req = ex_active && ex_ops_valid && (ex_opcode == OP_MULDIV_R) && (ex_funct11 >= F11_DIV);
  logic        div_busy;
  logic [31:0] div_res;

  ms32_divider u_divider (
    .clk_i       (clk_i),
    .rst_ni      (rst_ni),
    .start_i     (ex_is_div_req),
    .mem_stall_i (mem_stall),
    .kill_i      (wb_redirect || ex_abandon),
    .funct11_i   (ex_funct11),
    .op_a_i      (ex_op_a),
    .op_b_i      (ex_op_b),
    .busy_o      (div_busy),
    .result_o    (div_res)
  );

  // Optional FPU
  // FP instructions read FCSR.RM in EX, so they wait for an older CSR write to retire first
  wire fp_csr_stall  = ENABLE_FPU && ex_active && (ex_opcode == OP_FP_R) &&
                       ((ex_mem_valid_q && ex_mem_csr_we_q) || (mem_wb_valid_q && mem_wb_csr_we_q));
  wire ex_is_fpu_req = ex_active && ex_ops_valid && (ex_opcode == OP_FP_R) && !fp_csr_stall;
  logic        fpu_busy;
  logic [31:0] fpu_fs1_data, fpu_fs2_data;
  logic [31:0] fpu_gpr_res, fpu_fpr_res;
  logic [4:0]  fpu_fflags;
  logic        wb_fpr_we_final;
  logic [4:0]  wb_fpr_waddr;
  logic [31:0] wb_fpr_wdata;

  ms32_fpu #(
    .ENABLE_FPU(ENABLE_FPU)
  ) u_fpu (
    .clk_i          (clk_i),
    .rst_ni         (rst_ni),
    .req_valid_i    (ex_is_fpu_req),
    .mem_stall_i    (mem_stall),
    .kill_i         (wb_redirect || ex_abandon),
    .funct11_i      (ex_funct11),
    .fs1_addr_i     (id_ex_rs1_q),
    .fs2_addr_i     (id_ex_rs2_q),
    .gpr_a_i        (ex_op_a),
    .rm_i           (fcsr_q[7:5]),
    .fs1_data_o     (fpu_fs1_data),
    .fs2_data_o     (fpu_fs2_data),
    .mem_fpr_we_i   (ex_mem_valid_q && ex_mem_fpr_we_q && !ex_mem_mem_read_q),
    .mem_fpr_waddr_i(ex_mem_rd_q),
    .mem_fpr_wdata_i(ex_mem_fpr_res_q),
    .wb_fpr_we_i    (wb_fpr_we_final),
    .wb_fpr_waddr_i (wb_fpr_waddr),
    .wb_fpr_wdata_i (wb_fpr_wdata),
    .busy_o         (fpu_busy),
    .gpr_result_o   (fpu_gpr_res),
    .fpr_result_o   (fpu_fpr_res),
    .fflags_o       (fpu_fflags)
  );

  // CSR reads see fully retired state: wait until every older instruction has left
  // MEM and WB, so acc_lo/hi, fcsr flags, instret and friends are never stale.
  wire csr_drain_stall = ex_active && id_ex_is_csr_q && (ex_mem_valid_q || mem_wb_valid_q);

  assign ex_stall = mul_dsp_busy || div_busy || fpu_busy || csr_drain_stall || fp_csr_stall;

  // Branch & Jump Resolution
  logic branch_taken;
  always_comb begin
    branch_taken = 1'b0;
    if (ex_active && id_ex_is_branch_q) begin
      case (ex_opcode)
        OP_BEQ:  branch_taken = (ex_op_a == ex_op_b);
        OP_BNE:  branch_taken = (ex_op_a != ex_op_b);
        OP_BLT:  branch_taken = ($signed(ex_op_a) < $signed(ex_op_b));
        OP_BGE:  branch_taken = ($signed(ex_op_a) >= $signed(ex_op_b));
        OP_BLTU: branch_taken = (ex_op_a < ex_op_b);
        OP_BGEU: branch_taken = (ex_op_a >= ex_op_b);
        default: branch_taken = 1'b0;
      endcase
    end
  end

  wire is_jal  = ex_active && (ex_opcode == OP_JAL);
  wire is_jalr = ex_active && (ex_opcode == OP_JALR);
  assign ex_redirect    = (!mem_stall && !ex_stall && (branch_taken || is_jal || is_jalr)) || ex_abandon;
  assign ex_redirect_pc = ex_abandon ? id_ex_pc_q :
                          is_jalr    ? ((ex_op_a + id_ex_imm_q) & 32'hFFFF_FFFC)
                                     : (id_ex_pc_q + id_ex_imm_q);

  // ---- CSR Existence, Privilege, Read & Write Payload Preparation in EX ----
  logic        csr_exists, csr_is_ro, csr_is_kern;
  logic [31:0] csr_read_val;

  always_comb begin
    csr_exists   = 1'b1;
    csr_is_ro    = 1'b0;
    csr_is_kern  = 1'b1;
    csr_read_val = 32'h0000_0000;

    if (mpu_csr_hit) begin
      csr_read_val = mpu_csr_rdata;
      csr_is_kern  = 1'b1;
      csr_is_ro    = 1'b0;
    end else if (clic_csr_hit) begin
      csr_read_val = clic_csr_rdata;
      csr_is_kern  = (ex_csr12 != CSR_TIME) && (ex_csr12 != CSR_TIMEH);
      csr_is_ro    = (ex_csr12 == CSR_IRQ_ACK) || (ex_csr12 == CSR_TIME) || (ex_csr12 == CSR_TIMEH);
    end else if (trig_csr_hit) begin
      csr_read_val = trig_csr_rdata;
      csr_is_kern  = 1'b1;
      csr_is_ro    = 1'b0;
    end else begin
      case (ex_csr12)
        CSR_ISA_ID:    begin csr_is_ro = 1'b1; csr_is_kern = 1'b0; csr_read_val = MS32_ISA_ID_VALUE; end
        CSR_EXT_MASK:  begin csr_is_ro = 1'b1; csr_is_kern = 1'b0; csr_read_val = EXT_MASK_VAL; end
        CSR_IMPL_ID:   begin csr_is_ro = 1'b1; csr_is_kern = 1'b0; csr_read_val = IMPL_ID_VAL; end
        CSR_HART_ID:   begin csr_is_ro = 1'b1; csr_is_kern = 1'b0; csr_read_val = {24'd0, hart_id_i}; end
        CSR_PSW:       csr_read_val = psw_q;
        CSR_EPSW:      csr_read_val = epsw_q;
        CSR_EPC:       csr_read_val = epc_q;
        CSR_ECAUSE:    csr_read_val = ecause_q;
        CSR_ETVAL:     csr_read_val = etval_q;
        CSR_VTBASE:    csr_read_val = vtbase_q;
        CSR_KSP:       csr_read_val = ksp_q;
        CSR_USP:       csr_read_val = usp_q;
        CSR_KSCRATCH0: csr_read_val = kscratch_q[0];
        CSR_KSCRATCH1: csr_read_val = kscratch_q[1];
        CSR_KSCRATCH2: csr_read_val = kscratch_q[2];
        CSR_KSCRATCH3: csr_read_val = kscratch_q[3];
        CSR_CYCLE:     begin csr_is_ro = 1'b1; csr_is_kern = 1'b0; csr_read_val = cycle_q[31:0]; end
        CSR_CYCLEH:    begin csr_is_ro = 1'b1; csr_is_kern = 1'b0; csr_read_val = cycle_q[63:32]; end
        CSR_INSTRET:   begin csr_is_ro = 1'b1; csr_is_kern = 1'b0; csr_read_val = instret_q[31:0]; end
        CSR_INSTRETH:  begin csr_is_ro = 1'b1; csr_is_kern = 1'b0; csr_read_val = instret_q[63:32]; end
        CSR_ACC_LO:    begin csr_is_kern = 1'b0; csr_read_val = acc_q[31:0]; end
        CSR_ACC_HI:    begin csr_is_kern = 1'b0; csr_read_val = acc_q[63:32]; end
        CSR_FCSR:      begin csr_is_kern = 1'b0; csr_read_val = {24'd0, fcsr_q}; end
        CSR_DCSR:      csr_read_val = dcsr_q;
        CSR_DPC:       csr_read_val = dpc_q;
        CSR_DSCRATCH:  csr_read_val = dscratch_q;
        default:       begin csr_exists = 1'b0; csr_is_kern = 1'b0; end
      endcase
    end
  end

  wire csr_is_imm     = ex_subop4[2]; // CSR4_CSRRWI/SI/CI
  wire csr_will_write = (ex_subop4[1:0] == 2'b00) || (id_ex_rs1_q != 5'd0);
  wire [31:0] csr_src_val = csr_is_imm ? {27'd0, id_ex_rs1_q} : ex_op_a;
  logic [31:0] csr_new_val;
  always_comb begin
    case (ex_subop4[1:0])
      2'b00:   csr_new_val = csr_src_val;                 // CSRRW/I
      2'b01:   csr_new_val = csr_read_val | csr_src_val;  // CSRRS/I
      default: csr_new_val = csr_read_val & ~csr_src_val; // CSRRC/I
    endcase
  end

  wire csr_illegal_trap = ex_active && id_ex_is_csr_q &&
                          (!csr_exists || (csr_will_write && csr_is_ro && !(csr_is_kern && !cur_priv)));
  wire csr_priv_trap    = ex_active && id_ex_is_csr_q && csr_exists && csr_is_kern && !cur_priv;
  wire ex_is_syscall    = ex_active && (ex_opcode == OP_SYSCALL);
  wire ex_is_break      = ex_active && (ex_opcode == OP_BREAK);
  wire ex_break_dbg     = ex_is_break && (cur_priv ? dcsr_q[15] : dcsr_q[12]);

  // Select EX result
  logic [31:0] ex_result;
  always_comb begin
    if (id_ex_is_csr_q) begin
      ex_result = csr_read_val;
    end else if (ex_opcode == OP_MULDIV_R) begin
      ex_result = (ex_funct11 >= F11_DIV) ? div_res : mul_dsp_res;
    end else if (ex_opcode == OP_DSP_R) begin
      ex_result = mul_dsp_res;
    end else if (ex_opcode == OP_FP_R) begin
      ex_result = fpu_gpr_res;
    end else if (id_ex_mem_read_q || id_ex_mem_write_q) begin
      // Effective data memory address (AMO/LR/SC have 0 offset)
      ex_result = id_ex_is_atomic_q ? ex_op_a : (ex_op_a + id_ex_imm_q);
    end else begin
      ex_result = alu_shift_res;
    end
  end

  // ===========================================================================
  // EX/MEM Pipeline Registers
  // ===========================================================================

  // Accumulator forwarding for back-to-back macc/msub/mtacc/mfacc
  assign acc_fwd = (ex_mem_valid_q && ex_mem_acc_we_q) ? ex_mem_acc_wdata_q :
                   (mem_wb_valid_q && mem_wb_acc_we_q) ? mem_wb_acc_wdata_q : acc_q;

  wire ex_any_trap = id_ex_trap_valid_q || csr_illegal_trap || csr_priv_trap || ex_is_syscall || ex_is_break;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      ex_mem_valid_q      <= 1'b0;
      ex_mem_pc_q         <= 32'd0;
      ex_mem_instr_q      <= 32'd0;
      ex_mem_rd_q         <= 5'd0;
      ex_mem_alu_res_q    <= 32'd0;
      ex_mem_store_data_q <= 32'd0;
      ex_mem_fpr_res_q    <= 32'd0;
      ex_mem_fpu_flags_q  <= 5'd0;
      ex_mem_gpr_we_q     <= 1'b0;
      ex_mem_fpr_we_q     <= 1'b0;
      ex_mem_mem_read_q   <= 1'b0;
      ex_mem_mem_write_q  <= 1'b0;
      ex_mem_mem_size_q   <= 2'd0;
      ex_mem_mem_signed_q <= 1'b0;
      ex_mem_is_atomic_q  <= 1'b0;
      ex_mem_csr_we_q     <= 1'b0;
      ex_mem_csr_addr_q   <= 12'd0;
      ex_mem_csr_wdata_q  <= 32'd0;
      ex_mem_acc_we_q     <= 1'b0;
      ex_mem_acc_wdata_q  <= 64'd0;
      ex_mem_is_eret_q    <= 1'b0;
      ex_mem_is_wfi_q     <= 1'b0;
      ex_mem_is_fencei_q  <= 1'b0;
      ex_mem_is_mpuinv_q  <= 1'b0;
      ex_mem_is_halt_q    <= 1'b0;
      ex_mem_trap_valid_q <= 1'b0;
      ex_mem_trap_dbg_q   <= 1'b0;
      ex_mem_trap_cause_q <= 16'd0;
      ex_mem_trap_tval_q  <= 32'd0;
      ex_mem_mpu_reg_q    <= 4'd0;
    end else if (wb_redirect) begin
      ex_mem_valid_q <= 1'b0;
    end else if (!mem_stall) begin
      if (!id_ex_valid_q || ex_stall) begin
        ex_mem_valid_q <= 1'b0;
      end else begin
        ex_mem_valid_q      <= 1'b1;
        ex_mem_pc_q         <= id_ex_pc_q;
        ex_mem_instr_q      <= id_ex_instr_q;
        ex_mem_rd_q         <= id_ex_rd_q;
        ex_mem_alu_res_q    <= ex_result;
        ex_mem_store_data_q <= (ex_opcode == OP_FSW) ? fpu_fs2_data : ex_op_b;
        ex_mem_fpr_res_q    <= fpu_fpr_res;
        ex_mem_fpu_flags_q  <= (ex_opcode == OP_FP_R) ? fpu_fflags : 5'd0;
        ex_mem_gpr_we_q     <= id_ex_gpr_we_q && !ex_any_trap;
        ex_mem_fpr_we_q     <= id_ex_fpr_we_q && !ex_any_trap;
        ex_mem_mem_read_q   <= id_ex_mem_read_q  && !ex_any_trap;
        ex_mem_mem_write_q  <= id_ex_mem_write_q && !ex_any_trap;
        ex_mem_mem_size_q   <= id_ex_mem_size_q;
        ex_mem_mem_signed_q <= id_ex_mem_signed_q;
        ex_mem_is_atomic_q  <= id_ex_is_atomic_q && !ex_any_trap;
        ex_mem_csr_we_q     <= id_ex_is_csr_q && csr_will_write && !ex_any_trap;
        ex_mem_csr_addr_q   <= ex_csr12;
        ex_mem_csr_wdata_q  <= csr_new_val;
        ex_mem_acc_we_q     <= mul_dsp_acc_we && !ex_any_trap;
        ex_mem_acc_wdata_q  <= mul_dsp_acc_wdata;
        ex_mem_is_eret_q    <= (ex_opcode == OP_SYS) && (ex_subop4 == SYS4_ERET)    && !ex_any_trap;
        ex_mem_is_wfi_q     <= (ex_opcode == OP_SYS) && (ex_subop4 == SYS4_WFI)     && !ex_any_trap;
        ex_mem_is_fencei_q  <= (ex_opcode == OP_SYS) && (ex_subop4 == SYS4_FENCE_I) && !ex_any_trap;
        ex_mem_is_mpuinv_q  <= (ex_opcode == OP_SYS) && (ex_subop4 == SYS4_MPU_INV) && !ex_any_trap;
        ex_mem_is_halt_q    <= (ex_opcode == OP_SYS) && (ex_subop4 == SYS4_HALT)    && !ex_any_trap;
        ex_mem_mpu_reg_q    <= id_ex_mpu_reg_q;

        if (id_ex_trap_valid_q) begin
          ex_mem_trap_valid_q <= 1'b1;
          ex_mem_trap_dbg_q   <= id_ex_trap_dbg_q;
          ex_mem_trap_cause_q <= id_ex_trap_cause_q;
          ex_mem_trap_tval_q  <= id_ex_trap_tval_q;
        end else if (csr_priv_trap) begin
          ex_mem_trap_valid_q <= 1'b1;
          ex_mem_trap_dbg_q   <= 1'b0;
          ex_mem_trap_cause_q <= EXC_PRIV_VIOLATION;
          ex_mem_trap_tval_q  <= id_ex_instr_q;
        end else if (csr_illegal_trap) begin
          ex_mem_trap_valid_q <= 1'b1;
          ex_mem_trap_dbg_q   <= 1'b0;
          ex_mem_trap_cause_q <= EXC_ILLEGAL_INSTR;
          ex_mem_trap_tval_q  <= id_ex_instr_q;
        end else if (ex_is_break) begin
          ex_mem_trap_valid_q <= 1'b1;
          ex_mem_trap_dbg_q   <= ex_break_dbg;
          ex_mem_trap_cause_q <= EXC_BREAKPOINT;
          ex_mem_trap_tval_q  <= id_ex_imm_q;
        end else if (ex_is_syscall) begin
          ex_mem_trap_valid_q <= 1'b1;
          ex_mem_trap_dbg_q   <= 1'b0;
          ex_mem_trap_cause_q <= EXC_SYSCALL;
          ex_mem_trap_tval_q  <= id_ex_imm_q;
        end else begin
          ex_mem_trap_valid_q <= 1'b0;
          ex_mem_trap_dbg_q   <= 1'b0;
          ex_mem_trap_cause_q <= 16'd0;
          ex_mem_trap_tval_q  <= 32'd0;
        end
      end
    end
  end

  // ===========================================================================
  // Stage MEM: Alignment, MPU R/W, Triggers, LR/SC/AMO FSM & Bus Request
  // ===========================================================================

  wire [8:0] mem_amo_op = ex_mem_instr_q[10:2];
  wire mem_is_lr  = ex_mem_is_atomic_q && (mem_amo_op == AMO_LR_W);
  wire mem_is_sc  = ex_mem_is_atomic_q && (mem_amo_op == AMO_SC_W);
  wire mem_is_amo = ex_mem_is_atomic_q && (mem_amo_op >= AMO_AMOSWAP_W);

  wire mem_active = ex_mem_valid_q && !ex_mem_trap_valid_q;
  wire mem_has_op = mem_active && (ex_mem_mem_read_q || ex_mem_mem_write_q);

  assign mem_eff_addr = ex_mem_alu_res_q;

  wire mem_misalign = mem_has_op && (
    ((ex_mem_mem_size_q == 2'b01) && (mem_eff_addr[0] != 1'b0)) ||
    ((ex_mem_mem_size_q == 2'b10) && (mem_eff_addr[1:0] != 2'b00))
  );

  // Reservation as seen by MEM: forward the effect of the instruction now in WB, so an
  // sc.w directly behind lr.w (or behind a store to the reserved word) decides correctly.
  // If the WB instruction traps instead, wb_redirect flushes this sc.w anyway.
  wire wb_res_live  = mem_wb_valid_q && !mem_wb_trap_valid_q;
  wire res_fwd_valid = (wb_res_live && mem_wb_is_lr_q) ? 1'b1 :
                       (wb_res_live && mem_wb_is_sc_q) ? 1'b0 :
                       (wb_res_live && mem_wb_mem_write_q && (mem_wb_mem_addr_q[31:2] == res_addr_q)) ? 1'b0 :
                       res_valid_q;
  wire [29:0] res_fwd_addr = (wb_res_live && mem_wb_is_lr_q) ? mem_wb_mem_addr_q[31:2] : res_addr_q;
  wire sc_will_succeed = res_fwd_valid && (res_fwd_addr == mem_eff_addr[31:2]);

  // MPU R/W ports gated on alignment
  assign mem_mpu_req_r = mem_has_op && !mem_misalign && ex_mem_mem_read_q;
  assign mem_mpu_req_w = mem_has_op && !mem_misalign && ex_mem_mem_write_q;

  // Trigger R/W ports gated on alignment and MPU pass, and SC fail performs no write
  assign mem_trig_req_r = mem_mpu_req_r && !mem_mpu_fault && !dbg_halted_q;
  assign mem_trig_req_w = mem_mpu_req_w && !mem_mpu_fault && !dbg_halted_q && (!mem_is_sc || sc_will_succeed);

  wire mem_local_trap = mem_misalign || mem_mpu_fault || mem_trig_hit;

  // AMO 2-phase RMW state machine in MEM
  typedef enum logic [1:0] {
    AMO_IDLE   = 2'd0,
    AMO_RD_RSP = 2'd1,
    AMO_WR_REQ = 2'd2
  } amo_state_t;

  amo_state_t  amo_state_q;
  logic [31:0] amo_old_q;

  // Compute AMO ALU result from amo_old_q and ex_mem_store_data_q
  logic [31:0] amo_new_val;
  always_comb begin
    case (mem_amo_op)
      AMO_AMOSWAP_W: amo_new_val = ex_mem_store_data_q;
      AMO_AMOADD_W:  amo_new_val = amo_old_q + ex_mem_store_data_q;
      AMO_AMOAND_W:  amo_new_val = amo_old_q & ex_mem_store_data_q;
      AMO_AMOOR_W:   amo_new_val = amo_old_q | ex_mem_store_data_q;
      AMO_AMOXOR_W:  amo_new_val = amo_old_q ^ ex_mem_store_data_q;
      AMO_AMOMIN_W:  amo_new_val = ($signed(amo_old_q) < $signed(ex_mem_store_data_q)) ? amo_old_q : ex_mem_store_data_q;
      AMO_AMOMAX_W:  amo_new_val = ($signed(amo_old_q) > $signed(ex_mem_store_data_q)) ? amo_old_q : ex_mem_store_data_q;
      AMO_AMOMINU_W: amo_new_val = (amo_old_q < ex_mem_store_data_q) ? amo_old_q : ex_mem_store_data_q;
      AMO_AMOMAXU_W: amo_new_val = (amo_old_q > ex_mem_store_data_q) ? amo_old_q : ex_mem_store_data_q;
      default:       amo_new_val = ex_mem_store_data_q;
    endcase
  end

  // Drive external DMEM bus. The request itself depends only on pipeline registers; whether
  // it may have an effect is decided in parallel and reported as dmem_kill_o. A killed
  // request still waits for its grant, then leaves MEM as a trap (or as a failed sc.w).
  wire normal_bus_op = mem_has_op && !mem_is_amo;
  wire mem_kill      = wb_redirect || mem_local_trap || (mem_is_sc && !sc_will_succeed);
  assign dmem_kill_o = mem_kill;

  always_comb begin
    dmem_req_o   = 1'b0;
    dmem_addr_o  = mem_eff_addr;
    dmem_we_o    = 1'b0;
    dmem_be_o    = 4'b1111;
    dmem_wdata_o = ex_mem_store_data_q;
    dmem_lock_o  = 1'b0;

    if (!wb_waiting_rsp) begin
      if (mem_is_amo && mem_has_op) begin
        dmem_lock_o = 1'b1;
        if (amo_state_q == AMO_IDLE) begin
          dmem_req_o = 1'b1;
          dmem_we_o  = 1'b0;
        end else if (amo_state_q == AMO_WR_REQ) begin
          dmem_req_o   = 1'b1;
          dmem_we_o    = 1'b1;
          dmem_wdata_o = amo_new_val;
        end
      end else if (normal_bus_op) begin
        dmem_req_o = 1'b1;
        dmem_we_o  = ex_mem_mem_write_q;
        if (ex_mem_mem_size_q == 2'b00) begin
          dmem_be_o    = 4'b0001 << mem_eff_addr[1:0];
          dmem_wdata_o = {4{ex_mem_store_data_q[7:0]}};
        end else if (ex_mem_mem_size_q == 2'b01) begin
          dmem_be_o    = mem_eff_addr[1] ? 4'b1100 : 4'b0011;
          dmem_wdata_o = {2{ex_mem_store_data_q[15:0]}};
        end else begin
          dmem_be_o    = 4'b1111;
          dmem_wdata_o = ex_mem_store_data_q;
        end
      end
    end
  end

  wire amo_busy = mem_is_amo && mem_has_op && !mem_local_trap &&   // only AMO waits on the verdict
                  !((amo_state_q == AMO_WR_REQ) && dmem_gnt_i) &&
                  !((amo_state_q == AMO_RD_RSP) && dmem_rvalid_i && (dmem_err_i || dmem_timeout_i));
  wire normal_gnt_stall = normal_bus_op && !dmem_gnt_i;
  assign mem_stall = wb_waiting_rsp || amo_busy || normal_gnt_stall;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      amo_state_q <= AMO_IDLE;
      amo_old_q   <= 32'd0;
    end else if (wb_redirect) begin
      amo_state_q <= AMO_IDLE;
    end else begin
      case (amo_state_q)
        AMO_IDLE: begin
          if (mem_is_amo && mem_has_op && !mem_kill && !wb_waiting_rsp && dmem_gnt_i) begin
            amo_state_q <= AMO_RD_RSP;
          end
        end
        AMO_RD_RSP: begin
          if (dmem_rvalid_i) begin
            if (dmem_err_i || dmem_timeout_i) begin
              amo_state_q <= AMO_IDLE;
            end else begin
              amo_old_q   <= dmem_rdata_i;
              amo_state_q <= AMO_WR_REQ;
            end
          end
        end
        AMO_WR_REQ: begin
          if (dmem_gnt_i) begin
            amo_state_q <= AMO_IDLE;
          end
        end
        default: amo_state_q <= AMO_IDLE;
      endcase
    end
  end

  // ===========================================================================
  // MEM/WB Pipeline Registers
  // ===========================================================================

  wire mem_amo_rd_fault = (amo_state_q == AMO_RD_RSP) && dmem_rvalid_i && (dmem_err_i || dmem_timeout_i);
  wire mem_any_trap     = ex_mem_trap_valid_q || mem_local_trap || mem_amo_rd_fault;
  wire mem_advancing    = !mem_stall && ex_mem_valid_q && !wb_redirect;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      mem_wb_valid_q        <= 1'b0;
      mem_wb_pc_q           <= 32'd0;
      mem_wb_instr_q        <= 32'd0;
      mem_wb_rd_q           <= 5'd0;
      mem_wb_gpr_we_q       <= 1'b0;
      mem_wb_fpr_we_q       <= 1'b0;
      mem_wb_alu_res_q      <= 32'd0;
      mem_wb_fpr_res_q      <= 32'd0;
      mem_wb_fpu_flags_q    <= 5'd0;
      mem_wb_mem_read_q     <= 1'b0;
      mem_wb_mem_write_q    <= 1'b0;
      mem_wb_mem_wait_q     <= 1'b0;
      mem_wb_mem_size_q     <= 2'd0;
      mem_wb_mem_signed_q   <= 1'b0;
      mem_wb_is_lr_q        <= 1'b0;
      mem_wb_is_sc_q        <= 1'b0;
      mem_wb_sc_ok_q        <= 1'b0;
      mem_wb_is_amo_q       <= 1'b0;
      mem_wb_mem_addr_q     <= 32'd0;
      mem_wb_store_val_q    <= 32'd0;
      mem_wb_amo_old_q      <= 32'd0;
      mem_wb_csr_we_q       <= 1'b0;
      mem_wb_csr_addr_q     <= 12'd0;
      mem_wb_csr_wdata_q    <= 32'd0;
      mem_wb_acc_we_q       <= 1'b0;
      mem_wb_acc_wdata_q    <= 64'd0;
      mem_wb_is_eret_q      <= 1'b0;
      mem_wb_is_wfi_q       <= 1'b0;
      mem_wb_is_fencei_q    <= 1'b0;
      mem_wb_is_mpuinv_q    <= 1'b0;
      mem_wb_is_halt_q      <= 1'b0;
      mem_wb_trap_valid_q   <= 1'b0;
      mem_wb_trap_dbg_q     <= 1'b0;
      mem_wb_trap_cause_q   <= 16'd0;
      mem_wb_trap_tval_q    <= 32'd0;
      mem_wb_mpu_reg_q      <= 4'd0;
      mem_wb_mpu_kind_q     <= 4'd0;
      mem_wb_is_mpu_fault_q <= 1'b0;
    end else if (wb_redirect) begin
      mem_wb_valid_q <= 1'b0;
    end else if (wb_waiting_rsp) begin
      // Hold WB steady until bus response returns
      mem_wb_valid_q <= mem_wb_valid_q;
    end else if (!mem_advancing) begin
      mem_wb_valid_q <= 1'b0;
    end else begin
      mem_wb_valid_q      <= 1'b1;
      mem_wb_pc_q         <= ex_mem_pc_q;
      mem_wb_instr_q      <= ex_mem_instr_q;
      mem_wb_rd_q         <= ex_mem_rd_q;
      mem_wb_gpr_we_q     <= ex_mem_gpr_we_q && !mem_any_trap;
      mem_wb_fpr_we_q     <= ex_mem_fpr_we_q && !mem_any_trap;
      mem_wb_alu_res_q    <= mem_is_sc ? (sc_will_succeed ? 32'd0 : 32'd1) : ex_mem_alu_res_q;
      mem_wb_fpr_res_q    <= ex_mem_fpr_res_q;
      mem_wb_fpu_flags_q  <= ex_mem_fpu_flags_q;
      mem_wb_mem_read_q   <= ex_mem_mem_read_q  && !mem_any_trap;
      mem_wb_mem_write_q  <= ex_mem_mem_write_q && !mem_any_trap;
      mem_wb_mem_wait_q   <= ((normal_bus_op && !mem_kill) || (mem_is_amo && !mem_amo_rd_fault)) && !mem_any_trap;
      mem_wb_mem_size_q   <= ex_mem_mem_size_q;
      mem_wb_mem_signed_q <= ex_mem_mem_signed_q;
      mem_wb_is_lr_q      <= mem_is_lr;
      mem_wb_is_sc_q      <= mem_is_sc;
      mem_wb_sc_ok_q      <= mem_is_sc && sc_will_succeed;
      mem_wb_is_amo_q     <= mem_is_amo;
      mem_wb_mem_addr_q   <= mem_eff_addr;
      mem_wb_store_val_q  <= mem_is_amo ? amo_new_val : ex_mem_store_data_q;
      mem_wb_amo_old_q    <= amo_old_q;
      mem_wb_csr_we_q     <= ex_mem_csr_we_q && !mem_any_trap;
      mem_wb_csr_addr_q   <= ex_mem_csr_addr_q;
      mem_wb_csr_wdata_q  <= ex_mem_csr_wdata_q;
      mem_wb_acc_we_q     <= ex_mem_acc_we_q && !mem_any_trap;
      mem_wb_acc_wdata_q  <= ex_mem_acc_wdata_q;
      mem_wb_is_eret_q    <= ex_mem_is_eret_q;
      mem_wb_is_wfi_q     <= ex_mem_is_wfi_q;
      mem_wb_is_fencei_q  <= ex_mem_is_fencei_q;
      mem_wb_is_mpuinv_q  <= ex_mem_is_mpuinv_q;
      mem_wb_is_halt_q    <= ex_mem_is_halt_q;

      if (ex_mem_trap_valid_q) begin
        mem_wb_trap_valid_q   <= 1'b1;
        mem_wb_trap_dbg_q     <= ex_mem_trap_dbg_q;
        mem_wb_trap_cause_q   <= ex_mem_trap_cause_q;
        mem_wb_trap_tval_q    <= ex_mem_trap_tval_q;
        mem_wb_mpu_reg_q      <= ex_mem_mpu_reg_q;
        mem_wb_mpu_kind_q     <= 4'd3; // IF execute MPU fault if EXC_MPU_FAULT
        mem_wb_is_mpu_fault_q <= (ex_mem_trap_cause_q == EXC_MPU_FAULT);
      end else if (mem_misalign) begin
        mem_wb_trap_valid_q   <= 1'b1;
        mem_wb_trap_dbg_q     <= 1'b0;
        mem_wb_trap_cause_q   <= ex_mem_mem_read_q && !mem_is_sc ? EXC_LOAD_MISALIGN : EXC_STORE_MISALIGN;
        mem_wb_trap_tval_q    <= mem_eff_addr;
        mem_wb_mpu_reg_q      <= 4'd0;
        mem_wb_mpu_kind_q     <= 4'd0;
        mem_wb_is_mpu_fault_q <= 1'b0;
      end else if (mem_mpu_fault) begin
        mem_wb_trap_valid_q   <= 1'b1;
        mem_wb_trap_dbg_q     <= 1'b0;
        mem_wb_trap_cause_q   <= EXC_MPU_FAULT;
        mem_wb_trap_tval_q    <= mem_eff_addr;
        mem_wb_mpu_reg_q      <= mem_mpu_region;
        mem_wb_mpu_kind_q     <= mem_mpu_kind;
        mem_wb_is_mpu_fault_q <= 1'b1;
      end else if (mem_trig_hit) begin
        mem_wb_trap_valid_q   <= 1'b1;
        mem_wb_trap_dbg_q     <= mem_trig_dbg;
        mem_wb_trap_cause_q   <= EXC_BREAKPOINT;
        mem_wb_trap_tval_q    <= mem_eff_addr;
        mem_wb_mpu_reg_q      <= 4'd0;
        mem_wb_mpu_kind_q     <= 4'd0;
        mem_wb_is_mpu_fault_q <= 1'b0;
      end else if (mem_amo_rd_fault) begin
        mem_wb_trap_valid_q   <= 1'b1;
        mem_wb_trap_dbg_q     <= 1'b0;
        mem_wb_trap_cause_q   <= dmem_timeout_i ? EXC_BUS_TIMEOUT : EXC_LOAD_FAULT;
        mem_wb_trap_tval_q    <= mem_eff_addr;
        mem_wb_mpu_reg_q      <= 4'd0;
        mem_wb_mpu_kind_q     <= 4'd0;
        mem_wb_is_mpu_fault_q <= 1'b0;
      end else begin
        mem_wb_trap_valid_q   <= 1'b0;
        mem_wb_trap_dbg_q     <= 1'b0;
        mem_wb_trap_cause_q   <= 16'd0;
        mem_wb_trap_tval_q    <= 32'd0;
        mem_wb_mpu_reg_q      <= 4'd0;
        mem_wb_mpu_kind_q     <= 4'd0;
        mem_wb_is_mpu_fault_q <= 1'b0;
      end
    end
  end

  // ===========================================================================
  // Stage WB: Load Alignment, Commit, Precise Traps, AUTO_SP_SWAP & Interrupts
  // ===========================================================================
  assign wb_waiting_rsp = mem_wb_valid_q && !mem_wb_trap_valid_q && mem_wb_mem_wait_q && !dmem_rvalid_i;

  wire wb_bus_err = mem_wb_valid_q && !mem_wb_trap_valid_q && mem_wb_mem_wait_q && dmem_rvalid_i &&
                    (dmem_err_i || dmem_timeout_i);

  // Extract sub-word load data from little-endian 32-bit bus word
  logic [31:0] wb_load_extracted;
  logic [7:0]  wb_byte;
  logic [15:0] wb_half;
  always_comb begin
    case (mem_wb_mem_addr_q[1:0])
      2'b00:   wb_byte = dmem_rdata_i[7:0];
      2'b01:   wb_byte = dmem_rdata_i[15:8];
      2'b10:   wb_byte = dmem_rdata_i[23:16];
      default: wb_byte = dmem_rdata_i[31:24];
    endcase
    wb_half = mem_wb_mem_addr_q[1] ? dmem_rdata_i[31:16] : dmem_rdata_i[15:0];

    case (mem_wb_mem_size_q)
      2'b00:   wb_load_extracted = mem_wb_mem_signed_q ? {{24{wb_byte[7]}}, wb_byte} : {24'd0, wb_byte};
      2'b01:   wb_load_extracted = mem_wb_mem_signed_q ? {{16{wb_half[15]}}, wb_half} : {16'd0, wb_half};
      default: wb_load_extracted = dmem_rdata_i;
    endcase
  end

  wire [31:0] wb_gpr_wdata_calc = mem_wb_is_amo_q ? mem_wb_amo_old_q :
                                  (mem_wb_mem_read_q && !mem_wb_is_sc_q) ? wb_load_extracted :
                                  mem_wb_alu_res_q;

  assign mem_wb_fwd_val = wb_gpr_wdata_calc;

  wire wb_retire_ready = mem_wb_valid_q && !wb_waiting_rsp;
  wire wb_raw_trap     = wb_retire_ready && (mem_wb_trap_valid_q || wb_bus_err);
  wire wb_sync_trap    = wb_raw_trap && !(mem_wb_trap_valid_q && mem_wb_trap_dbg_q) && !dbg_halted_q;
  wire wb_dbg_entry    = wb_retire_ready && mem_wb_trap_valid_q && mem_wb_trap_dbg_q && !dbg_halted_q;
  wire wb_normal_ret   = wb_retire_ready && !mem_wb_trap_valid_q && !wb_bus_err;

  assign icache_flush_o  = wb_normal_ret && mem_wb_is_fencei_q;
  assign dbg_exec_done_o = dbg_halted_q && wb_retire_ready;
  assign dbg_exec_err_o  = wb_raw_trap;

  // Interrupts and debugger requests are taken when nothing is executing (C-07)
  wire back_end_empty = !id_ex_valid_q && !ex_mem_valid_q && !mem_wb_valid_q;
  wire irq_eligible   = clic_irq_req && !step_mode;     // single-stepping does not enter handlers
  assign irq_hold     = (irq_eligible || dbg_halt_req_i) && !dbg_halted_q;

  // Single step is complete once the one fetched instruction has left the pipeline
  wire step_done      = step_mode && step_inflight_q && !dbg_halted_q && back_end_empty &&
                        !if_outstanding_q && (fb_cnt_q == 2'd0) && !if_ltrap_valid_q;
  wire dbg_halt_fire  = !dbg_halted_q && ((dbg_halt_req_i && back_end_empty) || step_done);
  wire dbg_resume_fire = dbg_halted_q && dbg_resume_req_i;
  wire wb_irq_fire    = irq_eligible && !halted_q && !dbg_halted_q && !dbg_halt_fire && back_end_empty;

  wire _unused_core_signals = (|snoop_wr_addr_i[1:0]) | (|time_val) | dec_valid |
                              dec_is_jump | (|dec_exec_unit) | (|fpu_fs1_data);

  // CSR write port to submodules
  assign wb_csr_we    = wb_normal_ret && mem_wb_csr_we_q;
  assign wb_csr_addr  = mem_wb_csr_addr_q;
  assign wb_csr_wdata = mem_wb_csr_wdata_q;

  assign wb_mpu_fault_commit   = wb_sync_trap && mem_wb_is_mpu_fault_q;
  assign wb_mpu_fault_kind_w   = mem_wb_mpu_kind_q;
  assign wb_mpu_fault_region_w = mem_wb_mpu_reg_q;

  // Trap vector computation
  wire [31:0] vt_base_aligned = {vtbase_q[31:2], 2'b00};
  wire        vt_mode_vect    = (vtbase_q[1:0] == 2'b01);
  wire [31:0] irq_vector_pc   = vt_mode_vect ? (vt_base_aligned + ({25'd0, 7'd16 + {2'd0, clic_irq_id}} << 2))
                                             : vt_base_aligned;

  // Register file write port (Normal WB write vs AUTO_SP_SWAP)
  wire trap_sp_swap = (wb_sync_trap || wb_irq_fire) && !cur_priv && psw_auto_sp;
  wire eret_sp_swap = wb_normal_ret && mem_wb_is_eret_q && (epsw_q[PSW_BIT_PRIV] == 1'b0) && psw_auto_sp;

  always_comb begin
    rf_we    = 1'b0;
    rf_waddr = mem_wb_rd_q;
    rf_wdata = wb_gpr_wdata_calc;

    if (trap_sp_swap) begin
      rf_we    = 1'b1;
      rf_waddr = 5'd2;
      rf_wdata = ksp_q;
    end else if (eret_sp_swap) begin
      rf_we    = 1'b1;
      rf_waddr = 5'd2;
      rf_wdata = usp_q;
    end else if (wb_normal_ret && mem_wb_gpr_we_q) begin
      rf_we    = 1'b1;
      rf_waddr = mem_wb_rd_q;
      rf_wdata = wb_gpr_wdata_calc;
    end
  end

  assign wb_fpr_we_final = wb_normal_ret && mem_wb_fpr_we_q;
  assign wb_fpr_waddr    = mem_wb_rd_q;
  assign wb_fpr_wdata    = mem_wb_mem_read_q ? wb_load_extracted : mem_wb_fpr_res_q;

  // Serializing WB redirects (Trap, IRQ, ERET, WFI, CSR write, FENCE.I, MPU.INV)
  wire wb_serialize = wb_normal_ret && (mem_wb_is_eret_q || mem_wb_is_wfi_q || mem_wb_csr_we_q ||
                                        mem_wb_is_fencei_q || mem_wb_is_mpuinv_q || mem_wb_is_halt_q);

  assign wb_redirect = wb_sync_trap || wb_irq_fire || wb_serialize || wb_dbg_entry || dbg_halt_fire || dbg_resume_fire;

  always_comb begin
    if (wb_sync_trap) begin
      wb_redirect_pc = vt_base_aligned;
    end else if (wb_irq_fire) begin
      wb_redirect_pc = irq_vector_pc;
    end else if (dbg_halted_q) begin
      wb_redirect_pc = dpc_q;                       // resume where the debugger wants
    end else if (wb_normal_ret && mem_wb_is_eret_q) begin
      wb_redirect_pc = epc_q;
    end else begin
      wb_redirect_pc = mem_wb_pc_q + 32'd4;
    end
  end

  // ---- Architectural State & CSR Sequential Updates ----
  wire [15:0] sync_trap_cause_eff = wb_bus_err ?
    (dmem_timeout_i ? EXC_BUS_TIMEOUT : (mem_wb_mem_write_q ? EXC_STORE_FAULT : EXC_LOAD_FAULT)) :
    mem_wb_trap_cause_q;
  wire [31:0] sync_trap_tval_eff = wb_bus_err ? mem_wb_mem_addr_q : mem_wb_trap_tval_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      psw_q         <= 32'h0000_0011 | (ENABLE_FPU ? 32'h0000_0004 : 32'h0000_0000);
      epsw_q        <= 32'd0;
      epc_q         <= 32'd0;
      ecause_q      <= 32'd0;
      etval_q       <= 32'd0;
      vtbase_q      <= 32'd0;
      ksp_q         <= 32'd0;
      usp_q         <= 32'd0;
      kscratch_q[0] <= 32'd0;
      kscratch_q[1] <= 32'd0;
      kscratch_q[2] <= 32'd0;
      kscratch_q[3] <= 32'd0;
      cycle_q       <= 64'd0;
      instret_q     <= 64'd0;
      acc_q         <= 64'd0;
      fcsr_q        <= 8'd0;
      dcsr_q        <= 32'd0;
      dpc_q         <= 32'd0;
      dscratch_q    <= 32'd0;
      res_valid_q   <= 1'b0;
      res_addr_q    <= 30'd0;
      halted_q      <= 1'b0;
      wfi_sleep_q   <= 1'b0;
      dbg_halted_q  <= 1'b0;
      exit_code_q   <= 32'd0;
      a0_shadow_q   <= 32'd0;
      step_inflight_q <= 1'b0;
    end else begin
      if (!dbg_halted_q && !halted_q) begin
        cycle_q <= cycle_q + 64'd1;
      end
      if (rf_we && (rf_waddr == 5'd10)) begin
        a0_shadow_q <= rf_wdata;
      end

      // External DMA write snoop invalidates matching reservation
      if (snoop_wr_valid_i && res_valid_q && (snoop_wr_addr_i[31:2] == res_addr_q)) begin
        res_valid_q <= 1'b0;
      end

      // Debug mode entry and exit. DPC is the instruction to execute next on resume.
      if (dbg_resume_fire) begin
        dbg_halted_q    <= 1'b0;
        step_inflight_q <= 1'b0;
      end else if (dbg_halt_fire) begin
        dbg_halted_q <= 1'b1;
        wfi_sleep_q  <= 1'b0;                       // WFI may complete early (C-01)
        dpc_q        <= oldest_pc;
        dcsr_q[8:6]  <= dbg_halt_req_i ? 3'd3 : 3'd4;
        // The LR/SC reservation survives: a debugger must not change what the program does
        // (C-17 clears it on traps and ERET only). An injected store to the word still clears it.
      end
      if (step_mode && !dbg_halted_q && (imem_accepted || if_ltrap_take)) step_inflight_q <= 1'b1;
      if (dbg_data_we_i && dbg_halted_q) dscratch_q <= dbg_data_i;

      // Wake from WFI on enabled IRQ
      if (wfi_sleep_q && clic_wfi_wake) begin
        wfi_sleep_q <= 1'b0;
      end

      if (wb_dbg_entry) begin
        dbg_halted_q <= 1'b1;
        dpc_q        <= mem_wb_pc_q;
        dcsr_q[8:6]  <= mem_wb_instr_q[31:26] == OP_BREAK ? 3'd1 : 3'd2;
      end else if (wb_sync_trap) begin
        epsw_q   <= psw_q;
        epc_q    <= mem_wb_pc_q;
        ecause_q <= {16'd0, sync_trap_cause_eff};
        etval_q  <= sync_trap_tval_eff;
        if (trap_sp_swap) begin
          usp_q <= sp_shadow_val;
        end
        psw_q[PSW_BIT_PRIV] <= 1'b1;
        psw_q[PSW_BIT_IE]   <= 1'b0;
        res_valid_q         <= 1'b0;
      end else if (wb_normal_ret) begin
        if (!dbg_halted_q) instret_q <= instret_q + 64'd1;

        // Reservation tracking
        if (mem_wb_is_lr_q) begin
          res_valid_q <= 1'b1;
          res_addr_q  <= mem_wb_mem_addr_q[31:2];
        end else if (mem_wb_is_sc_q) begin
          res_valid_q <= 1'b0;
        end else if (mem_wb_mem_write_q && res_valid_q && (mem_wb_mem_addr_q[31:2] == res_addr_q)) begin
          res_valid_q <= 1'b0;
        end

        // Accumulator & FCSR updates
        if (mem_wb_acc_we_q) begin
          acc_q <= mem_wb_acc_wdata_q;
        end
        if (ENABLE_FPU && (mem_wb_fpu_flags_q != 5'd0)) begin
          fcsr_q[4:0] <= fcsr_q[4:0] | mem_wb_fpu_flags_q;
        end

        // System instructions & CSR writes
        if (mem_wb_is_halt_q) begin
          halted_q    <= 1'b1;
          exit_code_q <= a0_shadow_q;
        end else if (mem_wb_is_wfi_q) begin
          if (!clic_wfi_wake) wfi_sleep_q <= 1'b1;    // pc_q already holds PC+4
        end else if (mem_wb_is_eret_q) begin
          if (eret_sp_swap) begin
            ksp_q <= sp_shadow_val;
          end
          psw_q       <= epsw_q;
          res_valid_q <= 1'b0; // C-17
        end else if (mem_wb_csr_we_q) begin
          case (mem_wb_csr_addr_q)
            CSR_PSW:       psw_q         <= mem_wb_csr_wdata_q & MS32_PSW_WRITABLE;     // C-03
            CSR_EPSW:      epsw_q        <= mem_wb_csr_wdata_q & MS32_PSW_WRITABLE;     // C-03
            CSR_EPC:       epc_q         <= mem_wb_csr_wdata_q;
            CSR_ECAUSE:    ecause_q      <= mem_wb_csr_wdata_q & MS32_ECAUSE_WRITABLE;  // C-03
            CSR_ETVAL:     etval_q       <= mem_wb_csr_wdata_q;
            // VTBASE.MODE is WARL: reserved modes 2/3 leave MODE unchanged (C-03)
            CSR_VTBASE:    vtbase_q      <= {mem_wb_csr_wdata_q[31:2],
                                             mem_wb_csr_wdata_q[1] ? vtbase_q[1:0] : mem_wb_csr_wdata_q[1:0]};
            CSR_KSP:       ksp_q         <= mem_wb_csr_wdata_q;
            CSR_USP:       usp_q         <= mem_wb_csr_wdata_q;
            CSR_KSCRATCH0: kscratch_q[0] <= mem_wb_csr_wdata_q;
            CSR_KSCRATCH1: kscratch_q[1] <= mem_wb_csr_wdata_q;
            CSR_KSCRATCH2: kscratch_q[2] <= mem_wb_csr_wdata_q;
            CSR_KSCRATCH3: kscratch_q[3] <= mem_wb_csr_wdata_q;
            CSR_ACC_LO:    acc_q[31:0]   <= mem_wb_csr_wdata_q;
            CSR_ACC_HI:    acc_q[63:32]  <= mem_wb_csr_wdata_q;
            CSR_FCSR:      fcsr_q        <= mem_wb_csr_wdata_q[7:0];
            CSR_DCSR: begin
              dcsr_q <= {mem_wb_csr_wdata_q[31:9], dcsr_q[8:6], mem_wb_csr_wdata_q[5:0]}; // CAUSE is read-only
              // Software setting STEP halts right after this instruction (golden-model behaviour)
              if (mem_wb_csr_wdata_q[2] && !dbg_halted_q) step_inflight_q <= 1'b1;
            end
            CSR_DPC:       dpc_q         <= mem_wb_csr_wdata_q;
            CSR_DSCRATCH:  dscratch_q    <= mem_wb_csr_wdata_q;
            default: ;
          endcase
        end

      end

      // Interrupt preemption on drained pipeline / WFI wakeup
      if (wb_irq_fire) begin
        epsw_q   <= psw_q;
        epc_q    <= oldest_pc;
        ecause_q <= {1'b1, 26'd0, clic_irq_id};
        etval_q  <= {27'd0, clic_irq_id};
        if (trap_sp_swap) begin
          usp_q <= sp_shadow_val;
        end
        psw_q[PSW_BIT_PRIV] <= 1'b1;
        psw_q[PSW_BIT_IE]   <= 1'b0;
        res_valid_q         <= 1'b0;
        wfi_sleep_q         <= 1'b0;
      end
    end
  end

  // ===========================================================================
  // Cosim Trace Outputs (WB Retirement)
  // ===========================================================================
  logic [31:0] wb_load_raw_unsigned;
  always_comb begin
    case (mem_wb_mem_size_q)
      2'b00:   wb_load_raw_unsigned = {24'd0, wb_byte};
      2'b01:   wb_load_raw_unsigned = {16'd0, wb_half};
      default: wb_load_raw_unsigned = dmem_rdata_i;
    endcase

    wb_commit_valid_o = wb_normal_ret && !dbg_halted_q;
    wb_trap_valid_o   = wb_sync_trap || wb_irq_fire;
    wb_pc_o           = wb_irq_fire ? oldest_pc : mem_wb_pc_q;
    wb_instr_o        = wb_irq_fire ? 32'd0 : mem_wb_instr_q;
    wb_priv_o         = wb_irq_fire ? 1'b1 : cur_priv;
    wb_rd_addr_o      = (wb_normal_ret && mem_wb_gpr_we_q) ? mem_wb_rd_q : 5'd0;
    wb_rd_wdata_o     = (wb_normal_ret && mem_wb_gpr_we_q && (mem_wb_rd_q != 5'd0)) ? wb_gpr_wdata_calc : 32'd0;
    wb_mem_valid_o    = wb_normal_ret && ((mem_wb_mem_read_q && !mem_wb_is_sc_q) ||
                                         (mem_wb_mem_write_q && (!mem_wb_is_sc_q || mem_wb_sc_ok_q)));
    wb_mem_we_o       = mem_wb_mem_write_q && (!mem_wb_is_sc_q || mem_wb_sc_ok_q);
    wb_mem_size_o     = mem_wb_mem_size_q;
    wb_mem_addr_o     = mem_wb_mem_addr_q;
    wb_mem_val_o      = (mem_wb_mem_write_q && (!mem_wb_is_sc_q || mem_wb_sc_ok_q))
                        ? mem_wb_store_val_q : wb_load_raw_unsigned;
    wb_trap_cause_o   = wb_irq_fire ? {1'b1, 26'd0, clic_irq_id} : {16'd0, sync_trap_cause_eff};
    wb_trap_tval_o    = wb_irq_fire ? {27'd0, clic_irq_id} : sync_trap_tval_eff;
  end

  // Formal Decoder Contract SVA Inclusion
`ifdef FORMAL
  wire [31:0] instr_i     = id_instr;
  wire        valid_o     = dec_valid;
  wire        illegal_o   = dec_illegal;
  wire [4:0]  rd_o        = dec_rd;
  wire        gpr_we_o    = dec_gpr_we;
  wire        fpr_we_o    = dec_fpr_we;
  wire        mem_read_o  = dec_mem_read;
  wire        mem_write_o = dec_mem_write;
  wire        is_atomic_o = dec_is_atomic;
  `include "ms32_decoder_sva.svh"
`endif

endmodule

`endif // MS32_CORE_SV
