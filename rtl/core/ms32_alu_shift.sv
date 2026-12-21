// =============================================================================
// Nucleus 32-bit CPU SoC - ALU, Shifter & Bit Manipulation (MS32 I + B)
//
// Area-shared datapath (about a third of the LUTs of a one-unit-per-op design):
//   * one 33-bit adder/subtractor  -> add/sub/addi, every signed/unsigned compare,
//                                     slt*/sge*/seq/sne, min/max/minu/maxu
//   * one 32-bit rotate-right unit -> sll/srl/sra(+i), rol/ror/rori, bext(i),
//                                     bfextu/bfexts (with explicit zero-fill masks)
//   * one one-hot decoder           -> bset/bclr/binv(+i)
//   * one leading-zero counter      -> clz, and ctz as clz(bitrev(x))
// Every operation is single-cycle and data-independent in latency (C-04).
// Semantics follow Manuscript spec/ms32_isa.json exactly; lockstep co-simulation
// against the golden ISS checks them bit-for-bit.
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef MS32_ALU_SHIFT_SV
`define MS32_ALU_SHIFT_SV

module ms32_alu_shift (
  input  logic [5:0]  opcode_i,
  input  logic [10:0] funct11_i,
  input  logic [5:0]  funct6_i,
  input  logic [4:0]  imm5a_i,
  input  logic [4:0]  imm5b_i,
  input  logic [31:0] pc_i,
  input  logic [31:0] op_a_i,
  input  logic [31:0] op_b_i,
  input  logic [31:0] imm_i,
  output logic [31:0] result_o
);
  import ms32_isa_pkg::*;

  function automatic logic [31:0] fn_bitrev32(input logic [31:0] x);
    for (int i = 0; i < 32; i++) fn_bitrev32[i] = x[31 - i];
  endfunction

  function automatic logic [5:0] fn_popcnt32(input logic [31:0] x);
    logic [5:0] acc;
    acc = 6'd0;
    for (int i = 0; i < 32; i++) acc = acc + {5'd0, x[i]};
    fn_popcnt32 = acc;
  endfunction

  function automatic logic [5:0] fn_clz32(input logic [31:0] x);
    logic [5:0]  c;
    logic [31:0] v;
    if (x == 32'd0) begin
      fn_clz32 = 6'd32;
    end else begin
      c = 6'd0;
      v = x;
      if (v[31:16] == 16'd0) begin c = c + 6'd16; v = {v[15:0], 16'd0}; end
      if (v[31:24] == 8'd0)  begin c = c + 6'd8;  v = {v[23:0], 8'd0};  end
      if (v[31:28] == 4'd0)  begin c = c + 6'd4;  v = {v[27:0], 4'd0};  end
      if (v[31:30] == 2'd0)  begin c = c + 6'd2;  v = {v[29:0], 2'd0};  end
      if (v[31]    == 1'b0)  begin c = c + 6'd1; end
      fn_clz32 = c;
    end
  endfunction

  // ---------------------------------------------------------------------------
  // Operation class decode
  // ---------------------------------------------------------------------------
  wire is_alu_r = (opcode_i == OP_ALU_R);
  wire is_bit_r = (opcode_i == OP_BITMANIP_R);
  wire is_sh_i  = (opcode_i == OP_SHIFT_I);

  // Second operand: register for R-format, sign/zero-extended immediate otherwise
  wire        use_reg_b = is_alu_r || is_bit_r;
  wire [31:0] opb       = use_reg_b ? op_b_i : imm_i;

  // ---------------------------------------------------------------------------
  // Shared 33-bit adder / subtractor and comparisons
  // ---------------------------------------------------------------------------
  wire do_sub = !((is_alu_r && (funct11_i == F11_ADD)) || (opcode_i == OP_ADDI));
  wire [32:0] addsub = {1'b0, op_a_i} + {1'b0, do_sub ? ~opb : opb} + {32'd0, do_sub};
  wire        lt_u   = !addsub[32];                                     // a < b unsigned (borrow)
  wire        lt_s   = (op_a_i[31] != opb[31]) ? op_a_i[31] : addsub[31]; // a < b signed
  wire        eq     = (op_a_i == opb);
  wire [31:0] min_s  = lt_s ? op_a_i : opb;
  wire [31:0] max_s  = (lt_s || eq) ? opb : op_a_i;
  wire [31:0] min_u  = lt_u ? op_a_i : opb;
  wire [31:0] max_u  = (lt_u || eq) ? opb : op_a_i;

  // ---------------------------------------------------------------------------
  // Shared rotate-right unit
  // ---------------------------------------------------------------------------
  wire [4:0] shamt = use_reg_b ? op_b_i[4:0] : imm5a_i;
  wire left = (is_alu_r && (funct11_i == F11_SLL)) || (is_bit_r && (funct11_i == F11_ROL)) ||
              (is_sh_i && (funct6_i == F6_SLLI));
  wire [4:0]  rot_amt = left ? (5'd0 - shamt) : shamt;
  wire [63:0] rot_dbl = {op_a_i, op_a_i} >> rot_amt;
  wire [31:0] rot     = rot_dbl[31:0];                  // ror(a, rot_amt)
  wire        _unused_rot_hi = |rot_dbl[63:32];

  wire [31:0] srl_mask = 32'hFFFF_FFFF >> shamt;        // bits that survive a right shift
  wire [31:0] sll_mask = 32'hFFFF_FFFF << shamt;        // bits that survive a left shift
  wire [31:0] srl_res  = rot & srl_mask;
  wire [31:0] sra_res  = srl_res | ({32{op_a_i[31]}} & ~srl_mask);
  wire [31:0] sll_res  = rot & sll_mask;

  // Bitfield extract, w = imm5b + 1:
  //   bfextu = (a >> lsb) & mask(w)
  //   bfexts = sext over eff_w = min(w, 32 - lsb): a field running past bit 31 is clipped
  //            there, so its sign is the top-most existing bit, a[min(lsb + w - 1, 31)]
  //            (golden-ISS semantics; see docs/VERIFICATION_AND_SIGNOFF.md, finding F-12).
  wire [31:0] bf_wmask = 32'hFFFF_FFFF >> (5'd31 - imm5b_i);
  wire [31:0] bf_u     = srl_res & bf_wmask;
  wire [4:0]  bf_room  = 5'd31 - imm5a_i;                       // 32 - lsb - 1
  wire [4:0]  bf_top   = (imm5b_i <= bf_room) ? imm5b_i : bf_room; // eff_w - 1
  wire [31:0] bf_smask = 32'hFFFF_FFFF >> (5'd31 - bf_top);
  wire [31:0] bf_sraw  = srl_res & bf_smask;
  wire [31:0] bf_s     = bf_sraw[bf_top] ? (bf_sraw | ~bf_smask) : bf_sraw;

  // One-hot single-bit decoder
  wire [31:0] onehot = 32'd1 << shamt;

  // Leading-zero counter shared with ctz via bit reversal
  wire        want_ctz = is_bit_r && (funct11_i == F11_CTZ);
  wire [5:0]  lz       = fn_clz32(want_ctz ? fn_bitrev32(op_a_i) : op_a_i);

  // ---------------------------------------------------------------------------
  // Result select
  // ---------------------------------------------------------------------------
  always_comb begin
    result_o = 32'h0000_0000;
    case (opcode_i)
      OP_ALU_R: begin
        case (funct11_i)
          F11_ADD, F11_SUB: result_o = addsub[31:0];
          F11_AND:  result_o = op_a_i & op_b_i;
          F11_OR:   result_o = op_a_i | op_b_i;
          F11_XOR:  result_o = op_a_i ^ op_b_i;
          F11_NOR:  result_o = ~(op_a_i | op_b_i);
          F11_SLL:  result_o = sll_res;
          F11_SRL:  result_o = srl_res;
          F11_SRA:  result_o = sra_res;
          F11_SLT:  result_o = {31'd0, lt_s};
          F11_SLTU: result_o = {31'd0, lt_u};
          F11_SEQ:  result_o = {31'd0, eq};
          F11_SNE:  result_o = {31'd0, !eq};
          F11_SGE:  result_o = {31'd0, !lt_s};
          F11_SGEU: result_o = {31'd0, !lt_u};
          default:  result_o = 32'h0000_0000;
        endcase
      end

      OP_BITMANIP_R: begin
        case (funct11_i)
          F11_CLZ, F11_CTZ: result_o = {26'd0, lz};
          F11_POPCNT: result_o = {26'd0, fn_popcnt32(op_a_i)};
          F11_REV:    result_o = {op_a_i[7:0], op_a_i[15:8], op_a_i[23:16], op_a_i[31:24]};
          F11_BITREV: result_o = fn_bitrev32(op_a_i);
          F11_SEXT_B: result_o = {{24{op_a_i[7]}}, op_a_i[7:0]};
          F11_SEXT_H: result_o = {{16{op_a_i[15]}}, op_a_i[15:0]};
          F11_ZEXT_H: result_o = {16'd0, op_a_i[15:0]};
          F11_ROL, F11_ROR: result_o = rot;
          F11_ANDN:   result_o = op_a_i & ~op_b_i;
          F11_ORN:    result_o = op_a_i | ~op_b_i;
          F11_XNOR:   result_o = ~(op_a_i ^ op_b_i);
          F11_MIN:    result_o = min_s;
          F11_MAX:    result_o = max_s;
          F11_MINU:   result_o = min_u;
          F11_MAXU:   result_o = max_u;
          F11_BSET:   result_o = op_a_i | onehot;
          F11_BCLR:   result_o = op_a_i & ~onehot;
          F11_BINV:   result_o = op_a_i ^ onehot;
          F11_BEXT:   result_o = {31'd0, rot[0]};
          default:    result_o = 32'h0000_0000;
        endcase
      end

      OP_SHIFT_I: begin
        case (funct6_i)
          F6_SLLI:   result_o = sll_res;
          F6_SRLI:   result_o = srl_res;
          F6_SRAI:   result_o = sra_res;
          F6_RORI:   result_o = rot;
          F6_BSETI:  result_o = op_a_i | onehot;
          F6_BCLRI:  result_o = op_a_i & ~onehot;
          F6_BINVI:  result_o = op_a_i ^ onehot;
          F6_BEXTI:  result_o = {31'd0, rot[0]};
          F6_BFEXTU: result_o = bf_u;
          F6_BFEXTS: result_o = bf_s;
          default:   result_o = 32'h0000_0000;
        endcase
      end

      OP_MOVHI: result_o = imm_i;
      OP_ADDI:  result_o = addsub[31:0];
      OP_SLTI:  result_o = {31'd0, lt_s};
      OP_SLTIU: result_o = {31'd0, lt_u};
      OP_ANDI:  result_o = op_a_i & imm_i;
      OP_ORI:   result_o = op_a_i | imm_i;
      OP_XORI:  result_o = op_a_i ^ imm_i;
      OP_LUI:   result_o = imm_i;
      OP_AUIPC: result_o = pc_i + imm_i;
      OP_JAL,
      OP_JALR:  result_o = pc_i + 32'd4;
      default:  result_o = 32'h0000_0000;
    endcase
  end

endmodule

`endif // MS32_ALU_SHIFT_SV
