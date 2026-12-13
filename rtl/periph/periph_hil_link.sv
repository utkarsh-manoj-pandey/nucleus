// =============================================================================
// Nucleus 32-bit CPU SoC - Dual-Board Tang Primer 25K PMOD HIL_LINK
// MMIO: 0xF000_8000 (IRQ7)
// Transfers 32-bit packets across crossed PMOD 4-bit nibble link with CDC sync
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef PERIPH_HIL_LINK_SV
`define PERIPH_HIL_LINK_SV

module periph_hil_link (
  input  logic        clk_i,
  input  logic        rst_ni,

  // Register Bus Interface
  input  logic        req_i,
  input  logic        we_i,
  input  logic [7:0]  addr_off_i,
  input  logic [31:0] wdata_i,
  output logic        rvalid_o,
  output logic [31:0] rdata_o,

  // Physical PMOD Signals (to/from peer Tang Primer 25K board)
  output logic        hil_tx_clk_o,
  output logic [3:0]  hil_tx_data_o,
  output logic        hil_tx_valid_o,
  input  logic        hil_rx_clk_i,
  input  logic [3:0]  hil_rx_data_i,
  input  logic        hil_rx_valid_i,

  // Interrupt (IRQ7)
  output logic        irq_o
);

  logic [31:0] tx_fifo [0:15];
  logic [31:0] rx_fifo [0:15];
  logic [3:0]  tx_wr_q, tx_rd_q;
  logic [4:0]  tx_cnt_q;
  logic [3:0]  rx_wr_q, rx_rd_q;
  logic [4:0]  rx_cnt_q;

  logic [31:0] ctrl_q, seq_num_q, rx_pkt_cnt_q, err_cnt_q;
  logic        rx_overrun_q;
  wire loopback_en = ctrl_q[0];
  wire rx_irq_en   = ctrl_q[1];

  wire tx_full  = (tx_cnt_q == 5'd16);
  wire tx_empty = (tx_cnt_q == 5'd0);
  wire rx_full  = (rx_cnt_q == 5'd16);
  wire rx_empty = (rx_cnt_q == 5'd0);

  // TX 8-nibble Serializer (forwarded clock sys_clk/4)
  logic        tx_busy_q;
  logic [2:0]  tx_nib_idx_q;
  logic [1:0]  tx_clk_div_q;
  logic [31:0] tx_shreg_q;
  logic        tx_clk_out_q, tx_valid_out_q;

  // RX 2-FF CDC Synchronizer & 8-nibble Deserializer
  logic [2:0]  rx_clk_sync_q;
  logic [1:0]  rx_val_sync_q;
  logic [3:0]  rx_dat_sync0_q, rx_dat_sync1_q;
  logic [2:0]  rx_nib_idx_q;
  logic [31:0] rx_shreg_q;
  logic [15:0] link_up_cnt_q;
  wire         _unused_rx_shreg_lo = |rx_shreg_q[3:0];

  assign hil_tx_clk_o   = tx_clk_out_q;
  assign hil_tx_data_o  = tx_shreg_q[3:0];
  assign hil_tx_valid_o = tx_valid_out_q;

  wire bus_wr_tx = req_i && we_i  && (addr_off_i == 8'h00);
  wire bus_rd_rx = req_i && !we_i && (addr_off_i == 8'h04);

  wire tx_push = bus_wr_tx && !loopback_en && !tx_full;
  wire tx_pop  = !tx_busy_q && !tx_empty;

  wire rx_clk_rise = (rx_clk_sync_q[2:1] == 2'b01);
  wire rx_pkt_done_ext = rx_clk_rise && rx_val_sync_q[1] && (rx_nib_idx_q == 3'd7);
  wire rx_pkt_loopback = bus_wr_tx && loopback_en;

  wire rx_push = (rx_pkt_loopback || rx_pkt_done_ext) && !rx_full;
  wire rx_pop  = bus_rd_rx && !rx_empty;

  wire [31:0] rx_push_word = rx_pkt_loopback ? wdata_i : {rx_dat_sync1_q, rx_shreg_q[31:4]};

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      tx_wr_q        <= 4'd0;
      tx_rd_q        <= 4'd0;
      tx_cnt_q       <= 5'd0;
      rx_wr_q        <= 4'd0;
      rx_rd_q        <= 4'd0;
      rx_cnt_q       <= 5'd0;
      ctrl_q         <= 32'h0000_0002; // RX_IRQ_EN=1 default
      seq_num_q      <= 32'd0;
      rx_pkt_cnt_q   <= 32'd0;
      err_cnt_q      <= 32'd0;
      rx_overrun_q   <= 1'b0;
      tx_busy_q      <= 1'b0;
      tx_nib_idx_q   <= 3'd0;
      tx_clk_div_q   <= 2'd0;
      tx_shreg_q     <= 32'd0;
      tx_clk_out_q   <= 1'b0;
      tx_valid_out_q <= 1'b0;
      rx_clk_sync_q  <= 3'd0;
      rx_val_sync_q  <= 2'd0;
      rx_dat_sync0_q <= 4'd0;
      rx_dat_sync1_q <= 4'd0;
      rx_nib_idx_q   <= 3'd0;
      rx_shreg_q     <= 32'd0;
      link_up_cnt_q  <= 16'd0;
      rvalid_o       <= 1'b0;
      rdata_o        <= 32'd0;
    end else begin
      rvalid_o <= req_i;

      if (req_i && !we_i) begin
        case (addr_off_i)
          8'h00: rdata_o <= 32'd0;
          8'h04: rdata_o <= rx_empty ? 32'd0 : rx_fifo[rx_rd_q];
          8'h08: rdata_o <= {23'd0, rx_overrun_q, rx_cnt_q[3:0], 1'b0, (loopback_en || (link_up_cnt_q != 16'd0)), !rx_empty, !tx_full};
          8'h0C: rdata_o <= ctrl_q;
          8'h10: rdata_o <= seq_num_q;
          8'h14: rdata_o <= rx_pkt_cnt_q;
          8'h18: rdata_o <= err_cnt_q;
          default: rdata_o <= 32'd0;
        endcase
      end

      if (req_i && we_i && (addr_off_i == 8'h08) && wdata_i[8]) begin
        rx_overrun_q <= 1'b0;
      end
      if (req_i && we_i && (addr_off_i == 8'h0C)) begin
        ctrl_q <= wdata_i;
      end

      // TX FIFO
      if (tx_push) begin
        tx_fifo[tx_wr_q] <= wdata_i;
        tx_wr_q          <= tx_wr_q + 4'd1;
      end
      if (tx_pop) begin
        tx_rd_q <= tx_rd_q + 4'd1;
      end
      if (tx_push && !tx_pop)      tx_cnt_q <= tx_cnt_q + 5'd1;
      else if (!tx_push && tx_pop) tx_cnt_q <= tx_cnt_q - 5'd1;

      // TX Serializer (nibble valid while clk toggles 0 -> 1 per nibble)
      if (!tx_busy_q) begin
        tx_clk_out_q   <= 1'b0;
        tx_valid_out_q <= 1'b0;
        if (!tx_empty) begin
          tx_busy_q      <= 1'b1;
          tx_shreg_q     <= tx_fifo[tx_rd_q];
          tx_nib_idx_q   <= 3'd0;
          tx_clk_div_q   <= 2'd0;
          tx_valid_out_q <= 1'b1;
          seq_num_q      <= seq_num_q + 32'd1;
        end
      end else begin
        tx_clk_div_q <= tx_clk_div_q + 2'd1;
        if (tx_clk_div_q == 2'd1) begin
          tx_clk_out_q <= 1'b1;
        end else if (tx_clk_div_q == 2'd3) begin
          tx_clk_out_q <= 1'b0;
          if (tx_nib_idx_q == 3'd7) begin
            tx_busy_q      <= 1'b0;
            tx_valid_out_q <= 1'b0;
          end else begin
            tx_shreg_q   <= {4'd0, tx_shreg_q[31:4]};
            tx_nib_idx_q <= tx_nib_idx_q + 3'd1;
          end
        end
      end

      // RX Synchronizer & Deserializer
      rx_clk_sync_q  <= {rx_clk_sync_q[1:0], hil_rx_clk_i};
      rx_val_sync_q  <= {rx_val_sync_q[0], hil_rx_valid_i};
      rx_dat_sync0_q <= hil_rx_data_i;
      rx_dat_sync1_q <= rx_dat_sync0_q;

      if (rx_val_sync_q[1]) begin
        link_up_cnt_q <= 16'hFFFF;
      end else if (link_up_cnt_q != 16'd0) begin
        link_up_cnt_q <= link_up_cnt_q - 16'd1;
      end

      if (!rx_val_sync_q[1]) begin
        rx_nib_idx_q <= 3'd0;
      end else if (rx_clk_rise) begin
        rx_shreg_q <= {rx_dat_sync1_q, rx_shreg_q[31:4]};
        if (rx_nib_idx_q == 3'd7) begin
          rx_nib_idx_q <= 3'd0;
        end else begin
          rx_nib_idx_q <= rx_nib_idx_q + 3'd1;
        end
      end

      // RX FIFO
      if (rx_pkt_loopback || rx_pkt_done_ext) begin
        if (!rx_full) begin
          rx_fifo[rx_wr_q] <= rx_push_word;
          rx_wr_q          <= rx_wr_q + 4'd1;
          rx_pkt_cnt_q     <= rx_pkt_cnt_q + 32'd1;
        end else begin
          rx_overrun_q <= 1'b1;
          err_cnt_q    <= err_cnt_q + 32'd1;
        end
      end
      if (rx_pop) begin
        rx_rd_q <= rx_rd_q + 4'd1;
      end
      if (rx_push && !rx_pop)      rx_cnt_q <= rx_cnt_q + 5'd1;
      else if (!rx_push && rx_pop) rx_cnt_q <= rx_cnt_q - 5'd1;
    end
  end

  assign irq_o = rx_irq_en && !rx_empty;

endmodule

`endif // PERIPH_HIL_LINK_SV
