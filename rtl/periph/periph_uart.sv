// =============================================================================
// Nucleus 32-bit CPU SoC - UART0 Peripheral (0xF000_0000, IRQ2)
// 16-deep TX/RX FIFOs, programmable BAUD_DIV, 8N1 serial engine, SIM fast-print
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef PERIPH_UART_SV
`define PERIPH_UART_SV

module periph_uart #(
  parameter int unsigned CLK_FREQ_HZ   = 50_000_000,
  parameter int unsigned DEFAULT_BAUD  = 115_200,
  parameter bit          SIM_FAST_UART = 1'b0
) (
  input  logic        clk_i,
  input  logic        rst_ni,

  // Register Bus Interface (word offsets 0x00..0x10)
  input  logic        req_i,
  input  logic        we_i,
  input  logic [7:0]  addr_off_i,
  input  logic [31:0] wdata_i,
  output logic        rvalid_o,
  output logic [31:0] rdata_o,

  // Serial Pins
  output logic        uart_tx_o,
  input  logic        uart_rx_i,

  // Debug link sharing the serial pins (tie the inputs to 0 when unused)
  input  logic        tx_hold_i,       // do not start another character
  output logic        tx_busy_o,       // a character is on the line
  input  logic        rx_inject_i,     // debugger console input: push one byte into the RX FIFO
  input  logic [7:0]  rx_inject_data_i,

  // Interrupt (IRQ2)
  output logic        irq_o
);

  localparam logic [15:0] INIT_BAUD_DIV = 16'(CLK_FREQ_HZ / DEFAULT_BAUD);

  // 16-deep TX & RX FIFOs
  logic [7:0] tx_fifo [0:15];
  logic [7:0] rx_fifo [0:15];
  logic [3:0] tx_wr_ptr_q, tx_rd_ptr_q;
  logic [4:0] tx_cnt_q;
  logic [3:0] rx_wr_ptr_q, rx_rd_ptr_q;
  logic [4:0] rx_cnt_q;

  logic [15:0] baud_div_q;
  logic [2:0]  irq_ctrl_q; // [0]=RX_IRQ_EN, [1]=TX_EMPTY_IRQ_EN, [2]=LOOPBACK_EN
  logic        rx_overrun_q;

  wire _unused_uart_wdata = |wdata_i[31:16];
  wire loopback_en = irq_ctrl_q[2];
  wire uart_rx_mux = loopback_en ? uart_tx_o : uart_rx_i;

  wire tx_full  = (tx_cnt_q == 5'd16);
  wire tx_empty = (tx_cnt_q == 5'd0);
  wire rx_full  = (rx_cnt_q == 5'd16);
  wire rx_empty = (rx_cnt_q == 5'd0);

  // TX Shift Engine (8N1)
  logic        tx_busy_q;
  logic [3:0]  tx_bit_idx_q;
  logic [9:0]  tx_shift_q;
  logic [15:0] tx_baud_cnt_q;

  // RX Shift Engine (2-FF synchronizer + 8N1 mid-bit sampling)
  logic [2:0]  rx_sync_q;
  logic        rx_busy_q;
  logic [3:0]  rx_bit_idx_q;
  logic [7:0]  rx_shift_q;
  logic [15:0] rx_baud_cnt_q;

  assign uart_tx_o = tx_busy_q ? tx_shift_q[0] : 1'b1;
  assign tx_busy_o = tx_busy_q;

  wire bus_wr_tx  = req_i && we_i  && (addr_off_i == 8'h00);
  wire bus_rd_rx  = req_i && !we_i && (addr_off_i == 8'h04);
  wire bus_wr_sts = req_i && we_i  && (addr_off_i == 8'h08);
  wire bus_wr_div = req_i && we_i  && (addr_off_i == 8'h0C);
  wire bus_wr_iqc = req_i && we_i  && (addr_off_i == 8'h10);

  wire tx_fifo_push = bus_wr_tx && !tx_full && !SIM_FAST_UART;
  logic tx_fifo_pop;
  logic rx_fifo_push;
  wire  rx_fifo_pop = bus_rd_rx && !rx_empty;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      tx_wr_ptr_q   <= 4'd0;
      tx_rd_ptr_q   <= 4'd0;
      tx_cnt_q      <= 5'd0;
      rx_wr_ptr_q   <= 4'd0;
      rx_rd_ptr_q   <= 4'd0;
      rx_cnt_q      <= 5'd0;
      baud_div_q    <= (INIT_BAUD_DIV == 16'd0) ? 16'd1 : INIT_BAUD_DIV;
      irq_ctrl_q    <= 3'b000;
      rx_overrun_q  <= 1'b0;
      tx_busy_q     <= 1'b0;
      tx_bit_idx_q  <= 4'd0;
      tx_shift_q    <= 10'h3FF;
      tx_baud_cnt_q <= 16'd0;
      rx_sync_q     <= 3'b111;
      rx_busy_q     <= 1'b0;
      rx_bit_idx_q  <= 4'd0;
      rx_shift_q    <= 8'd0;
      rx_baud_cnt_q <= 16'd0;
      rvalid_o      <= 1'b0;
      rdata_o       <= 32'd0;
    end else begin
      rvalid_o <= req_i;

      // Register reads
      if (req_i && !we_i) begin
        case (addr_off_i)
          8'h00: rdata_o <= 32'd0;
          8'h04: rdata_o <= rx_empty ? 32'd0 : {24'd0, rx_fifo[rx_rd_ptr_q]};
          8'h08: rdata_o <= {28'd0, rx_overrun_q, (!tx_busy_q && tx_empty), !rx_empty, !tx_full};
          8'h0C: rdata_o <= {16'd0, baud_div_q};
          8'h10: rdata_o <= {29'd0, irq_ctrl_q};
          8'h14: rdata_o <= {19'd0, rx_cnt_q, 3'd0, tx_cnt_q};
          default: rdata_o <= 32'd0;
        endcase
      end

      // Config writes
      if (bus_wr_div) baud_div_q <= (wdata_i[15:0] == 16'd0) ? 16'd1 : wdata_i[15:0];
      if (bus_wr_iqc) irq_ctrl_q <= wdata_i[2:0];
      if (bus_wr_sts && wdata_i[3]) rx_overrun_q <= 1'b0;

`ifndef SYNTHESIS
      if (bus_wr_tx && SIM_FAST_UART) begin
        $write("%c", wdata_i[7:0]);
      end
