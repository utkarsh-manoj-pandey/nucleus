// =============================================================================
// Nucleus 32-bit CPU SoC - SymbiYosys Formal Verification Harness (Decoder & MPU)
// Proves:
//   1. Manuscript Decoder Contract Invariants (via ms32_decoder_sva.svh)
//   2. Irreversible LOCK bit across ALL 8 MPU Regions (mpu_base_q[i], mpu_limit_q[i])
//   3. Lowest-Index Priority: Region 0 wins over conflicting Region 1 attributes
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

module ms32_formal_top (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic [31:0] instr_i,
  input  logic        fpu_enabled_i,
  input  logic        priv_i,
  input  logic        psw_mpu_en_i,
  input  logic        csr_we_i,
  input  logic [11:0] csr_addr_i,
  input  logic [31:0] csr_wdata_i,
  input  logic [31:0] mem_addr_i,
  input  logic        mem_read_i,
  input  logic        mem_write_i
);
  import ms32_isa_pkg::*;

  logic        valid_o, illegal_o;
  logic [4:0]  rd_o, rs1_o, rs2_o;
  logic [31:0] imm_o;
  logic        gpr_we_o, fpr_we_o, mem_read_o, mem_write_o, mem_signed_o;
  logic [1:0]  mem_size_o;
  logic        is_branch_o, is_jump_o, is_atomic_o, is_csr_o, is_priv_o, is_fpu_o;
  logic [3:0]  exec_unit_o;

  ms32_decoder_ref u_dec (
    .instr_i       (instr_i),
    .fpu_enabled_i (fpu_enabled_i),
    .valid_o       (valid_o),
    .illegal_o     (illegal_o),
    .rd_o          (rd_o),
    .rs1_o         (rs1_o),
    .rs2_o         (rs2_o),
    .imm_o         (imm_o),
    .gpr_we_o      (gpr_we_o),
    .fpr_we_o      (fpr_we_o),
    .mem_read_o    (mem_read_o),
    .mem_write_o   (mem_write_o),
    .mem_size_o    (mem_size_o),
    .mem_signed_o  (mem_signed_o),
    .is_branch_o   (is_branch_o),
    .is_jump_o     (is_jump_o),
    .is_atomic_o   (is_atomic_o),
    .is_csr_o      (is_csr_o),
    .is_priv_o     (is_priv_o),
    .is_fpu_o      (is_fpu_o),
    .exec_unit_o   (exec_unit_o)
  );

`ifdef FORMAL
  `include "ms32_decoder_sva.svh"
`endif

  logic [31:0] mpu_rdata;
  logic [31:0] unused_if_addr;
  logic        mpu_hit, if_fault, if_ready, mem_fault;
  logic [3:0]  if_reg, mem_kind, mem_reg;

  assign unused_if_addr = 32'd0;

  ms32_mpu u_mpu (
    .clk_i                 (clk_i),
    .rst_ni                (rst_ni),
    .priv_i                (priv_i),
    .psw_mpu_en_i          (psw_mpu_en_i),
    .psw_kmpu_en_i         (1'b0),
    .csr_we_i              (csr_we_i),
    .csr_addr_i            (csr_addr_i),
    .csr_wdata_i           (csr_wdata_i),
    .csr_raddr_i           (csr_addr_i),
    .csr_rdata_o           (mpu_rdata),
    .csr_hit_o             (mpu_hit),
    .wb_mpu_fault_commit_i (1'b0),
    .wb_mpu_fault_kind_i   (4'd0),
    .wb_mpu_fault_region_i (4'd0),
    .if_addr_i             (unused_if_addr),
    .if_inval_i            (1'b0),
    .if_ready_o            (if_ready),
    .if_fault_o            (if_fault),
    .if_fault_region_o     (if_reg),
    .mem_addr_i            (mem_addr_i),
    .mem_read_i            (mem_read_i),
    .mem_write_i           (mem_write_i),
    .mem_fault_o           (mem_fault),
    .mem_fault_kind_o      (mem_kind),
    .mem_fault_region_o    (mem_reg)
  );

`ifdef FORMAL
  logic past_valid_q = 1'b0;
  always_ff @(posedge clk_i) past_valid_q <= rst_ni;

  // Property 1: LOCK bit irreversibly protects BOTH BASE[i] & LIMIT[i] across all 8 regions
  always_ff @(posedge clk_i) begin
    if (past_valid_q && rst_ni && $past(rst_ni)) begin
      for (int r = 0; r < 8; r++) begin
        if ($past(u_mpu.mpu_base_q[r][MPU_ATTR_LOCK])) begin
          assert (u_mpu.mpu_base_q[r]  == $past(u_mpu.mpu_base_q[r]));
          assert (u_mpu.mpu_limit_q[r] == $past(u_mpu.mpu_limit_q[r]));
        end
      end
    end
  end

  // Property 2: Mutual exclusion between valid_o and illegal_o in MS32 decoder
  always_comb begin
    assert (valid_o ^ illegal_o);
  end

  // Property 3: When User Mode MPU is enabled and Region 0 matches [mem_addr_i],
  // Region 0 decides permission regardless of Region 1..7 overlap.
  wire r0_en    = u_mpu.mpu_base_q[0][MPU_ATTR_EN];
  wire r0_user  = u_mpu.mpu_base_q[0][MPU_ATTR_USER];
  wire r0_read  = u_mpu.mpu_base_q[0][MPU_ATTR_R];
  wire r0_write = u_mpu.mpu_base_q[0][MPU_ATTR_W];
  wire r0_hit   = r0_en &&
                  (mem_addr_i >= {u_mpu.mpu_base_q[0][31:8], 8'h00}) &&
                  (mem_addr_i <= {u_mpu.mpu_limit_q[0][31:8], 8'hFF});

  always_comb begin
    if (rst_ni && !priv_i && psw_mpu_en_i && r0_hit && (mem_read_i || mem_write_i)) begin
      if (r0_user && (!mem_read_i || r0_read) && (!mem_write_i || r0_write)) begin
        assert (!mem_fault);
      end
      if (!r0_user || (mem_read_i && !r0_read) || (mem_write_i && !r0_write)) begin
        assert (mem_fault && (mem_reg == 4'd0));
      end
    end
  end
`endif

endmodule
