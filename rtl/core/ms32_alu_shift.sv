// =============================================================================
// Nucleus 32-bit CPU SoC - ALU, Barrel Shifter & Bit Manipulation (I + B)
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

  // ---- Binary-Tree Count Leading / Trailing Zeros ----
  function automatic logic [5:0] fn_clz32(input logic [31:0] x);
    logic [5:0] c;
    logic [31:0] v;
    begin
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
    end
  endfunction

  function automatic logic [5:0] fn_ctz32(input logic [31:0] x);
    logic [5:0] c;
    logic [31:0] v;
    begin
      if (x == 32'd0) begin
        fn_ctz32 = 6'd32;
      end else begin
        c = 6'd0;
        v = x;
        if (v[15:0] == 16'd0) begin c = c + 6'd16; v = {16'd0, v[31:16]}; end
        if (v[7:0]  == 8'd0)  begin c = c + 6'd8;  v = {8'd0,  v[31:8]};  end
        if (v[3:0]  == 4'd0)  begin c = c + 6'd4;  v = {4'd0,  v[31:4]};  end
        if (v[1:0]  == 2'd0)  begin c = c + 6'd2;  v = {2'd0,  v[31:2]};  end
        if (v[0]    == 1'b0)  begin c = c + 6'd1; end
        fn_ctz32 = c;
      end
    end
  endfunction

  function automatic logic [5:0] fn_popcnt32(input logic [31:0] x);
    logic [5:0] acc;
    begin
      acc = 6'd0;
      for (int i = 0; i < 32; i++) begin
        acc = acc + {5'd0, x[i]};
      end
      fn_popcnt32 = acc;
    end
  endfunction

  function automatic logic [31:0] fn_bitrev32(input logic [31:0] x);
    logic [31:0] y;
    begin
      for (int i = 0; i < 32; i++) begin
        y[i] = x[31 - i];
      end
      fn_bitrev32 = y;
    end
  endfunction

  wire [4:0] shamt_reg = op_b_i[4:0];
  wire [4:0] shamt_neg = 5'd0 - shamt_reg;
  wire [4:0] imm5a_neg = 5'd0 - imm5a_i;

  wire signed [31:0] sa = $signed(op_a_i);
  wire signed [31:0] sb = $signed(op_b_i);
  wire signed [31:0] si = $signed(imm_i);

  // Bitfield extract intermediates
  wire [5:0] bf_width_p1 = {1'b0, imm5b_i} + 6'd1;
  wire [5:0] bf_end      = {1'b0, imm5a_i} + bf_width_p1;
  wire [4:0] bf_msb      = (bf_end > 6'd32) ? 5'd31 : (bf_end[4:0] - 5'd1);
  wire [4:0] bf_lsh      = 5'd31 - bf_msb;
  wire [5:0] bf_rsh      = {1'b0, bf_lsh} + {1'b0, imm5a_i};
  wire [31:0] bf_mask    = (bf_width_p1 == 6'd32) ? 32'hFFFF_FFFF : ((32'd1 << bf_width_p1[4:0]) - 32'd1);
  wire [31:0] bf_shl_tmp = op_a_i << bf_lsh;

  always_comb begin
    result_o = 32'h0000_0000;

    case (opcode_i)
      OP_ALU_R: begin
        case (funct11_i)
          F11_ADD:  result_o = op_a_i + op_b_i;
          F11_SUB:  result_o = op_a_i - op_b_i;
          F11_AND:  result_o = op_a_i & op_b_i;
          F11_OR:   result_o = op_a_i | op_b_i;
          F11_XOR:  result_o = op_a_i ^ op_b_i;
          F11_NOR:  result_o = ~(op_a_i | op_b_i);
          F11_SLL:  result_o = op_a_i << shamt_reg;
          F11_SRL:  result_o = op_a_i >> shamt_reg;
          F11_SRA:  result_o = $unsigned(sa >>> shamt_reg);
          F11_SLT:  result_o = {31'd0, (sa < sb)};
          F11_SLTU: result_o = {31'd0, (op_a_i < op_b_i)};
          F11_SEQ:  result_o = {31'd0, (op_a_i == op_b_i)};
          F11_SNE:  result_o = {31'd0, (op_a_i != op_b_i)};
          F11_SGE:  result_o = {31'd0, (sa >= sb)};
          F11_SGEU: result_o = {31'd0, (op_a_i >= op_b_i)};
          default:  result_o = 32'h0000_0000;
        endcase
      end

      OP_BITMANIP_R: begin
        case (funct11_i)
          F11_CLZ:    result_o = {26'd0, fn_clz32(op_a_i)};
          F11_CTZ:    result_o = {26'd0, fn_ctz32(op_a_i)};
          F11_POPCNT: result_o = {26'd0, fn_popcnt32(op_a_i)};
          F11_REV:    result_o = {op_a_i[7:0], op_a_i[15:8], op_a_i[23:16], op_a_i[31:24]};
          F11_BITREV: result_o = fn_bitrev32(op_a_i);
          F11_SEXT_B: result_o = {{24{op_a_i[7]}}, op_a_i[7:0]};
          F11_SEXT_H: result_o = {{16{op_a_i[15]}}, op_a_i[15:0]};
          F11_ZEXT_H: result_o = {16'd0, op_a_i[15:0]};
          F11_ROL:    result_o = (shamt_reg == 5'd0) ? op_a_i : ((op_a_i << shamt_reg) | (op_a_i >> shamt_neg));
          F11_ROR:    result_o = (shamt_reg == 5'd0) ? op_a_i : ((op_a_i >> shamt_reg) | (op_a_i << shamt_neg));
          F11_ANDN:   result_o = op_a_i & ~op_b_i;
          F11_ORN:    result_o = op_a_i | ~op_b_i;
          F11_XNOR:   result_o = ~(op_a_i ^ op_b_i);
          F11_MIN:    result_o = (sa < sb) ? op_a_i : op_b_i;
          F11_MAX:    result_o = (sa > sb) ? op_a_i : op_b_i;
          F11_MINU:   result_o = (op_a_i < op_b_i) ? op_a_i : op_b_i;
          F11_MAXU:   result_o = (op_a_i > op_b_i) ? op_a_i : op_b_i;
          F11_BSET:   result_o = op_a_i | (32'd1 << shamt_reg);
          F11_BCLR:   result_o = op_a_i & ~(32'd1 << shamt_reg);
          F11_BINV:   result_o = op_a_i ^ (32'd1 << shamt_reg);
          F11_BEXT:   result_o = {31'd0, ((op_a_i >> shamt_reg) & 32'd1) != 32'd0};
          default:    result_o = 32'h0000_0000;
        endcase
      end

      OP_SHIFT_I: begin
        case (funct6_i)
          F6_SLLI:   result_o = op_a_i << imm5a_i;
          F6_SRLI:   result_o = op_a_i >> imm5a_i;
          F6_SRAI:   result_o = $unsigned(sa >>> imm5a_i);
          F6_RORI:   result_o = (imm5a_i == 5'd0) ? op_a_i : ((op_a_i >> imm5a_i) | (op_a_i << imm5a_neg));
          F6_BSETI:  result_o = op_a_i | (32'd1 << imm5a_i);
          F6_BCLRI:  result_o = op_a_i & ~(32'd1 << imm5a_i);
          F6_BINVI:  result_o = op_a_i ^ (32'd1 << imm5a_i);
          F6_BEXTI:  result_o = {31'd0, ((op_a_i >> imm5a_i) & 32'd1) != 32'd0};
          F6_BFEXTU: result_o = (op_a_i >> imm5a_i) & bf_mask;
          F6_BFEXTS: result_o = $unsigned($signed(bf_shl_tmp) >>> bf_rsh[4:0]);
          default:   result_o = 32'h0000_0000;
        endcase
      end

      OP_MOVHI: result_o = imm_i;
      OP_ADDI:  result_o = op_a_i + imm_i;
      OP_SLTI:  result_o = {31'd0, (sa < si)};
      OP_SLTIU: result_o = {31'd0, (op_a_i < imm_i)};
      OP_ANDI:  result_o = op_a_i & imm_i;
      OP_ORI:   result_o = op_a_i | imm_i;
      OP_XORI:  result_o = op_a_i ^ imm_i;
      OP_LUI:   result_o = imm_i;
      OP_AUIPC: result_o = pc_i + imm_i;
      OP_JAL,
      OP_JALR:  result_o = pc_i + 32'd4;

      default: result_o = 32'h0000_0000;
    endcase
  end

endmodule

`endif // MS32_ALU_SHIFT_SV