`endif

      // TX FIFO management
      if (tx_fifo_push) begin
        tx_fifo[tx_wr_ptr_q] <= wdata_i[7:0];
        tx_wr_ptr_q          <= tx_wr_ptr_q + 4'd1;
      end
      if (tx_fifo_pop) begin
        tx_rd_ptr_q <= tx_rd_ptr_q + 4'd1;
      end
      if (tx_fifo_push && !tx_fifo_pop) begin
        tx_cnt_q <= tx_cnt_q + 5'd1;
      end else if (!tx_fifo_push && tx_fifo_pop) begin
        tx_cnt_q <= tx_cnt_q - 5'd1;
      end

      // TX Shift FSM
      if (!tx_busy_q) begin
        if (tx_fifo_pop) begin
          tx_busy_q     <= 1'b1;
          tx_shift_q    <= {1'b1, tx_fifo[tx_rd_ptr_q], 1'b0}; // Stop, D[7:0], Start
          tx_bit_idx_q  <= 4'd9;
          tx_baud_cnt_q <= baud_div_q - 16'd1;
        end
      end else begin
        if (tx_baud_cnt_q == 16'd0) begin
          tx_baud_cnt_q <= baud_div_q - 16'd1;
          tx_shift_q    <= {1'b1, tx_shift_q[9:1]};
          if (tx_bit_idx_q == 4'd0) begin
            tx_busy_q <= 1'b0;
          end else begin
            tx_bit_idx_q <= tx_bit_idx_q - 4'd1;
          end
        end else begin
          tx_baud_cnt_q <= tx_baud_cnt_q - 16'd1;
        end
      end

      // RX Synchronizer & Shift FSM (supports internal BIST loopback via CTRL[2])
      rx_sync_q <= {rx_sync_q[1:0], uart_rx_mux};
      if (!rx_busy_q) begin
        if (rx_sync_q[2:1] == 2'b10) begin
          rx_busy_q     <= 1'b1;
          rx_bit_idx_q  <= 4'd0;
          rx_baud_cnt_q <= {1'b0, baud_div_q[15:1]}; // Half-bit offset
        end
      end else begin
        if (rx_baud_cnt_q == 16'd0) begin
          rx_baud_cnt_q <= baud_div_q - 16'd1;
          if (rx_bit_idx_q == 4'd0) begin
            // Confirm start bit still low
            if (rx_sync_q[2] == 1'b0) begin
              rx_bit_idx_q <= 4'd1;
            end else begin
              rx_busy_q <= 1'b0;
            end
          end else if (rx_bit_idx_q <= 4'd8) begin
            rx_shift_q   <= {rx_sync_q[2], rx_shift_q[7:1]};
            rx_bit_idx_q <= rx_bit_idx_q + 4'd1;
          end else begin
            // Stop bit reached
            rx_busy_q <= 1'b0;
          end
        end else begin
          rx_baud_cnt_q <= rx_baud_cnt_q - 16'd1;
        end
      end

      // RX FIFO management
      if (rx_fifo_push) begin
        if (!rx_full) begin
          rx_fifo[rx_wr_ptr_q] <= rx_inject_i ? rx_inject_data_i : rx_shift_q;
          rx_wr_ptr_q          <= rx_wr_ptr_q + 4'd1;
        end else begin
          rx_overrun_q <= 1'b1;
        end
      end
      if (rx_fifo_pop) begin
        rx_rd_ptr_q <= rx_rd_ptr_q + 4'd1;
      end
      if ((rx_fifo_push && !rx_full) && !rx_fifo_pop) begin
        rx_cnt_q <= rx_cnt_q + 5'd1;
      end else if (!(rx_fifo_push && !rx_full) && rx_fifo_pop) begin
        rx_cnt_q <= rx_cnt_q - 5'd1;
      end
    end
  end

  assign tx_fifo_pop  = !tx_busy_q && !tx_empty && !tx_hold_i;
  assign rx_fifo_push = rx_inject_i || (rx_busy_q && (rx_baud_cnt_q == 16'd0) && (rx_bit_idx_q == 4'd9) && (rx_sync_q[2] == 1'b1));

  assign irq_o = (irq_ctrl_q[0] && !rx_empty) || (irq_ctrl_q[1] && tx_empty);

endmodule

`endif // PERIPH_UART_SV
