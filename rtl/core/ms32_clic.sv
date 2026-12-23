// =============================================================================
// Nucleus 32-bit CPU SoC - CLIC Priority Interrupt Arbiter & 64-Bit TIMECMP
// Supports 32 IRQ lines, 4-bit dynamic priorities, PRIO_THRESH, IRQ_SW, WFI
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef MS32_CLIC_SV
`define MS32_CLIC_SV

module ms32_clic (
  input  logic        clk_i,
  input  logic        rst_ni,

  // PSW interrupt state
  input  logic        psw_ie_i,
  input  logic [3:0]  psw_prio_thresh_i,

  input  logic        flush_i,            // PSW or CSR state is changing this cycle (any WB redirect)

  // External SoC peripheral interrupt lines (IRQ2..IRQ31; level-sensitive)
  input  logic [31:2] irq_ext_i,

  // CSR access port (0x030..0x035, 0x03A, 0x052..0x055)
  input  logic        csr_we_i,
  input  logic [11:0] csr_addr_i,   // WB-stage write address
  input  logic [31:0] csr_wdata_i,
  input  logic [11:0] csr_raddr_i,  // EX-stage read address
  output logic [31:0] csr_rdata_o,
  output logic        csr_hit_o,

  // Interrupt outputs to core WB stage
  output logic        irq_req_o,          // Active when PSW.IE && winning IRQ exists
  output logic        wfi_wake_o,         // Active when any enabled IRQ passes PRIO_THRESH (or IRQ pending)
  output logic [4:0]  irq_id_o,
  output logic [63:0] time_o
);
  import ms32_isa_pkg::*;

  logic [31:0] irq_en_q;
  logic        irq_sw_q;
  logic [31:0] irq_prio_q [0:3];
  logic [63:0] time_q;
  logic [63:0] timecmp_q;

  assign time_o = time_q;

  wire irq_timer = (time_q >= timecmp_q);
  wire [31:0] irq_pend_w = {irq_ext_i[31:2], irq_sw_q, irq_timer};
  wire [31:0] active_mask = irq_pend_w & irq_en_q;

  // ---- CSR State & 64-bit Deterministic Timer ----
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      irq_en_q      <= 32'h0000_0000;
      irq_sw_q      <= 1'b0;
      irq_prio_q[0] <= 32'h1111_1111;
      irq_prio_q[1] <= 32'h1111_1111;
      irq_prio_q[2] <= 32'h1111_1111;
      irq_prio_q[3] <= 32'h1111_1111;
      time_q        <= 64'd0;
      timecmp_q     <= 64'hFFFF_FFFF_FFFF_FFFF;
    end else begin
      time_q <= time_q + 64'd1;

      if (csr_we_i) begin
        case (csr_addr_i)
          CSR_IRQ_EN:    irq_en_q      <= csr_wdata_i;
          CSR_IRQ_PEND:  irq_sw_q      <= csr_wdata_i[1]; // Bit 1 = IRQ_SW writable
          CSR_IRQ_PRIO0: irq_prio_q[0] <= csr_wdata_i;
          CSR_IRQ_PRIO1: irq_prio_q[1] <= csr_wdata_i;
          CSR_IRQ_PRIO2: irq_prio_q[2] <= csr_wdata_i;
          CSR_IRQ_PRIO3: irq_prio_q[3] <= csr_wdata_i;
          CSR_TIMECMP:   timecmp_q[31:0]  <= csr_wdata_i;
          CSR_TIMECMPH:  timecmp_q[63:32] <= csr_wdata_i;
          default: ;
        endcase
      end
    end
  end

  // ---- Combinational CLIC Priority Encoder ----
  logic        best_valid;
  logic [4:0]  best_id;
  logic [3:0]  best_prio;
  logic [3:0]  cand_prio;
  int          irq_idx;

  always_comb begin
    best_valid = 1'b0;
    best_id    = 5'd0;
    best_prio  = 4'd0;
    cand_prio  = 4'd0;

    // Scan low-to-high so lowest ID wins ties cleanly when using strict '>'
    for (irq_idx = 0; irq_idx < 32; irq_idx++) begin
      if (active_mask[irq_idx]) begin
        cand_prio = irq_prio_q[irq_idx >> 3][(irq_idx & 7) * 4 +: 4];
        if (cand_prio > psw_prio_thresh_i) begin
          if (!best_valid || (cand_prio > best_prio)) begin
            best_valid = 1'b1;
            best_id    = irq_idx[4:0];
            best_prio  = cand_prio;
          end
        end
      end
    end
  end

  // The winner is registered, which takes the priority encoder out of the core's control path
  // at the cost of one cycle of latency. The cycle after a WB redirect still shows a verdict
  // computed from the old IRQ_EN / IRQ_PRIO / PRIO_THRESH / TIMECMP, so it is ignored.
  logic       win_valid_q, stale_q;
  logic [4:0] win_id_q;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      win_valid_q <= 1'b0;
      win_id_q    <= 5'd0;
      stale_q     <= 1'b0;
    end else begin
      win_valid_q <= best_valid;
      win_id_q    <= best_id;
      stale_q     <= flush_i || csr_we_i;
    end
  end

  assign irq_req_o  = psw_ie_i && win_valid_q && !stale_q;
  assign wfi_wake_o = win_valid_q && !stale_q;
  assign irq_id_o   = win_id_q;

  wire [31:0] irq_ack_val = win_valid_q ? {27'd0, win_id_q} : 32'hFFFF_FFFF;

  always_comb begin
    csr_hit_o   = 1'b1;
    csr_rdata_o = 32'h0000_0000;
    case (csr_raddr_i)
      CSR_IRQ_EN:    csr_rdata_o = irq_en_q;
      CSR_IRQ_PEND:  csr_rdata_o = irq_pend_w;
      CSR_IRQ_PRIO0: csr_rdata_o = irq_prio_q[0];
      CSR_IRQ_PRIO1: csr_rdata_o = irq_prio_q[1];
      CSR_IRQ_PRIO2: csr_rdata_o = irq_prio_q[2];
      CSR_IRQ_PRIO3: csr_rdata_o = irq_prio_q[3];
      CSR_IRQ_ACK:   csr_rdata_o = irq_ack_val;
      CSR_TIME:      csr_rdata_o = time_q[31:0];
      CSR_TIMEH:     csr_rdata_o = time_q[63:32];
      CSR_TIMECMP:   csr_rdata_o = timecmp_q[31:0];
      CSR_TIMECMPH:  csr_rdata_o = timecmp_q[63:32];
      default:       csr_hit_o   = 1'b0;
    endcase
  end

endmodule

`endif // MS32_CLIC_SV
