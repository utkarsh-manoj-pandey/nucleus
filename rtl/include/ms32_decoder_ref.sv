// =============================================================================
// Auto-generated Reference SystemVerilog Decoder - Manuscript ISA v1.0.0
// Target Consumer: Nucleus 32-bit CPU SoC (/home/utkarsh/nucleus)
// License: Apache-2.0
// =============================================================================

`ifndef MS32_DECODER_REF_SV
`define MS32_DECODER_REF_SV

module ms32_decoder_ref (
  input  logic [31:0] instr_i,
  input  logic        fpu_enabled_i,
  output logic        valid_o,
  output logic        illegal_o,
  output logic [4:0]  rd_o,
  output logic [4:0]  rs1_o,
  output logic [4:0]  rs2_o,
  output logic [31:0] imm_o,
  output logic        gpr_we_o,
  output logic        fpr_we_o,
  output logic        mem_read_o,
  output logic        mem_write_o,
  output logic [1:0]  mem_size_o,   // 00=byte, 01=half, 10=word
  output logic        mem_signed_o,
  output logic        is_branch_o,
  output logic        is_jump_o,
  output logic        is_atomic_o,
  output logic        is_csr_o,
  output logic        is_priv_o,
  output logic        is_fpu_o,
  output logic [3:0]  exec_unit_o
);
  import ms32_isa_pkg::*;

  localparam logic [3:0] EU_ALU    = 4'd0;
  localparam logic [3:0] EU_SHIFT  = 4'd1;
  localparam logic [3:0] EU_MUL    = 4'd2;
  localparam logic [3:0] EU_DIV    = 4'd3;
  localparam logic [3:0] EU_BIT    = 4'd4;
  localparam logic [3:0] EU_DSP    = 4'd5;
  localparam logic [3:0] EU_BRANCH = 4'd6;
  localparam logic [3:0] EU_MEM    = 4'd7;
  localparam logic [3:0] EU_ATOMIC = 4'd8;
  localparam logic [3:0] EU_CSR    = 4'd9;
  localparam logic [3:0] EU_SYS    = 4'd10;
  localparam logic [3:0] EU_FPU    = 4'd11;

  // Zero-mux invariant register bit-slices
  wire [5:0]  opcode  = instr_i[31:26];
  wire [10:0] funct11 = instr_i[10:0];
  wire [5:0]  funct6  = instr_i[5:0];
  wire [3:0]  subop4  = instr_i[15:12];
  wire [8:0]  amo_op  = instr_i[10:2];

  assign rd_o  = instr_i[25:21];
  assign rs1_o = instr_i[20:16];
  assign rs2_o = instr_i[15:11];

  wire [31:0] imm_i_sext = {{16{instr_i[15]}}, instr_i[15:0]};
  wire [31:0] imm_i_zext = {16'b0, instr_i[15:0]};
  wire [31:0] imm_sb     = {{16{instr_i[25]}}, instr_i[25:21], instr_i[10:0]};
  wire [31:0] imm_u      = {instr_i[19:0], 12'b0};
  wire [31:0] imm_movhi  = {instr_i[15:0], 16'b0};
  wire [31:0] imm_j      = {{9{instr_i[20]}}, instr_i[20:0], 2'b00};

  always_comb begin
    valid_o      = 1'b0;
    illegal_o    = 1'b1;
    imm_o        = 32'b0;
    gpr_we_o     = 1'b0;
    fpr_we_o     = 1'b0;
    mem_read_o   = 1'b0;
    mem_write_o  = 1'b0;
    mem_size_o   = 2'b10;
    mem_signed_o = 1'b0;
    is_branch_o  = 1'b0;
    is_jump_o    = 1'b0;
    is_atomic_o  = 1'b0;
    is_csr_o     = 1'b0;
    is_priv_o    = 1'b0;
    is_fpu_o     = 1'b0;
    exec_unit_o  = EU_ALU;

    case (opcode)
      OP_ALU_R: begin
        exec_unit_o = (funct11 >= F11_SLL && funct11 <= F11_SRA) ? EU_SHIFT : EU_ALU;
        if (funct11 <= F11_SGEU) begin
          valid_o = 1'b1; illegal_o = 1'b0; gpr_we_o = (rd_o != 5'd0);
        end
      end
      OP_MULDIV_R: begin
        exec_unit_o = (funct11 >= F11_DIV) ? EU_DIV : EU_MUL;
        if (funct11 <= F11_REMU) begin
          valid_o = 1'b1; illegal_o = 1'b0; gpr_we_o = (rd_o != 5'd0);
        end
      end
      OP_BITMANIP_R: begin
        exec_unit_o = EU_BIT;
        if ((funct11 <= F11_ZEXT_H && rs2_o == 5'd0) || (funct11 >= F11_ROL && funct11 <= F11_BEXT)) begin
          valid_o = 1'b1; illegal_o = 1'b0; gpr_we_o = (rd_o != 5'd0);
        end
      end
      OP_DSP_R: begin
        exec_unit_o = EU_DSP;
        if (funct11 <= F11_DOT16 || (funct11 >= F11_MACC && funct11 <= F11_MTACCHI)) begin
          valid_o = 1'b1; illegal_o = 1'b0;
          gpr_we_o = (funct11 <= F11_DOT16 || funct11 == F11_MFACCLO || funct11 == F11_MFACCHI) && (rd_o != 5'd0);
        end
      end
      OP_SHIFT_I: begin
        exec_unit_o = EU_SHIFT;
        if ((funct6 <= F6_BEXTI && instr_i[10:6] == 5'd0) || funct6 == F6_BFEXTU || funct6 == F6_BFEXTS) begin
          valid_o = 1'b1; illegal_o = 1'b0; gpr_we_o = (rd_o != 5'd0);
        end
      end
      OP_MOVHI: begin
        if (rs1_o == 5'd0) begin
          valid_o = 1'b1; illegal_o = 1'b0; imm_o = imm_movhi; gpr_we_o = (rd_o != 5'd0);
        end
      end
      OP_ADDI, OP_SLTI, OP_SLTIU: begin
        valid_o = 1'b1; illegal_o = 1'b0; imm_o = imm_i_sext; gpr_we_o = (rd_o != 5'd0);
      end
      OP_ANDI, OP_ORI, OP_XORI: begin
        valid_o = 1'b1; illegal_o = 1'b0; imm_o = imm_i_zext; gpr_we_o = (rd_o != 5'd0);
      end
      OP_LUI, OP_AUIPC: begin
        if (instr_i[20] == 1'b0) begin
          valid_o = 1'b1; illegal_o = 1'b0; imm_o = imm_u; gpr_we_o = (rd_o != 5'd0);
        end
      end
      OP_LB, OP_LBU, OP_LH, OP_LHU, OP_LW: begin
        valid_o = 1'b1; illegal_o = 1'b0; exec_unit_o = EU_MEM;
        imm_o = imm_i_sext; mem_read_o = 1'b1; gpr_we_o = (rd_o != 5'd0);
        mem_signed_o = (opcode == OP_LB || opcode == OP_LH);
        mem_size_o   = (opcode == OP_LW) ? 2'b10 : ((opcode == OP_LH || opcode == OP_LHU) ? 2'b01 : 2'b00);
      end
      OP_SB, OP_SH, OP_SW: begin
        valid_o = 1'b1; illegal_o = 1'b0; exec_unit_o = EU_MEM;
        imm_o = imm_sb; mem_write_o = 1'b1;
        mem_size_o = (opcode == OP_SW) ? 2'b10 : ((opcode == OP_SH) ? 2'b01 : 2'b00);
      end
      OP_BEQ, OP_BNE, OP_BLT, OP_BGE, OP_BLTU, OP_BGEU: begin
        valid_o = 1'b1; illegal_o = 1'b0; exec_unit_o = EU_BRANCH;
        imm_o = {{14{imm_sb[15]}}, imm_sb[15:0], 2'b00}; is_branch_o = 1'b1;
      end
      OP_JAL: begin
        valid_o = 1'b1; illegal_o = 1'b0; exec_unit_o = EU_BRANCH;
        imm_o = imm_j; is_jump_o = 1'b1; gpr_we_o = (rd_o != 5'd0);
      end
      OP_JALR: begin
        valid_o = 1'b1; illegal_o = 1'b0; exec_unit_o = EU_BRANCH;
        imm_o = imm_i_sext; is_jump_o = 1'b1; gpr_we_o = (rd_o != 5'd0);
      end
      OP_ATOMIC_R: begin
        exec_unit_o = EU_ATOMIC; is_atomic_o = 1'b1;
        if (amo_op <= AMO_AMOMAXU_W && (amo_op != AMO_LR_W || rs2_o == 5'd0)) begin
          valid_o = 1'b1; illegal_o = 1'b0; gpr_we_o = (rd_o != 5'd0);
          mem_read_o = 1'b1; mem_write_o = (amo_op != AMO_LR_W);
        end
      end
      OP_CSR: begin
        exec_unit_o = EU_CSR; is_csr_o = 1'b1;
        if (subop4 <= CSR4_CSRRCI && subop4 != 4'h3) begin
          valid_o = 1'b1; illegal_o = 1'b0; gpr_we_o = (rd_o != 5'd0);
        end
      end
      OP_SYS: begin
        exec_unit_o = EU_SYS;
        if (instr_i[25:16] == 10'd0) begin
          if (subop4 == SYS4_ERET || subop4 == SYS4_WFI || subop4 == SYS4_MPU_INV || subop4 == SYS4_HALT) begin
            if (instr_i[11:0] == 12'd0) begin valid_o = 1'b1; illegal_o = 1'b0; is_priv_o = 1'b1; end
          end else if (subop4 == SYS4_FENCE || (subop4 == SYS4_FENCE_I && instr_i[11:0] == 12'd0)) begin
            valid_o = 1'b1; illegal_o = 1'b0;
          end
        end
      end
      OP_SYSCALL, OP_BREAK: begin
        exec_unit_o = EU_SYS;
        if (instr_i[25:16] == 10'd0) begin valid_o = 1'b1; illegal_o = 1'b0; imm_o = imm_i_zext; end
      end
      OP_FLW, OP_FSW, OP_FP_R: begin
        if (fpu_enabled_i) begin
          is_fpu_o = 1'b1; exec_unit_o = (opcode == OP_FP_R) ? EU_FPU : EU_MEM;
          if (opcode == OP_FLW) begin valid_o = 1'b1; illegal_o = 1'b0; mem_read_o = 1'b1; fpr_we_o = 1'b1; imm_o = imm_i_sext; end
          else if (opcode == OP_FSW) begin valid_o = 1'b1; illegal_o = 1'b0; mem_write_o = 1'b1; imm_o = imm_sb; end
          else if (funct11 <= F11_FSGNJX_S || (funct11 >= F11_FEQ_S && funct11 <= F11_FCLASS_S)) begin
            if ((funct11 != F11_FSQRT_S && funct11 < F11_FCVT_W_S) || rs2_o == 5'd0) begin
              valid_o = 1'b1; illegal_o = 1'b0;
              gpr_we_o = ((funct11 >= F11_FEQ_S && funct11 <= F11_FCVT_WU_S) || funct11 == F11_FMV_X_W || funct11 == F11_FCLASS_S) && (rd_o != 5'd0);
              fpr_we_o = !(funct11 >= F11_FEQ_S && funct11 <= F11_FCVT_WU_S) && (funct11 != F11_FMV_X_W) && (funct11 != F11_FCLASS_S);
            end
          end
        end
      end
      default: begin valid_o = 1'b0; illegal_o = 1'b1; end
    endcase
  end
endmodule

`endif // MS32_DECODER_REF_SV
