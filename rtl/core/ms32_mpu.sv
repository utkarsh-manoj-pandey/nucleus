// =============================================================================
// Nucleus 32-bit CPU SoC - 8-Region Hardware MPU (256 B Granularity + LOCK)
// Lowest-index region priority (Region 0 overrides 1..7)
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef MS32_MPU_SV
`define MS32_MPU_SV

module ms32_mpu (
  input  logic        clk_i,
  input  logic        rst_ni,

  // Global privilege & PSW control
  input  logic        priv_i,          // 1=Kernel, 0=User
  input  logic        psw_mpu_en_i,    // PSW.MPU_EN (User enforcement)
  input  logic        psw_kmpu_en_i,   // PSW.KMPU_EN (Kernel enforcement)

  // CSR access port (0x080, 0x081..0x088, 0x091..0x098)
  input  logic        csr_we_i,
  input  logic [11:0] csr_addr_i,   // WB-stage write address
  input  logic [31:0] csr_wdata_i,
  input  logic [11:0] csr_raddr_i,  // EX-stage read address
  output logic [31:0] csr_rdata_o,
  output logic        csr_hit_o,

  // Fault commit from WB (updates MPU_CFG[11:4] non-speculatively)
  input  logic        wb_mpu_fault_commit_i,
  input  logic [3:0]  wb_mpu_fault_kind_i,
  input  logic [3:0]  wb_mpu_fault_region_i,

  // Port 0: Instruction Fetch check (IF stage, access_kind = 3 = X)
  input  logic [31:0] if_addr_i,
  input  logic        if_inval_i,         // drop the fetch-page cache (any WB redirect)
  output logic        if_ready_o,         // fetch permission for if_addr_i is known
  output logic        if_fault_o,         // valid when if_ready_o
  output logic [3:0]  if_fault_region_o,

  // Port 1: Data Load/Store check (MEM stage)
  input  logic [31:0] mem_addr_i,
  input  logic        mem_read_i,
  input  logic        mem_write_i,
  output logic        mem_fault_o,
  output logic [3:0]  mem_fault_kind_o,
  output logic [3:0]  mem_fault_region_o
);
  import ms32_isa_pkg::*;

  logic [31:0] mpu_cfg_q;
  logic [31:0] mpu_base_q  [0:7];
  logic [31:0] mpu_limit_q [0:7];

  wire mpu_active = priv_i ? psw_kmpu_en_i : psw_mpu_en_i;
  wire bg_kern_rwx = mpu_cfg_q[16];

  // ---- CSR Registers & Irreversible LOCK Bit ----
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      mpu_cfg_q <= 32'h0000_0008; // [3:0] = 8 regions implemented
      for (int i = 0; i < 8; i++) begin
        mpu_base_q[i]  <= 32'h0000_0000;
        mpu_limit_q[i] <= 32'h0000_0000;
      end
    end else begin
      if (csr_we_i) begin
        case (csr_addr_i)
          CSR_MPU_CFG:    mpu_cfg_q <= (csr_wdata_i & MS32_MPU_CFG_WRITABLE) | 32'h0000_0008;
          CSR_MPU_BASE0:  if (!mpu_base_q[0][MPU_ATTR_LOCK]) mpu_base_q[0]  <= csr_wdata_i & MS32_MPU_BASE_WRITABLE;
          CSR_MPU_BASE1:  if (!mpu_base_q[1][MPU_ATTR_LOCK]) mpu_base_q[1]  <= csr_wdata_i & MS32_MPU_BASE_WRITABLE;
          CSR_MPU_BASE2:  if (!mpu_base_q[2][MPU_ATTR_LOCK]) mpu_base_q[2]  <= csr_wdata_i & MS32_MPU_BASE_WRITABLE;
          CSR_MPU_BASE3:  if (!mpu_base_q[3][MPU_ATTR_LOCK]) mpu_base_q[3]  <= csr_wdata_i & MS32_MPU_BASE_WRITABLE;
          CSR_MPU_BASE4:  if (!mpu_base_q[4][MPU_ATTR_LOCK]) mpu_base_q[4]  <= csr_wdata_i & MS32_MPU_BASE_WRITABLE;
          CSR_MPU_BASE5:  if (!mpu_base_q[5][MPU_ATTR_LOCK]) mpu_base_q[5]  <= csr_wdata_i & MS32_MPU_BASE_WRITABLE;
          CSR_MPU_BASE6:  if (!mpu_base_q[6][MPU_ATTR_LOCK]) mpu_base_q[6]  <= csr_wdata_i & MS32_MPU_BASE_WRITABLE;
          CSR_MPU_BASE7:  if (!mpu_base_q[7][MPU_ATTR_LOCK]) mpu_base_q[7]  <= csr_wdata_i & MS32_MPU_BASE_WRITABLE;
          CSR_MPU_LIMIT0: if (!mpu_base_q[0][MPU_ATTR_LOCK]) mpu_limit_q[0] <= csr_wdata_i & MS32_MPU_LIMIT_WRITABLE;
          CSR_MPU_LIMIT1: if (!mpu_base_q[1][MPU_ATTR_LOCK]) mpu_limit_q[1] <= csr_wdata_i & MS32_MPU_LIMIT_WRITABLE;
          CSR_MPU_LIMIT2: if (!mpu_base_q[2][MPU_ATTR_LOCK]) mpu_limit_q[2] <= csr_wdata_i & MS32_MPU_LIMIT_WRITABLE;
          CSR_MPU_LIMIT3: if (!mpu_base_q[3][MPU_ATTR_LOCK]) mpu_limit_q[3] <= csr_wdata_i & MS32_MPU_LIMIT_WRITABLE;
          CSR_MPU_LIMIT4: if (!mpu_base_q[4][MPU_ATTR_LOCK]) mpu_limit_q[4] <= csr_wdata_i & MS32_MPU_LIMIT_WRITABLE;
          CSR_MPU_LIMIT5: if (!mpu_base_q[5][MPU_ATTR_LOCK]) mpu_limit_q[5] <= csr_wdata_i & MS32_MPU_LIMIT_WRITABLE;
          CSR_MPU_LIMIT6: if (!mpu_base_q[6][MPU_ATTR_LOCK]) mpu_limit_q[6] <= csr_wdata_i & MS32_MPU_LIMIT_WRITABLE;
          CSR_MPU_LIMIT7: if (!mpu_base_q[7][MPU_ATTR_LOCK]) mpu_limit_q[7] <= csr_wdata_i & MS32_MPU_LIMIT_WRITABLE;
          default: ;
        endcase
      end

      // Non-speculative fault logging at WB trap retirement
      if (wb_mpu_fault_commit_i) begin
        mpu_cfg_q[7:4]  <= wb_mpu_fault_kind_i;
        mpu_cfg_q[11:8] <= wb_mpu_fault_region_i;
      end
    end
  end

  always_comb begin
    csr_hit_o   = 1'b1;
    csr_rdata_o = 32'h0000_0000;
    case (csr_raddr_i)
      CSR_MPU_CFG:    csr_rdata_o = mpu_cfg_q;
      CSR_MPU_BASE0:  csr_rdata_o = mpu_base_q[0];
      CSR_MPU_BASE1:  csr_rdata_o = mpu_base_q[1];
      CSR_MPU_BASE2:  csr_rdata_o = mpu_base_q[2];
      CSR_MPU_BASE3:  csr_rdata_o = mpu_base_q[3];
      CSR_MPU_BASE4:  csr_rdata_o = mpu_base_q[4];
      CSR_MPU_BASE5:  csr_rdata_o = mpu_base_q[5];
      CSR_MPU_BASE6:  csr_rdata_o = mpu_base_q[6];
      CSR_MPU_BASE7:  csr_rdata_o = mpu_base_q[7];
      CSR_MPU_LIMIT0: csr_rdata_o = mpu_limit_q[0];
      CSR_MPU_LIMIT1: csr_rdata_o = mpu_limit_q[1];
      CSR_MPU_LIMIT2: csr_rdata_o = mpu_limit_q[2];
      CSR_MPU_LIMIT3: csr_rdata_o = mpu_limit_q[3];
      CSR_MPU_LIMIT4: csr_rdata_o = mpu_limit_q[4];
      CSR_MPU_LIMIT5: csr_rdata_o = mpu_limit_q[5];
      CSR_MPU_LIMIT6: csr_rdata_o = mpu_limit_q[6];
      CSR_MPU_LIMIT7: csr_rdata_o = mpu_limit_q[7];
      default:        csr_hit_o   = 1'b0;
    endcase
  end

  // ---- Combinational Region Matcher Function ----
  // Evaluates 8 parallel 24-bit comparators, lowest index wins
  function automatic void fn_eval_mpu(
    input  logic [23:0] page,
    input  logic        req_r,
    input  logic        req_w,
    input  logic        req_x,
    output logic        fault_out,
    output logic [3:0]  fault_kind_out,
    output logic [3:0]  fault_region_out
  );
    logic        matched;
    logic [2:0]  match_idx;
    logic [31:0] match_base;
    logic        r_ok, w_ok, x_ok;
    int          ri;
    begin
      fault_out        = 1'b0;
      fault_kind_out   = 4'd0;
      fault_region_out = 4'd0;

      if (mpu_active && (req_r || req_w || req_x)) begin
        matched    = 1'b0;
        match_idx  = 3'd0;
        match_base = 32'd0;

        for (ri = 7; ri >= 0; ri--) begin
          if (mpu_base_q[ri][MPU_ATTR_EN] &&
              (page >= mpu_base_q[ri][31:8]) &&
              (page <= mpu_limit_q[ri][31:8])) begin
            matched    = 1'b1;
            match_idx  = ri[2:0];
            match_base = mpu_base_q[ri];
          end
        end

        if (!matched) begin
          if (!(priv_i && bg_kern_rwx)) begin
            fault_out        = 1'b1;
            fault_region_out = 4'hF;
            fault_kind_out   = req_x ? 4'd3 : (req_r ? 4'd1 : 4'd2);
          end
        end else begin
          r_ok = (priv_i || match_base[MPU_ATTR_USER]) && match_base[MPU_ATTR_R];
          w_ok = (priv_i || match_base[MPU_ATTR_USER]) && match_base[MPU_ATTR_W];
          x_ok = (priv_i || match_base[MPU_ATTR_USER]) && match_base[MPU_ATTR_X];

          // Match Golden ISS trap priority: X -> R -> W (AMO checks R before W)
          if (req_x && !x_ok) begin
            fault_out        = 1'b1;
            fault_kind_out   = 4'd3;
            fault_region_out = {1'b0, match_idx};
          end else if (req_r && !r_ok) begin
            fault_out        = 1'b1;
            fault_kind_out   = 4'd1;
            fault_region_out = {1'b0, match_idx};
          end else if (req_w && !w_ok) begin
            fault_out        = 1'b1;
            fault_kind_out   = 4'd2;
            fault_region_out = {1'b0, match_idx};
          end
        end
      end
    end
  endfunction

  // ---------------------------------------------------------------------------
  // One shared region evaluator. Data accesses (MEM) use it whenever they need it;
  // otherwise it checks the instruction-fetch page and the result is cached, so
  // sequential fetches within a 256-byte page cost nothing. The cache is dropped on
  // every WB redirect (trap, ERET, CSR write, mpu.inv, fence.i), which covers every
  // way the MPU registers, PSW.PRIV, MPU_EN or KMPU_EN can change.
  // This halves the comparator logic (8 regions x 2 x 24-bit) of a two-port MPU.
  // ---------------------------------------------------------------------------
  wire _unused_addr_lo = (|if_addr_i[7:0]) | (|mem_addr_i[7:0]);

  wire        mem_req  = mem_read_i || mem_write_i;
  wire [23:0] ev_page  = mem_req ? mem_addr_i[31:8] : if_addr_i[31:8];
  logic       ev_fault;
  logic [3:0] ev_kind, ev_region;

  always_comb begin
    fn_eval_mpu(ev_page, mem_read_i, mem_write_i, !mem_req, ev_fault, ev_kind, ev_region);
  end

  assign mem_fault_o        = mem_req && ev_fault;
  assign mem_fault_kind_o   = ev_kind;
  assign mem_fault_region_o = ev_region;

  logic        if_valid_q, if_fault_q;
  logic [23:0] if_page_q;
  logic [3:0]  if_region_q;
  wire         if_hit = if_valid_q && (if_page_q == if_addr_i[31:8]);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      if_valid_q  <= 1'b0;
      if_fault_q  <= 1'b0;
      if_page_q   <= 24'd0;
      if_region_q <= 4'd0;
    end else if (if_inval_i) begin
      if_valid_q <= 1'b0;
    end else if (mpu_active && !mem_req && !if_hit) begin
      if_valid_q  <= 1'b1;
      if_page_q   <= if_addr_i[31:8];
      if_fault_q  <= ev_fault;
      if_region_q <= ev_region;
    end
  end

  // With the MPU off for the current privilege, fetch is always permitted at once.
  assign if_ready_o        = !mpu_active || if_hit;
  assign if_fault_o        = mpu_active && if_hit && if_fault_q;
  assign if_fault_region_o = if_region_q;

endmodule

`endif // MS32_MPU_SV
