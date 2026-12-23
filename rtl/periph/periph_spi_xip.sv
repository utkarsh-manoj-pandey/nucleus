// =============================================================================
// Nucleus 32-bit CPU SoC - SPI0 Master & 8 MB XIP Flash Reader
// MMIO: 0xF000_2000 (IRQ4) | Memory-Mapped XIP: 0x3000_0000 .. 0x307F_FFFF
// Supports Tang Primer 25K 64-Mbit (8 MB) SPI NOR Flash (0x03 Read Command)
// Streaming: after an XIP word the flash stays selected with SCK stopped. If the next word is
// the following address it costs 32 SCK cycles instead of 64. Any other access, and any MMIO
// write to this block, first deselects the flash for GAP_CYCLES.
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef PERIPH_SPI_XIP_SV
`define PERIPH_SPI_XIP_SV

module periph_spi_xip (
  input  logic        clk_i,
  input  logic        rst_ni,

  // MMIO Register Port (0xF000_2000)
  input  logic        mmio_req_i,
  input  logic        mmio_we_i,
  input  logic [7:0]  mmio_off_i,
  input  logic [31:0] mmio_wdata_i,
  output logic        mmio_rvalid_o,
  output logic [31:0] mmio_rdata_o,

  // Memory-Mapped XIP Flash Read Port (0x3000_0000)
  input  logic        xip_req_i,
  input  logic        xip_we_i,
  input  logic [23:0] xip_addr_i,
  output logic        xip_gnt_o,
  output logic        xip_rvalid_o,
  output logic [31:0] xip_rdata_o,
  output logic        xip_err_o,

  // Physical SPI Pins
  output logic        spi_sck_o,
  output logic        spi_mosi_o,
  input  logic        spi_miso_i,
  output logic [3:0]  spi_cs_no,

  // Interrupt (IRQ4)
  output logic        irq_o
);

  // CTRL: [0]=ENABLE, [1]=CPOL, [2]=CPHA, [3]=AUTO_CS, [8]=XIP_MODE
  logic [31:0] ctrl_q;
  logic [15:0] clk_div_q;
  logic [3:0]  cs_mask_q;
  logic [7:0]  rx_byte_q;
  logic        rx_valid_q;

  wire spi_enable = ctrl_q[0];
  wire spi_cpol   = ctrl_q[1];
  wire spi_cpha   = ctrl_q[2];
  wire spi_autocs = ctrl_q[3];
  wire xip_mode   = ctrl_q[8];

  localparam logic [2:0] GAP_CYCLES = 3'd4;      // CS high >= 50 ns up to 80 MHz

  typedef enum logic [2:0] {
    SPI_IDLE     = 3'd0,
    SPI_MMIO_XFR = 3'd1,
    SPI_XIP_CMD  = 3'd2,
    SPI_XIP_DATA = 3'd3,
    SPI_XIP_HOLD = 3'd4,   // word done, stream still open
    SPI_GAP      = 3'd5    // CS high between two transactions
  } spi_state_t;

  spi_state_t  state_q;
  logic [15:0] div_cnt_q;
  logic        sck_q;
  logic [5:0]  bit_cnt_q;
  logic [31:0] shreg_tx_q;
  logic [31:0] shreg_rx_q;
  logic        half_phase_q;
  logic [23:2] next_addr_q;       // word the open stream delivers next
  logic [2:0]  gap_q;
  logic        pend_xip_q, pend_mmio_q;   // transaction to start after the gap

  wire _unused_xip_lo = |xip_addr_i[1:0];

  assign xip_gnt_o = (state_q == SPI_IDLE) || (state_q == SPI_XIP_HOLD);
  wire   spi_ready = (state_q == SPI_IDLE) || (state_q == SPI_XIP_HOLD) || ((state_q == SPI_GAP) && !pend_xip_q && !pend_mmio_q);

  always_comb begin
    spi_cs_no = 4'b1111;
    if (state_q == SPI_XIP_CMD || state_q == SPI_XIP_DATA || state_q == SPI_XIP_HOLD) begin
      spi_cs_no = 4'b1110; // CS0 active low for XIP Flash
    end else if (state_q == SPI_GAP) begin
      spi_cs_no = 4'b1111;
    end else if (spi_autocs) begin
      spi_cs_no = (state_q == SPI_MMIO_XFR) ? ~cs_mask_q : 4'b1111;
    end else begin
      spi_cs_no = ~cs_mask_q;
    end
  end

  assign spi_sck_o  = ((state_q == SPI_IDLE) || (state_q == SPI_GAP)) ? spi_cpol : sck_q;
  assign spi_mosi_o = shreg_tx_q[31];

  wire [15:0] eff_div = (clk_div_q == 16'd0) ? 16'd0 : clk_div_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      ctrl_q         <= 32'h0000_0109; // ENABLE=1, AUTO_CS=1, XIP_MODE=1
      clk_div_q      <= 16'd1;
      cs_mask_q      <= 4'b0001;
      rx_byte_q      <= 8'd0;
      rx_valid_q     <= 1'b0;
      state_q        <= SPI_IDLE;
      div_cnt_q      <= 16'd0;
      sck_q          <= 1'b0;
      bit_cnt_q      <= 6'd0;
      shreg_tx_q     <= 32'd0;
      shreg_rx_q     <= 32'd0;
      half_phase_q   <= 1'b0;
      next_addr_q    <= '0;
      gap_q          <= 3'd0;
      pend_xip_q     <= 1'b0;
      pend_mmio_q    <= 1'b0;
      mmio_rvalid_o  <= 1'b0;
      mmio_rdata_o   <= 32'd0;
      xip_rvalid_o   <= 1'b0;
      xip_rdata_o    <= 32'd0;
      xip_err_o      <= 1'b0;
    end else begin
      mmio_rvalid_o <= mmio_req_i;
      xip_rvalid_o  <= 1'b0;
      xip_err_o     <= 1'b0;

      // MMIO Register interface
      if (mmio_req_i && !mmio_we_i) begin
        case (mmio_off_i)
          8'h00: mmio_rdata_o <= ctrl_q;
          8'h04: mmio_rdata_o <= {29'd0, rx_valid_q, spi_ready, !spi_ready};
          8'h08: mmio_rdata_o <= 32'd0;
          8'h0C: begin
            mmio_rdata_o <= {24'd0, rx_byte_q};
            rx_valid_q   <= 1'b0;
          end
          8'h10: mmio_rdata_o <= {16'd0, clk_div_q};
          8'h14: mmio_rdata_o <= {28'd0, cs_mask_q};
          default: mmio_rdata_o <= 32'd0;
        endcase
      end

      if (mmio_req_i && mmio_we_i) begin
        case (mmio_off_i)
          8'h00: ctrl_q    <= mmio_wdata_i;
          8'h10: clk_div_q <= mmio_wdata_i[15:0];
          8'h14: cs_mask_q <= mmio_wdata_i[3:0];
          default: ;
        endcase
      end

      // State Machine
      case (state_q)
        SPI_IDLE: begin
          sck_q        <= spi_cpol;
          half_phase_q <= 1'b0;
          if (mmio_req_i && mmio_we_i && (mmio_off_i == 8'h08) && spi_enable) begin
            state_q    <= SPI_MMIO_XFR;
            shreg_tx_q <= {mmio_wdata_i[7:0], 24'd0};
            shreg_rx_q <= 32'd0;
            bit_cnt_q  <= 6'd7;
            div_cnt_q  <= eff_div;
          end else if (xip_req_i) begin
            if (xip_we_i || !xip_mode) begin
              xip_rvalid_o <= 1'b1;
              xip_err_o    <= 1'b1;
            end else begin
              state_q        <= SPI_XIP_CMD;
              next_addr_q    <= xip_addr_i[23:2];
              shreg_tx_q     <= {8'h03, xip_addr_i[23:2], 2'b00}; // 0x03 Read + 24-bit word addr
              shreg_rx_q     <= 32'd0;
              bit_cnt_q      <= 6'd31;
              div_cnt_q      <= eff_div;
              sck_q          <= 1'b0;
            end
          end
        end

        SPI_MMIO_XFR: begin
          if (div_cnt_q != 16'd0) begin
            div_cnt_q <= div_cnt_q - 16'd1;
          end else begin
            div_cnt_q <= eff_div;
            sck_q     <= ~sck_q;
            if (!half_phase_q) begin
              half_phase_q <= 1'b1;
              if (!spi_cpha) begin
                shreg_rx_q <= {shreg_rx_q[30:0], spi_miso_i};
              end
            end else begin
              half_phase_q <= 1'b0;
              if (spi_cpha) begin
                shreg_rx_q <= {shreg_rx_q[30:0], spi_miso_i};
              end
              if (bit_cnt_q == 6'd0) begin
                rx_byte_q  <= spi_cpha ? {shreg_rx_q[6:0], spi_miso_i} : shreg_rx_q[7:0];
                rx_valid_q <= 1'b1;
                state_q    <= SPI_IDLE;
              end else begin
                shreg_tx_q <= {shreg_tx_q[30:0], 1'b0};
                bit_cnt_q  <= bit_cnt_q - 6'd1;
              end
            end
          end
        end

        SPI_XIP_CMD: begin
          if (div_cnt_q != 16'd0) begin
            div_cnt_q <= div_cnt_q - 16'd1;
          end else begin
            div_cnt_q <= eff_div;
            sck_q     <= ~sck_q;
            if (!half_phase_q) begin
              half_phase_q <= 1'b1;
            end else begin
              half_phase_q <= 1'b0;
              shreg_tx_q   <= {shreg_tx_q[30:0], 1'b0};
              if (bit_cnt_q == 6'd0) begin
                state_q        <= SPI_XIP_DATA;
                bit_cnt_q      <= 6'd31;
              end else begin
                bit_cnt_q <= bit_cnt_q - 6'd1;
              end
            end
          end
        end

        SPI_XIP_DATA: begin
          if (div_cnt_q != 16'd0) begin
            div_cnt_q <= div_cnt_q - 16'd1;
          end else begin
            div_cnt_q <= eff_div;
            sck_q     <= ~sck_q;
            if (!half_phase_q) begin
              half_phase_q <= 1'b1;
              shreg_rx_q   <= {shreg_rx_q[30:0], spi_miso_i};
            end else begin
              half_phase_q <= 1'b0;
              if (bit_cnt_q == 6'd0) begin
                // Little-endian reorder: byte0=[7:0], byte1=[15:8], byte2=[23:16], byte3=[31:24]
                xip_rdata_o  <= {shreg_rx_q[7:0], shreg_rx_q[15:8], shreg_rx_q[23:16], shreg_rx_q[31:24]};
                xip_rvalid_o <= 1'b1;
                next_addr_q  <= next_addr_q + 22'd1;
                state_q      <= SPI_XIP_HOLD;
              end else begin
                bit_cnt_q <= bit_cnt_q - 6'd1;
              end
            end
          end
        end

        SPI_XIP_HOLD: begin
          bit_cnt_q <= 6'd31;
          div_cnt_q <= eff_div;
          gap_q     <= GAP_CYCLES;
          if (mmio_req_i && mmio_we_i) begin
            state_q <= SPI_GAP;                             // registers may change CS or the mode
          end else if (xip_req_i) begin
            if (xip_we_i || !xip_mode) begin
              xip_rvalid_o <= 1'b1;
              xip_err_o    <= 1'b1;
            end else if ((xip_addr_i[23:2] == next_addr_q) && (next_addr_q != 22'd0)) begin
              state_q      <= SPI_XIP_DATA;                 // the stream continues
            end else begin
              pend_xip_q   <= 1'b1;
              next_addr_q  <= xip_addr_i[23:2];
              shreg_tx_q   <= {8'h03, xip_addr_i[23:2], 2'b00};
              state_q      <= SPI_GAP;
            end
          end
        end

        SPI_GAP: begin
          bit_cnt_q <= pend_xip_q ? 6'd31 : 6'd7;
          div_cnt_q <= eff_div;
          sck_q     <= pend_xip_q ? 1'b0 : spi_cpol;
          if (gap_q != 3'd0) begin
            gap_q <= gap_q - 3'd1;
          end else begin
            state_q     <= spi_state_t'(pend_xip_q ? SPI_XIP_CMD : pend_mmio_q ? SPI_MMIO_XFR : SPI_IDLE);
            pend_xip_q  <= 1'b0;
            pend_mmio_q <= 1'b0;
          end
        end

        default: state_q <= SPI_IDLE;
      endcase

      // A byte written while the stream is open or being closed is sent right after the gap
      if (mmio_req_i && mmio_we_i && (mmio_off_i == 8'h08) && spi_enable &&
          ((state_q == SPI_XIP_HOLD) || ((state_q == SPI_GAP) && !pend_xip_q && !pend_mmio_q && (gap_q != 3'd0)))) begin
        pend_mmio_q <= 1'b1;
        shreg_tx_q  <= {mmio_wdata_i[7:0], 24'd0};
        shreg_rx_q  <= 32'd0;
      end
    end
  end

  assign irq_o = rx_valid_q;

endmodule

`endif // PERIPH_SPI_XIP_SV
