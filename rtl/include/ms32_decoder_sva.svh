// =============================================================================
// Auto-generated Formal Decoder SVA Invariants - Manuscript ISA v1.0.0
// License: Apache-2.0
// =============================================================================
`ifdef FORMAL
  // 1. Both zeroed RAM (0x00000000) and erased Flash (0xFFFFFFFF) must trap illegal
  assert property (instr_i == 32'h0000_0000 |-> (illegal_o && !valid_o));
  assert property (instr_i == 32'hFFFF_FFFF |-> (illegal_o && !valid_o));

  // 2. Hardwired r0 write suppression
  assert property ((rd_o == 5'd0) |-> !gpr_we_o);

  // 3. Single-write-port invariant: never assert gpr_we_o and fpr_we_o simultaneously
  assert property (!(gpr_we_o && fpr_we_o));

  // 4. Non-atomic memory ops never assert mem_read_o and mem_write_o simultaneously
  assert property ((!is_atomic_o) |-> !(mem_read_o && mem_write_o));

  // 5. Illegal instructions must suppress all architectural write enables
  assert property (illegal_o |-> (!gpr_we_o && !fpr_we_o && !mem_write_o));
`endif
