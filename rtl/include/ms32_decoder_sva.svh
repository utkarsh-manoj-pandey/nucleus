// =============================================================================
// Auto-generated Formal Decoder SVA Invariants - Manuscript ISA v1.0.1
// License: Apache-2.0
// =============================================================================
`ifdef FORMAL
  // Combinational decoder invariants, written as immediate assertions so every
  // open-source and commercial formal/simulation frontend accepts them.
  always_comb begin
    // 1. Both zeroed RAM (0x00000000) and erased Flash (0xFFFFFFFF) must trap illegal
    if (instr_i == 32'h0000_0000) assert (illegal_o && !valid_o);
    if (instr_i == 32'hFFFF_FFFF) assert (illegal_o && !valid_o);
    // 2. Hardwired r0 write suppression
    if (rd_o == 5'd0) assert (!gpr_we_o);
    // 3. Single-write-port invariant: never gpr_we_o and fpr_we_o together
    assert (!(gpr_we_o && fpr_we_o));
    // 4. Non-atomic memory ops never read and write in the same instruction
    if (!is_atomic_o) assert (!(mem_read_o && mem_write_o));
    // 5. Illegal instructions suppress every architectural write enable
    if (illegal_o) assert (!gpr_we_o && !fpr_we_o && !mem_write_o);
  end
`endif
