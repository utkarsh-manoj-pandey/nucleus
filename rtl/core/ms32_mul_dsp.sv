// =============================================================================
// Nucleus 32-bit CPU SoC - Multiplier & Zfx DSP Unit (M mul* + all 20 Zfx ops)
//
// Two interchangeable multiply engines, selected by MUL_FAST:
//   MUL_FAST=1  four 18x18 products in one cycle + recombination: 2-cycle latency.
//               Use with vendor flows that map '*' onto hard DSP blocks (Gowin IDE,
//               Vivado, Quartus, Radiant).
//   MUL_FAST=0  iterative 33x8 engine, 4 steps: 5-cycle latency, ~1/6 of the LUTs.
//               Default for the open-source GW5A flow, which has no DSP inference.
// Both latencies are constant and independent of operand values (MS32 C-04 / INV-5),
// and both drive the same saturation/accumulate logic, so results are identical.
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef MS32_MUL_DSP_SV
`define MS32_MUL_DSP_SV

module ms32_mul_dsp #(
  parameter bit MUL_FAST = 1'b0
) (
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
  output logic        busy_o,          // 1 while a multi-cycle op is still computing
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

  logic        stage2_q;     // result of the multi-cycle op is valid this cycle
  logic [5:0]  op_q;
  logic [10:0] f11_q;
  logic signed [63:0] prod64;
  logic signed [32:0] q15_shifted;
  logic signed [32:0] dot_sum;

  wire start = req_valid_i && is_2c_op && !stage2_q;

  wire is_packed16 = (opcode_i == OP_DSP_R) &&
                     (funct11_i == F11_Q15MUL || funct11_i == F11_DOT16);
  wire is_dot16    = (opcode_i == OP_DSP_R) && (funct11_i == F11_DOT16);
  wire a_signed = (opcode_i == OP_MULDIV_R && (funct11_i == F11_MUL || funct11_i == F11_MULH || funct11_i == F11_MULHSU)) ||
                  (opcode_i == OP_DSP_R    && (funct11_i == F11_Q31MUL || funct11_i == F11_MACC || funct11_i == F11_MSUB));
  wire b_signed = (opcode_i == OP_MULDIV_R && (funct11_i == F11_MUL || funct11_i == F11_MULH)) ||
                  (opcode_i == OP_DSP_R    && (funct11_i == F11_Q31MUL || funct11_i == F11_MACC || funct11_i == F11_MSUB));

  generate
    if (MUL_FAST) begin : g_fast
      // ---- 4x 18x18 products (EX1) + recombination (EX2): 2-cycle latency ----
      always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
          stage2_q <= 1'b0;
          op_q     <= 6'd0;
          f11_q    <= 11'd0;
        end else if (kill_i) begin
          stage2_q <= 1'b0;
        end else if (start) begin
          stage2_q <= 1'b1;
          op_q     <= opcode_i;
          f11_q    <= funct11_i;
        end else if (!mem_stall_i) begin
          stage2_q <= 1'b0;
        end
      end
      assign busy_o = start;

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
        end else if (start) begin
          p_ll_q <= a_lo_18 * b_lo_18;
          p_lh_q <= a_lo_18 * b_hi_18;
          p_hl_q <= a_hi_18 * b_lo_18;
          p_hh_q <= a_hi_18 * b_hi_18;
        end
      end

      wire signed [63:0] term_hh = {{28{p_hh_q[35]}}, p_hh_q} <<< 32;
      wire signed [63:0] term_hl = {{28{p_hl_q[35]}}, p_hl_q} <<< 16;
      wire signed [63:0] term_lh = {{28{p_lh_q[35]}}, p_lh_q} <<< 16;
      wire signed [63:0] term_ll = {{28{p_ll_q[35]}}, p_ll_q};
      assign prod64      = term_hh + term_hl + term_lh + term_ll;
      assign q15_shifted = $signed({p_ll_q[31], p_ll_q[31:0]}) <<< 1;
      assign dot_sum     = $signed({p_ll_q[31], p_ll_q[31:0]}) + $signed({p_hh_q[31], p_hh_q[31:0]});

    end else begin : g_compact
      // ---- Iterative engine, 4 steps of one 33 x 9 signed multiply, MSB chunk first ----
      //   32x32 ops : acc = (acc << 8) + A * chunk[3-k]; the top chunk is signed when B
      //               is signed, which is exactly two's complement, so no correction terms.
      //   q15mul    : the same with A, B sign-extended from bit 15.
      //   dot16     : hi product (chunks 3 signed, 2) then lo product added unshifted
      //               (chunk 1 signed, shifted by 8; chunk 0).
      // The shifts by 8 are wiring; the only arithmetic is one multiplier and one adder.
      logic signed [32:0] a_lo_q, a_hi_q;
      logic [31:0]        b_q;
      logic               bsgn_q, dot_q;
      logic signed [65:0] acc_q;
      logic [1:0]         step_q;
      logic               run_q;

      wire [31:0] a_ext = (is_packed16 && !is_dot16) ? {{16{op_a_i[15]}}, op_a_i[15:0]} : op_a_i;
      wire [31:0] b_ext = (is_packed16 && !is_dot16) ? {{16{op_b_i[15]}}, op_b_i[15:0]} : op_b_i;
      wire signed [32:0] a_lo_in = is_dot16 ? 33'(signed'(op_a_i[15:0]))
                                            : {(a_signed | is_packed16) & a_ext[31], a_ext};
      wire signed [32:0] a_hi_in = 33'(signed'(op_a_i[31:16]));
      wire               bsgn_in = b_signed | is_packed16;

      // Operands of this cycle's step: live operands on the start cycle, latched after
      wire [1:0]         st   = run_q ? step_q : 2'd0;
      wire               dot  = run_q ? dot_q  : is_dot16;
      wire signed [32:0] alo  = run_q ? a_lo_q : a_lo_in;
      wire signed [32:0] ahi  = run_q ? a_hi_q : a_hi_in;
      wire [31:0]        bb   = run_q ? b_q    : b_ext;
      wire               bsgn = run_q ? bsgn_q : bsgn_in;

      wire [1:0]         ci   = 2'd3 - st;                      // chunk index, MSB first
      wire [7:0]         c    = bb[8*ci +: 8];
      wire               csg  = dot ? ci[0] : (bsgn && (ci == 2'd3));
      wire signed [8:0]  c9   = {csg & c[7], c};
      wire signed [32:0] am   = (dot && !st[1]) ? ahi : alo;
      wire signed [41:0] pr   = am * c9;
      wire signed [65:0] term = (dot && (st == 2'd2)) ? (66'(pr) <<< 8) : 66'(pr);
      wire               ashf = !dot || (st == 2'd1);
      wire signed [65:0] acc_next = (ashf ? (acc_q <<< 8) : acc_q) + term;

      always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
          stage2_q <= 1'b0;
          run_q    <= 1'b0;
          step_q   <= 2'd0;
          op_q     <= 6'd0;
          f11_q    <= 11'd0;
          a_lo_q   <= '0;
          a_hi_q   <= '0;
          b_q      <= '0;
          bsgn_q   <= 1'b0;
          dot_q    <= 1'b0;
          acc_q    <= '0;
        end else if (kill_i) begin
          stage2_q <= 1'b0;
          run_q    <= 1'b0;
        end else if (start && !run_q) begin
          run_q  <= 1'b1;
          step_q <= 2'd1;
          op_q   <= opcode_i;
          f11_q  <= funct11_i;
          a_lo_q <= a_lo_in;
          a_hi_q <= a_hi_in;
          b_q    <= b_ext;
          bsgn_q <= bsgn_in;
          dot_q  <= is_dot16;
          acc_q  <= term;                 // step 0
        end else if (run_q) begin
          acc_q  <= acc_next;
          step_q <= step_q + 2'd1;
          if (step_q == 2'd3) begin
            run_q    <= 1'b0;
            stage2_q <= 1'b1;
          end
        end else if (stage2_q && !mem_stall_i) begin
          stage2_q <= 1'b0;
        end
      end
      assign busy_o = start;   // high from the start cycle until the result is ready

      assign prod64      = acc_q[63:0];
      assign q15_shifted = $signed(acc_q[32:0]) <<< 1;
      assign dot_sum     = acc_q[32:0];
    end
  endgenerate

  // Single-cycle saturating & dual-16 lanes, on shared adders:
  //   one 33-bit add/sub for qadd/qsub (signed) and qaddu/qsubu (unsigned carry/borrow),
  //   two 17-bit add/sub lanes for add16/sub16/qadd16/qsub16.
  wire        q_sub  = (funct11_i == F11_QSUB) || (funct11_i == F11_QSUBU);
  wire        q_sgn  = (funct11_i == F11_QADD) || (funct11_i == F11_QSUB);
  wire [32:0] q_a    = {q_sgn & op_a_i[31], op_a_i};
  wire [32:0] q_b    = {q_sgn & op_b_i[31], op_b_i};
  wire [32:0] q_sum  = q_a + (q_sub ? ~q_b : q_b) + {32'd0, q_sub};

  wire        l_sub  = (funct11_i == F11_SUB16) || (funct11_i == F11_QSUB16);
  wire [16:0] l_lo_b = {op_b_i[15], op_b_i[15:0]};
  wire [16:0] l_hi_b = {op_b_i[31], op_b_i[31:16]};
  wire [16:0] l_lo   = {op_a_i[15], op_a_i[15:0]}  + (l_sub ? ~l_lo_b : l_lo_b) + {16'd0, l_sub};
  wire [16:0] l_hi   = {op_a_i[31], op_a_i[31:16]} + (l_sub ? ~l_hi_b : l_hi_b) + {16'd0, l_sub};

  // One 64-bit adder for macc/maccu (+) and msub/msubu (-)
  wire        m_sub  = (f11_q == F11_MSUB) || (f11_q == F11_MSUBU);
  wire [63:0] m_p    = $unsigned(prod64);
  wire [63:0] m_acc  = acc_q_i + (m_sub ? ~m_p : m_p) + {63'd0, m_sub};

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
          F11_MACC, F11_MACCU, F11_MSUB, F11_MSUBU: begin
            acc_we_o    = 1'b1;
            acc_wdata_o = m_acc;
          end
          default: ;
        endcase
      end
    end else if (req_valid_i && (opcode_i == OP_DSP_R)) begin
      case (funct11_i)
        F11_QADD, F11_QSUB:   result_o = fn_sat_s32_from_s33($signed(q_sum));
        F11_QADDU:   result_o = q_sum[32] ? 32'hFFFF_FFFF : q_sum[31:0];
        F11_QSUBU:   result_o = q_sum[32] ? 32'h0000_0000 : q_sum[31:0];
        F11_ADD16, F11_SUB16: result_o = {l_hi[15:0], l_lo[15:0]};
        F11_QADD16, F11_QSUB16: result_o = {fn_sat_s16_from_s17($signed(l_hi)), fn_sat_s16_from_s17($signed(l_lo))};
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
