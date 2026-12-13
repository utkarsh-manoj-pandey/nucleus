// =============================================================================
// Nucleus 32-bit CPU SoC - 4x MULT18X18 DSP Multiplier & Zfx Accumulator
// Implements M (mul/mulh/mulhsu/mulhu) + all 20 Zfx DSP/saturating ops
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef MS32_MUL_DSP_SV
`define MS32_MUL_DSP_SV

module ms32_mul_dsp (
  input  logic        clk_i,
  input  logic        rst_ni,

  // EX stage interface
  input  logic        req_valid_i,     // Valid MUL/DSP instruction in EX
  input  logic        mem_stall_i,     // Downstream MEM stall holding EX
  input  logic        kill_i,          // Pipeline flush (trap in WB)
  input  logic [5:0]  opcode_i,
  input  logic [10:0] funct11_i,
  input  logic [31:0] op_a_i,
  input  logic [31:0] op_b_i,
  input  logic [63:0] acc_q_i,         // Current architectural 64-bit ACC

  // Handshake & results
  output logic        busy_o,          // 1 on cycle 1 of 2-cycle DSP/MUL op
  output logic [31:0] result_o,
  output logic        acc_we_o,
  output logic [63:0] acc_wdata_o
);
  import ms32_isa_pkg::*;

  // ---- Combinational helpers for Zfx single-cycle saturating & packed SIMD ----
  function automatic logic [31:0] fn_sat_s32_from_s33(input logic signed [32:0] val);
    begin
      if (val > 33'sd2147483647) begin
        fn_sat_s32_from_s33 = 32'h7FFF_FFFF;
      end else if (val < -33'sd2147483648) begin
        fn_sat_s32_from_s33 = 32'h8000_0000;
      end else begin
        fn_sat_s32_from_s33 = val[31:0];
      end
    end
  endfunction

  function automatic logic [15:0] fn_sat_s16_from_s17(input logic signed [16:0] val);
    begin
      if (val > 17'sd32767) begin
        fn_sat_s16_from_s17 = 16'h7FFF;
      end else if (val < -17'sd32768) begin
        fn_sat_s16_from_s17 = 16'h8000;
      end else begin
        fn_sat_s16_from_s17 = val[15:0];
      end
    end
  endfunction

  // Identify 2-cycle pipelined DSP/MUL instructions
  wire is_mul_op = (opcode_i == OP_MULDIV_R) &&
                   (funct11_i == F11_MUL || funct11_i == F11_MULH ||
                    funct11_i == F11_MULHSU || funct11_i == F11_MULHU);

  wire is_dsp_2c_op = (opcode_i == OP_DSP_R) &&
                      (funct11_i == F11_Q15MUL || funct11_i == F11_Q31MUL ||
                       funct11_i == F11_DOT16  || funct11_i == F11_MACC   ||
                       funct11_i == F11_MSUB   || funct11_i == F11_MACCU  ||
                       funct11_i == F11_MSUBU);

  wire is_2c_op = is_mul_op || is_dsp_2c_op;

  logic stage2_q;
  logic [5:0]  op_q;
  logic [10:0] f11_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      stage2_q <= 1'b0;
      op_q     <= 6'd0;
      f11_q    <= 11'd0;
    end else if (kill_i) begin
      stage2_q <= 1'b0;
    end else if (req_valid_i && is_2c_op && !stage2_q) begin
      stage2_q <= 1'b1;
      op_q     <= opcode_i;
      f11_q    <= funct11_i;
    end else if (!mem_stall_i) begin
      stage2_q <= 1'b0;
    end
  end

  assign busy_o = req_valid_i && is_2c_op && !stage2_q;

  // ---- 4x 18x18 DSP Slice Operand Muxing & Pipeline Registers (Stage EX1 -> EX2) ----
  wire is_packed16 = (opcode_i == OP_DSP_R) &&
                     (funct11_i == F11_Q15MUL || funct11_i == F11_DOT16);

  wire a_signed = (opcode_i == OP_MULDIV_R && (funct11_i == F11_MUL || funct11_i == F11_MULH || funct11_i == F11_MULHSU)) ||
                  (opcode_i == OP_DSP_R    && (funct11_i == F11_Q31MUL || funct11_i == F11_MACC || funct11_i == F11_MSUB));
  wire b_signed = (opcode_i == OP_MULDIV_R && (funct11_i == F11_MUL || funct11_i == F11_MULH)) ||
                  (opcode_i == OP_DSP_R    && (funct11_i == F11_Q31MUL || funct11_i == F11_MACC || funct11_i == F11_MSUB));

  logic signed [17:0] a_lo_18, a_hi_18, b_lo_18, b_hi_18;
  always_comb begin
    if (is_packed16) begin
      a_lo_18 = {{2{op_a_i[15]}}, op_a_i[15:0]};
      b_lo_18 = {{2{op_b_i[15]}}, op_b_i[15:0]};
      a_hi_18 = {{2{op_a_i[31]}}, op_a_i[31:16]};
      b_hi_18 = {{2{op_b_i[31]}}, op_b_i[31:16]};
    end else begin
      a_lo_18 = {2'b00, op_a_i[15:0]};
      b_lo_18 = {2'b00, op_b_i[15:0]};
      a_hi_18 = {{2{a_signed & op_a_i[31]}}, op_a_i[31:16]};
      b_hi_18 = {{2{b_signed & op_b_i[31]}}, op_b_i[31:16]};
    end
  end

  logic signed [35:0] p_ll_q, p_lh_q, p_hl_q, p_hh_q;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      p_ll_q <= 36'sd0;
      p_lh_q <= 36'sd0;
      p_hl_q <= 36'sd0;
      p_hh_q <= 36'sd0;
    end else if (req_valid_i && is_2c_op && !stage2_q) begin
      p_ll_q <= a_lo_18 * b_lo_18;
      p_lh_q <= a_lo_18 * b_hi_18;
      p_hl_q <= a_hi_18 * b_lo_18;
      p_hh_q <= a_hi_18 * b_hi_18;
    end
  end

  // ---- Stage EX2 Product Recombination ----
  wire signed [63:0] term_hh = {{28{p_hh_q[35]}}, p_hh_q} <<< 32;
  wire signed [63:0] term_hl = {{28{p_hl_q[35]}}, p_hl_q} <<< 16;
  wire signed [63:0] term_lh = {{28{p_lh_q[35]}}, p_lh_q} <<< 16;
  wire signed [63:0] term_ll = {{28{p_ll_q[35]}}, p_ll_q};
  wire signed [63:0] prod64  = term_hh + term_hl + term_lh + term_ll;

  // Packed 16-bit products for Q15MUL and DOT16
  wire signed [32:0] q15_shifted = $signed({p_ll_q[31], p_ll_q[31:0]}) <<< 1;
  wire signed [32:0] dot_sum     = $signed({p_ll_q[31], p_ll_q[31:0]}) + $signed({p_hh_q[31], p_hh_q[31:0]});

  // Single-cycle saturating & dual-16 lanes
  wire signed [32:0] s_add33 = $signed({op_a_i[31], op_a_i}) + $signed({op_b_i[31], op_b_i});
  wire signed [32:0] s_sub33 = $signed({op_a_i[31], op_a_i}) - $signed({op_b_i[31], op_b_i});
  wire [32:0]        u_add33 = {1'b0, op_a_i} + {1'b0, op_b_i};
  wire [32:0]        u_sub33 = {1'b0, op_a_i} - {1'b0, op_b_i};

  wire signed [16:0] s16_add_lo = $signed({op_a_i[15], op_a_i[15:0]}) + $signed({op_b_i[15], op_b_i[15:0]});
  wire signed [16:0] s16_add_hi = $signed({op_a_i[31], op_a_i[31:16]}) + $signed({op_b_i[31], op_b_i[31:16]});
  wire signed [16:0] s16_sub_lo = $signed({op_a_i[15], op_a_i[15:0]}) - $signed({op_b_i[15], op_b_i[15:0]});
  wire signed [16:0] s16_sub_hi = $signed({op_a_i[31], op_a_i[31:16]}) - $signed({op_b_i[31], op_b_i[31:16]});

  always_comb begin
    result_o    = 32'h0000_0000;
    acc_we_o    = 1'b0;
    acc_wdata_o = acc_q_i;

    if (stage2_q) begin
      if (op_q == OP_MULDIV_R) begin
        case (f11_q)
          F11_MUL:    result_o = prod64[31:0];
          F11_MULH,
          F11_MULHSU,
          F11_MULHU:  result_o = prod64[63:32];
          default:    result_o = 32'h0000_0000;
        endcase
      end else if (op_q == OP_DSP_R) begin
        case (f11_q)
          F11_Q15MUL: result_o = fn_sat_s32_from_s33(q15_shifted);
          F11_Q31MUL: result_o = fn_sat_s32_from_s33($signed(prod64[63:31]));
          F11_DOT16:  result_o = fn_sat_s32_from_s33(dot_sum);
          F11_MACC,
          F11_MACCU: begin
            acc_we_o    = 1'b1;
            acc_wdata_o = acc_q_i + $unsigned(prod64);
          end
          F11_MSUB,
          F11_MSUBU: begin
            acc_we_o    = 1'b1;
            acc_wdata_o = acc_q_i - $unsigned(prod64);
          end
          default: ;
        endcase
      end
    end else if (req_valid_i && (opcode_i == OP_DSP_R)) begin
      case (funct11_i)
        F11_QADD:    result_o = fn_sat_s32_from_s33(s_add33);
        F11_QSUB:    result_o = fn_sat_s32_from_s33(s_sub33);
        F11_QADDU:   result_o = u_add33[32] ? 32'hFFFF_FFFF : u_add33[31:0];
        F11_QSUBU:   result_o = u_sub33[32] ? 32'h0000_0000 : u_sub33[31:0];
        F11_ADD16:   result_o = {op_a_i[31:16] + op_b_i[31:16], op_a_i[15:0] + op_b_i[15:0]};
        F11_SUB16:   result_o = {op_a_i[31:16] - op_b_i[31:16], op_a_i[15:0] - op_b_i[15:0]};
        F11_QADD16:  result_o = {fn_sat_s16_from_s17(s16_add_hi), fn_sat_s16_from_s17(s16_add_lo)};
        F11_QSUB16:  result_o = {fn_sat_s16_from_s17(s16_sub_hi), fn_sat_s16_from_s17(s16_sub_lo)};
        F11_CLRACC:  begin acc_we_o = 1'b1; acc_wdata_o = 64'd0; end
        F11_MFACCLO: result_o = acc_q_i[31:0];
        F11_MFACCHI: result_o = acc_q_i[63:32];
        F11_MTACCLO: begin acc_we_o = 1'b1; acc_wdata_o = {acc_q_i[63:32], op_a_i}; end
        F11_MTACCHI: begin acc_we_o = 1'b1; acc_wdata_o = {op_a_i, acc_q_i[31:0]}; end
        default:     result_o = 32'h0000_0000;
      endcase
    end
  end

endmodule

`endif // MS32_MUL_DSP_SV
