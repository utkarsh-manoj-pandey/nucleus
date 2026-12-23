// =============================================================================
// Nucleus 32-bit CPU SoC - FPGA-Agnostic AMBA AXI4-Lite Master Bridge
// Enables seamless drop-in on Xilinx Vivado, Zynq, Intel Platform Designer & Gowin
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef NUCLEUS_AXI4LITE_BRIDGE_SV
`define NUCLEUS_AXI4LITE_BRIDGE_SV

module nucleus_axi4lite_bridge (
  input  logic        clk_i,
  input  logic        rst_ni,

  // Native Nucleus Bus Port
  input  logic        req_valid_i,
  output logic        req_ready_o,
  input  logic [31:0] addr_i,
  input  logic        we_i,
  input  logic [3:0]  be_i,
  input  logic [31:0] wdata_i,
  input  logic        abort_i,       // the interconnect gave up on the pending transfer
  output logic        rsp_valid_o,
  output logic [31:0] rsp_rdata_o,
  output logic        rsp_err_o,

  // Standard AMBA AXI4-Lite Master Interface
  output logic        m_axi_awvalid_o,
  input  logic        m_axi_awready_i,
  output logic [31:0] m_axi_awaddr_o,
  output logic [2:0]  m_axi_awprot_o,

  output logic        m_axi_wvalid_o,
  input  logic        m_axi_wready_i,
  output logic [31:0] m_axi_wdata_o,
  output logic [3:0]  m_axi_wstrb_o,

  input  logic        m_axi_bvalid_i,
  output logic        m_axi_bready_o,
  input  logic [1:0]  m_axi_bresp_i,

  output logic        m_axi_arvalid_o,
  input  logic        m_axi_arready_i,
  output logic [31:0] m_axi_araddr_o,
  output logic [2:0]  m_axi_arprot_o,

  input  logic        m_axi_rvalid_i,
  output logic        m_axi_rready_o,
  input  logic [31:0] m_axi_rdata_i,
  input  logic [1:0]  m_axi_rresp_i
);

  typedef enum logic [2:0] {
    AXI_IDLE   = 3'd0,
    AXI_WR_HS  = 3'd1,
    AXI_WR_RSP = 3'd2,
    AXI_RD_HS  = 3'd3,
    AXI_RD_RSP = 3'd4
  } axi_state_t;

  axi_state_t  state_q;
  logic [31:0] addr_q, wdata_q;
  logic [3:0]  be_q;
  logic        aw_done_q, w_done_q;
  // AXI does not allow a master to withdraw a transfer. After an abort the bridge stays busy
  // (req_ready_o = 0, so the interconnect fails new accesses at once) until the slave finally
  // answers, and that late response is dropped.
  logic        aborted_q;

  assign req_ready_o = (state_q == AXI_IDLE);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q     <= AXI_IDLE;
      addr_q      <= 32'd0;
      wdata_q     <= 32'd0;
      be_q        <= 4'd0;
      aw_done_q   <= 1'b0;
      w_done_q    <= 1'b0;
      aborted_q   <= 1'b0;
      rsp_valid_o <= 1'b0;
      rsp_rdata_o <= 32'd0;
      rsp_err_o   <= 1'b0;
    end else begin
      rsp_valid_o <= 1'b0;
      rsp_err_o   <= 1'b0;
      if (state_q == AXI_IDLE) aborted_q <= 1'b0;
      else if (abort_i)        aborted_q <= 1'b1;

      case (state_q)
        AXI_IDLE: begin
          if (req_valid_i) begin
            addr_q    <= addr_i;
            wdata_q   <= wdata_i;
            be_q      <= be_i;
            aw_done_q <= 1'b0;
            w_done_q  <= 1'b0;
            state_q   <= we_i ? AXI_WR_HS : AXI_RD_HS;
          end
        end

        AXI_WR_HS: begin
          if (m_axi_awvalid_o && m_axi_awready_i) aw_done_q <= 1'b1;
          if (m_axi_wvalid_o  && m_axi_wready_i)  w_done_q  <= 1'b1;
          if ((aw_done_q || (m_axi_awvalid_o && m_axi_awready_i)) &&
              (w_done_q  || (m_axi_wvalid_o  && m_axi_wready_i))) begin
            state_q <= AXI_WR_RSP;
          end
        end

        AXI_WR_RSP: begin
          if (m_axi_bvalid_i) begin
            state_q     <= AXI_IDLE;
            rsp_valid_o <= !(aborted_q || abort_i);
            rsp_err_o   <= (m_axi_bresp_i != 2'b00);
          end
        end

        AXI_RD_HS: begin
          if (m_axi_arvalid_o && m_axi_arready_i) begin
            state_q <= AXI_RD_RSP;
          end
        end

        AXI_RD_RSP: begin
          if (m_axi_rvalid_i) begin
            state_q     <= AXI_IDLE;
            rsp_valid_o <= !(aborted_q || abort_i);
            rsp_rdata_o <= m_axi_rdata_i;
            rsp_err_o   <= (m_axi_rresp_i != 2'b00);
          end
        end

        default: state_q <= AXI_IDLE;
      endcase
    end
  end

  assign m_axi_awvalid_o = (state_q == AXI_WR_HS) && !aw_done_q;
  assign m_axi_awaddr_o  = addr_q;
  assign m_axi_awprot_o  = 3'b000;

  assign m_axi_wvalid_o  = (state_q == AXI_WR_HS) && !w_done_q;
  assign m_axi_wdata_o   = wdata_q;
  assign m_axi_wstrb_o   = be_q;

  assign m_axi_bready_o  = (state_q == AXI_WR_RSP);

  assign m_axi_arvalid_o = (state_q == AXI_RD_HS);
  assign m_axi_araddr_o  = addr_q;
  assign m_axi_arprot_o  = 3'b000;

  assign m_axi_rready_o  = (state_q == AXI_RD_RSP);

endmodule

`endif // NUCLEUS_AXI4LITE_BRIDGE_SV
