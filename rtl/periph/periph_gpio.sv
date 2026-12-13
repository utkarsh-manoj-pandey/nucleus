// =============================================================================
// Nucleus 32-bit CPU SoC - 32-bit GPIO Peripheral (0xF000_1000, IRQ3)
// 2-FF input synchronizer, bidirectional direction control, rising-edge IRQ
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef PERIPH_GPIO_SV
`define PERIPH_GPIO_SV

module periph_gpio (
  input  logic        clk_i,
  input  logic        rst_ni,

  // Register Bus Interface
  input  logic        req_i,
  input  logic        we_i,
  input  logic [7:0]  addr_off_i,
  input  logic [31:0] wdata_i,
  output logic        rvalid_o,
  output logic [31:0] rdata_o,

  // Physical Pins
  input  logic [31:0] gpio_in_i,
  output logic [31:0] gpio_out_o,
  output logic [31:0] gpio_oe_o,

  // Interrupt (IRQ3)
  output logic        irq_o
);

  logic [31:0] in_sync0_q, in_sync1_q, in_prev_q;
  logic [31:0] data_out_q, dir_q, irq_rise_q, irq_pend_q;

  wire [31:0] rising_edges = in_sync1_q & ~in_prev_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      in_sync0_q <= 32'd0;
      in_sync1_q <= 32'd0;
      in_prev_q  <= 32'd0;
      data_out_q <= 32'd0;
      dir_q      <= 32'd0;
      irq_rise_q <= 32'd0;
      irq_pend_q <= 32'd0;
      rvalid_o   <= 1'b0;
      rdata_o    <= 32'd0;
    end else begin
      in_sync0_q <= gpio_in_i;
      in_sync1_q <= in_sync0_q;
      in_prev_q  <= in_sync1_q;

      rvalid_o <= req_i;

      if (req_i && !we_i) begin
        case (addr_off_i)
          8'h00: rdata_o <= in_sync1_q;
          8'h04: rdata_o <= data_out_q;
          8'h08: rdata_o <= dir_q;
          8'h0C: rdata_o <= irq_rise_q;
          8'h10: rdata_o <= irq_pend_q;
          default: rdata_o <= 32'd0;
        endcase
      end

      // Capture rising edges & handle W1C on IRQ_PEND
      irq_pend_q <= (irq_pend_q & ~((req_i && we_i && (addr_off_i == 8'h10)) ? wdata_i : 32'd0))
                    | (rising_edges & irq_rise_q);

      if (req_i && we_i) begin
        case (addr_off_i)
          8'h04: data_out_q <= wdata_i;
          8'h08: dir_q      <= wdata_i;
          8'h0C: irq_rise_q <= wdata_i;
          default: ;
        endcase
      end
    end
  end

  assign gpio_out_o = data_out_q;
  assign gpio_oe_o  = dir_q;
  assign irq_o      = |(irq_pend_q & irq_rise_q);

endmodule

`endif // PERIPH_GPIO_SV
