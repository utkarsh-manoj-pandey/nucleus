// =============================================================================
// Nucleus 32-bit CPU SoC - DMA0 Bus-Mastering Engine (0xF000_4000, IRQ6)
// High-speed word transfers across Flash/SDRAM/TCM/MMIO; invalidates LR/SC
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef PERIPH_DMA_SV
`define PERIPH_DMA_SV

module periph_dma (
  input  logic        clk_i,
  input  logic        rst_ni,

  // MMIO Slave Port (0xF000_4000)
  input  logic        req_i,
  input  logic        we_i,
  input  logic [7:0]  addr_off_i,
  input  logic [31:0] wdata_i,
  output logic        rvalid_o,
  output logic [31:0] rdata_o,

  // Bus Master Port into Nucleus Interconnect
  output logic        m_req_o,
  output logic [31:0] m_addr_o,
  output logic        m_we_o,
  output logic [3:0]  m_be_o,
  output logic [31:0] m_wdata_o,
  input  logic        m_gnt_i,
  input  logic        m_rvalid_i,
  input  logic [31:0] m_rdata_i,
  input  logic        m_err_i,

  // Interrupt (IRQ6)
  output logic        irq_o
);

  typedef enum logic [2:0] {
    DMA_IDLE   = 3'd0,
    DMA_RD_REQ = 3'd1,
    DMA_RD_RSP = 3'd2,
    DMA_WR_REQ = 3'd3,
    DMA_WR_RSP = 3'd4
  } dma_state_t;

  dma_state_t  state_q;
  logic [31:0] src_q, dst_q, len_q, ctrl_q, buf_q;
  logic        done_q, err_q;

  wire irq_en  = ctrl_q[1];
  wire inc_src = ctrl_q[2];
  wire inc_dst = ctrl_q[3];

  assign m_req_o   = (state_q == DMA_RD_REQ) || (state_q == DMA_WR_REQ);
  assign m_addr_o  = (state_q == DMA_WR_REQ) ? dst_q : src_q;
  assign m_we_o    = (state_q == DMA_WR_REQ);
  assign m_be_o    = 4'b1111;
  assign m_wdata_o = buf_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q  <= DMA_IDLE;
      src_q    <= 32'd0;
      dst_q    <= 32'd0;
      len_q    <= 32'd0;
      ctrl_q   <= 32'h0000_000C; // INC_SRC=1, INC_DST=1
      buf_q    <= 32'd0;
      done_q   <= 1'b0;
      err_q    <= 1'b0;
      rvalid_o <= 1'b0;
      rdata_o  <= 32'd0;
    end else begin
      rvalid_o <= req_i;

      if (req_i && !we_i) begin
        case (addr_off_i)
          8'h00: rdata_o <= src_q;
          8'h04: rdata_o <= dst_q;
          8'h08: rdata_o <= len_q;
          8'h0C: rdata_o <= ctrl_q;
          8'h10: rdata_o <= {29'd0, err_q, done_q, (state_q != DMA_IDLE)};
          default: rdata_o <= 32'd0;
        endcase
      end

      if (req_i && we_i) begin
        case (addr_off_i)
          8'h00: if (state_q == DMA_IDLE) src_q <= wdata_i;
          8'h04: if (state_q == DMA_IDLE) dst_q <= wdata_i;
          8'h08: if (state_q == DMA_IDLE) len_q <= wdata_i;
          8'h0C: begin
            ctrl_q <= {wdata_i[31:1], 1'b0};
            if (wdata_i[0] && (state_q == DMA_IDLE)) begin
              done_q <= 1'b0;
              err_q  <= 1'b0;
              if (len_q >= 32'd4) begin
                state_q <= DMA_RD_REQ;
              end else begin
                done_q <= 1'b1;
              end
            end
          end
          8'h10: begin
            if (wdata_i[1]) done_q <= 1'b0;
            if (wdata_i[2]) err_q  <= 1'b0;
          end
          default: ;
        endcase
      end

      case (state_q)
        DMA_RD_REQ: begin
          if (m_gnt_i) state_q <= DMA_RD_RSP;
        end
        DMA_RD_RSP: begin
          if (m_rvalid_i) begin
            if (m_err_i) begin
              err_q   <= 1'b1;
              state_q <= DMA_IDLE;
            end else begin
              buf_q   <= m_rdata_i;
              state_q <= DMA_WR_REQ;
            end
          end
        end
        DMA_WR_REQ: begin
          if (m_gnt_i) state_q <= DMA_WR_RSP;
        end
        DMA_WR_RSP: begin
          if (m_rvalid_i) begin
            if (m_err_i) begin
              err_q   <= 1'b1;
              state_q <= DMA_IDLE;
            end else begin
              if (inc_src) src_q <= src_q + 32'd4;
              if (inc_dst) dst_q <= dst_q + 32'd4;
              len_q <= len_q - 32'd4;
              if (len_q <= 32'd4) begin
                done_q  <= 1'b1;
                state_q <= DMA_IDLE;
              end else begin
                state_q <= DMA_RD_REQ;
              end
            end
          end
        end
        default: state_q <= DMA_IDLE;
      endcase
    end
  end

  assign irq_o = irq_en && (done_q || err_q);

endmodule

`endif // PERIPH_DMA_SV
