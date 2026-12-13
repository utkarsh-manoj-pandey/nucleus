// =============================================================================
// Nucleus 32-bit CPU SoC - 32-bit 4-Channel Industrial Timer & PWM (0xF000_6000, IRQ9)
// Features:
//   - 16-bit clock prescaler, 32-bit up/center-aligned counter with auto-reload
//   - 4 independent compare channels (CCR0..CCR3) with polarity control
//   - Overflow + per-channel match sticky W1C flags driving IRQ9
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef PERIPH_TIMER_PWM_SV
`define PERIPH_TIMER_PWM_SV

module periph_timer_pwm (
  input  logic        clk_i,
  input  logic        rst_ni,

  // Register Bus Interface (0xF000_6000)
  input  logic        req_i,
  input  logic        we_i,
  input  logic [7:0]  addr_off_i,
  input  logic [31:0] wdata_i,
  output logic        rvalid_o,
  output logic [31:0] rdata_o,

  // 4-Channel PWM Outputs & Interrupt (IRQ9)
  output logic [3:0]  pwm_o,
  output logic        irq_o
);

  logic [31:0] ctrl_q, psc_q, cnt_q, arr_q;
  logic [31:0] ccr_q [0:3];
  logic        up_dir_q;
  logic [15:0] psc_cnt_q;
  logic        ovf_pend_q;
  logic [3:0]  cc_pend_q, cc_irq_en_q;

  wire       tim_en      = ctrl_q[0];
  wire       auto_reload = ctrl_q[1];
  wire       irq_ovf_en  = ctrl_q[2];
  wire       center_mode = ctrl_q[3];
  wire [3:0] ch_en       = ctrl_q[7:4];
  wire [3:0] ch_pol      = ctrl_q[11:8];

  always_comb begin
    for (int i = 0; i < 4; i++) begin
      logic raw_pwm;
      raw_pwm  = tim_en && ch_en[i] && (cnt_q < ccr_q[i]);
      pwm_o[i] = ch_pol[i] ? ~raw_pwm : raw_pwm;
    end
  end

  assign irq_o = (irq_ovf_en && ovf_pend_q) || (|(cc_pend_q & cc_irq_en_q));

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      ctrl_q      <= 32'h0000_0002; // AUTO_RELOAD=1 default
      psc_q       <= 32'd0;
      cnt_q       <= 32'd0;
      arr_q       <= 32'h0000_FFFF;
      for (int i = 0; i < 4; i++) ccr_q[i] <= 32'd0;
      up_dir_q    <= 1'b1;
      psc_cnt_q   <= 16'd0;
      ovf_pend_q  <= 1'b0;
      cc_pend_q   <= 4'd0;
      cc_irq_en_q <= 4'd0;
      rvalid_o    <= 1'b0;
      rdata_o     <= 32'd0;
    end else begin
      rvalid_o <= req_i;

      // MMIO Reads
      if (req_i && !we_i) begin
        case (addr_off_i)
          8'h00: rdata_o <= ctrl_q;
          8'h04: rdata_o <= psc_q;
          8'h08: rdata_o <= cnt_q;
          8'h0C: rdata_o <= arr_q;
          8'h10: rdata_o <= {27'd0, cc_pend_q, ovf_pend_q};
          8'h14: rdata_o <= ccr_q[0];
          8'h18: rdata_o <= ccr_q[1];
          8'h1C: rdata_o <= ccr_q[2];
          8'h20: rdata_o <= ccr_q[3];
          8'h24: rdata_o <= {28'd0, cc_irq_en_q};
          default: rdata_o <= 32'd0;
        endcase
      end

      // Timer Counting & Compare Matches
      if (tim_en) begin
        if (psc_cnt_q < psc_q[15:0]) begin
          psc_cnt_q <= psc_cnt_q + 16'd1;
        end else begin
          psc_cnt_q <= 16'd0;
          for (int i = 0; i < 4; i++) begin
            if (cnt_q == ccr_q[i] && ch_en[i]) begin
              cc_pend_q[i] <= 1'b1;
            end
          end

          if (!center_mode) begin
            if (cnt_q >= arr_q) begin
              ovf_pend_q <= 1'b1;
              cnt_q      <= 32'd0;
              if (!auto_reload) ctrl_q[0] <= 1'b0;
            end else begin
              cnt_q <= cnt_q + 32'd1;
            end
          end else begin
            if (up_dir_q) begin
              if (cnt_q >= arr_q) begin
                up_dir_q <= 1'b0;
                if (cnt_q != 32'd0) cnt_q <= cnt_q - 32'd1;
              end else begin
                cnt_q <= cnt_q + 32'd1;
              end
            end else begin
              if (cnt_q == 32'd0) begin
                ovf_pend_q <= 1'b1;
                up_dir_q   <= 1'b1;
                if (!auto_reload) ctrl_q[0] <= 1'b0;
                else if (arr_q != 32'd0) cnt_q <= 32'd1;
              end else begin
                cnt_q <= cnt_q - 32'd1;
              end
            end
          end
        end
      end else begin
        psc_cnt_q <= 16'd0;
      end

      // MMIO Writes (applied after tick updates so software writes take priority cleanly)
      if (req_i && we_i) begin
        case (addr_off_i)
          8'h00: ctrl_q      <= {20'd0, wdata_i[11:0]};
          8'h04: psc_q       <= {16'd0, wdata_i[15:0]};
          8'h08: cnt_q       <= wdata_i;
          8'h0C: arr_q       <= (wdata_i == 32'd0) ? 32'd1 : wdata_i;
          8'h10: begin
            if (wdata_i[0]) ovf_pend_q <= 1'b0;
            cc_pend_q <= cc_pend_q & ~wdata_i[4:1];
          end
          8'h14: ccr_q[0]    <= wdata_i;
          8'h18: ccr_q[1]    <= wdata_i;
          8'h1C: ccr_q[2]    <= wdata_i;
          8'h20: ccr_q[3]    <= wdata_i;
          8'h24: cc_irq_en_q <= wdata_i[3:0];
          default: ;
        endcase
      end
    end
  end

endmodule

`endif // PERIPH_TIMER_PWM_SV
