// =============================================================================
// Nucleus 32-bit CPU SoC - Constant-Time 32-Cycle Radix-2 Divider (DIV/REM)
// Deterministic /0 and INT_MIN/-1 semantics (no divide traps)
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef MS32_DIVIDER_SV
`define MS32_DIVIDER_SV

module ms32_divider (
  input  logic        clk_i,
  input  logic        rst_ni,

  input  logic        start_i,     // Valid DIV/DIVU/REM/REMU in EX
  input  logic        mem_stall_i, // Downstream MEM stall holding EX
  input  logic        kill_i,
  input  logic [10:0] funct11_i,
  input  logic [31:0] op_a_i,
  input  logic [31:0] op_b_i,

  output logic        busy_o,
  output logic [31:0] result_o
);
  import ms32_isa_pkg::*;

  typedef enum logic [1:0] {
    DIV_IDLE = 2'd0,
    DIV_RUN  = 2'd1,
    DIV_DONE = 2'd2
  } div_state_t;

  div_state_t  state_q;
  logic [4:0]  cnt_q;
  logic        is_rem_q;
  logic        div_zero_q;
  logic        signed_ovf_q;
  logic        quot_neg_q;
  logic        rem_neg_q;
  logic [31:0] orig_a_q;
  logic [31:0] divisor_q;
  logic [31:0] quot_q;
  logic [31:0] rem_q;

  wire is_signed_in = (funct11_i == F11_DIV) || (funct11_i == F11_REM);
  wire is_rem_in    = (funct11_i == F11_REM) || (funct11_i == F11_REMU);
  wire a_neg_in     = is_signed_in && op_a_i[31];
  wire b_neg_in     = is_signed_in && op_b_i[31];
  wire [31:0] abs_a = a_neg_in ? (32'd0 - op_a_i) : op_a_i;
  wire [31:0] abs_b = b_neg_in ? (32'd0 - op_b_i) : op_b_i;

  wire [32:0] rem_shift = {rem_q[31:0], quot_q[31]};
  wire [32:0] rem_sub   = rem_shift - {1'b0, divisor_q};
  wire        can_sub   = !rem_sub[32];

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q      <= DIV_IDLE;
      cnt_q        <= 5'd0;
      is_rem_q     <= 1'b0;
      div_zero_q   <= 1'b0;
      signed_ovf_q <= 1'b0;
      quot_neg_q   <= 1'b0;
      rem_neg_q    <= 1'b0;
      orig_a_q     <= 32'd0;
      divisor_q    <= 32'd0;
      quot_q       <= 32'd0;
      rem_q        <= 32'd0;
    end else if (kill_i) begin
      state_q <= DIV_IDLE;
    end else begin
      case (state_q)
        DIV_IDLE: begin
          if (start_i) begin
            state_q      <= DIV_RUN;
            cnt_q        <= 5'd31;
            is_rem_q     <= is_rem_in;
            div_zero_q   <= (op_b_i == 32'd0);
            signed_ovf_q <= is_signed_in && (op_a_i == 32'h8000_0000) && (op_b_i == 32'hFFFF_FFFF);
            quot_neg_q   <= is_signed_in && (op_a_i[31] ^ op_b_i[31]);
            rem_neg_q    <= a_neg_in;
            orig_a_q     <= op_a_i;
            divisor_q    <= abs_b;
            quot_q       <= abs_a;
            rem_q        <= 32'd0;
          end
        end

        DIV_RUN: begin
          rem_q  <= can_sub ? rem_sub[31:0] : rem_shift[31:0];
          quot_q <= {quot_q[30:0], can_sub};
          if (cnt_q == 5'd0) begin
            state_q <= DIV_DONE;
          end else begin
            cnt_q <= cnt_q - 5'd1;
          end
        end

        DIV_DONE: begin
          if (!mem_stall_i) begin
            state_q <= DIV_IDLE;
          end
        end

        default: state_q <= DIV_IDLE;
      endcase
    end
  end

  logic [31:0] final_quot;
  logic [31:0] final_rem;

  always_comb begin
    if (div_zero_q) begin
      final_quot = 32'hFFFF_FFFF;
      final_rem  = orig_a_q;
    end else if (signed_ovf_q) begin
      final_quot = 32'h8000_0000;
      final_rem  = 32'h0000_0000;
    end else begin
      final_quot = quot_neg_q ? (32'd0 - quot_q) : quot_q;
      final_rem  = rem_neg_q  ? (32'd0 - rem_q) : rem_q;
    end
    result_o = is_rem_q ? final_rem : final_quot;
  end

  // Hold EX until DIV_DONE completes and result_o is ready to latch into EX/MEM
  assign busy_o = (state_q == DIV_RUN) || (start_i && (state_q == DIV_IDLE));

endmodule

`endif // MS32_DIVIDER_SV
