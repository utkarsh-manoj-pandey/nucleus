// =============================================================================
// Nucleus 32-bit CPU SoC - I2C0 Master Peripheral (0xF000_3000, IRQ5)
// Open-drain SCL/SDA state machine supporting START, STOP, WRITE, READ, ACK
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef PERIPH_I2C_SV
`define PERIPH_I2C_SV

module periph_i2c (
  input  logic        clk_i,
  input  logic        rst_ni,

  // Register Bus Interface
  input  logic        req_i,
  input  logic        we_i,
  input  logic [7:0]  addr_off_i,
  input  logic [31:0] wdata_i,
  output logic        rvalid_o,
  output logic [31:0] rdata_o,

  // Open-drain I2C pins
  input  logic        i2c_scl_i,
  output logic        i2c_scl_o,
  output logic        i2c_scl_oen_o,
  input  logic        i2c_sda_i,
  output logic        i2c_sda_o,
  output logic        i2c_sda_oen_o,

  // Interrupt (IRQ5)
  output logic        irq_o
);

  typedef enum logic [2:0] {
    I2C_IDLE  = 3'd0,
    I2C_START = 3'd1,
    I2C_BIT   = 3'd2,
    I2C_ACK   = 3'd3,
    I2C_STOP  = 3'd4
  } i2c_state_t;

  i2c_state_t  state_q;
  logic [15:0] clk_div_q, div_cnt_q;
  logic [1:0]  phase_q;
  logic [2:0]  bit_idx_q;
  logic [7:0]  tx_data_q, rx_data_q, shreg_q;
  logic        cmd_write_q, cmd_read_q, cmd_ack_out_q, irq_en_q;
  logic        rx_ack_q, done_q;
  logic        scl_out_q, sda_out_q;

  assign i2c_scl_o     = 1'b0;
  assign i2c_sda_o     = 1'b0;
  assign i2c_scl_oen_o = !scl_out_q; // 1 = drive low, 0 = release high-Z
  assign i2c_sda_oen_o = !sda_out_q;

  wire _unused_scl_i = i2c_scl_i | (|wdata_i[31:16]);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q       <= I2C_IDLE;
      clk_div_q     <= 16'd124; // ~100 kHz @ 50 MHz (quarter period)
      div_cnt_q     <= 16'd0;
      phase_q       <= 2'd0;
      bit_idx_q     <= 3'd0;
      tx_data_q     <= 8'd0;
      rx_data_q     <= 8'd0;
      shreg_q       <= 8'd0;
      cmd_write_q   <= 1'b0;
      cmd_read_q    <= 1'b0;
      cmd_ack_out_q <= 1'b0;
      irq_en_q      <= 1'b0;
      rx_ack_q      <= 1'b0;
      done_q        <= 1'b0;
      scl_out_q     <= 1'b1;
      sda_out_q     <= 1'b1;
      rvalid_o      <= 1'b0;
      rdata_o       <= 32'd0;
    end else begin
      rvalid_o <= req_i;

      if (req_i && !we_i) begin
        case (addr_off_i)
          8'h00: rdata_o <= {26'd0, irq_en_q, cmd_ack_out_q, cmd_read_q, cmd_write_q, 2'b00};
          8'h04: rdata_o <= {29'd0, done_q, rx_ack_q, (state_q != I2C_IDLE)};
          8'h08: rdata_o <= {24'd0, rx_data_q};
          8'h0C: rdata_o <= {16'd0, clk_div_q};
          default: rdata_o <= 32'd0;
        endcase
      end

      if (req_i && we_i) begin
        case (addr_off_i)
          8'h04: if (wdata_i[2]) done_q <= 1'b0; // W1C
          8'h08: tx_data_q <= wdata_i[7:0];
          8'h0C: clk_div_q <= (wdata_i[15:0] == 16'd0) ? 16'd1 : wdata_i[15:0];
          8'h00: begin
            irq_en_q      <= wdata_i[5];
            cmd_ack_out_q <= wdata_i[4];
            cmd_read_q    <= wdata_i[3];
            cmd_write_q   <= wdata_i[2];
            if (state_q == I2C_IDLE) begin
              done_q    <= 1'b0;
              phase_q   <= 2'd0;
              div_cnt_q <= clk_div_q;
              if (wdata_i[0]) begin
                state_q <= I2C_START;
              end else if (wdata_i[1]) begin
                state_q <= I2C_STOP;
              end else if (wdata_i[2] || wdata_i[3]) begin
                state_q   <= I2C_BIT;
                bit_idx_q <= 3'd7;
                shreg_q   <= tx_data_q;
              end
            end
          end
          default: ;
        endcase
      end

      // I2C Timing FSM
      if (state_q != I2C_IDLE) begin
        if (div_cnt_q != 16'd0) begin
          div_cnt_q <= div_cnt_q - 16'd1;
        end else begin
          div_cnt_q <= clk_div_q;
          case (state_q)
            I2C_START: begin
              case (phase_q)
                2'd0: begin scl_out_q <= 1'b1; sda_out_q <= 1'b1; phase_q <= 2'd1; end
                2'd1: begin scl_out_q <= 1'b1; sda_out_q <= 1'b0; phase_q <= 2'd2; end
                2'd2: begin scl_out_q <= 1'b0; sda_out_q <= 1'b0; phase_q <= 2'd0;
                  if (cmd_write_q || cmd_read_q) begin
                    state_q   <= I2C_BIT;
                    bit_idx_q <= 3'd7;
                    shreg_q   <= tx_data_q;
                  end else begin
                    state_q <= I2C_IDLE;
                    done_q  <= 1'b1;
                  end
                end
                default: phase_q <= 2'd0;
              endcase
            end

            I2C_BIT: begin
              case (phase_q)
                2'd0: begin
                  scl_out_q <= 1'b0;
                  sda_out_q <= cmd_write_q ? shreg_q[7] : 1'b1;
                  phase_q   <= 2'd1;
                end
                2'd1: begin scl_out_q <= 1'b1; phase_q <= 2'd2; end
                2'd2: begin
                  scl_out_q <= 1'b1;
                  if (cmd_read_q) shreg_q <= {shreg_q[6:0], i2c_sda_i};
                  phase_q <= 2'd3;
                end
                2'd3: begin
                  scl_out_q <= 1'b0;
                  phase_q   <= 2'd0;
                  if (bit_idx_q == 3'd0) begin
                    if (cmd_read_q) rx_data_q <= shreg_q;
                    state_q <= I2C_ACK;
                  end else begin
                    if (cmd_write_q) shreg_q <= {shreg_q[6:0], 1'b0};
                    bit_idx_q <= bit_idx_q - 3'd1;
                  end
                end
              endcase
            end

            I2C_ACK: begin
              case (phase_q)
                2'd0: begin
                  scl_out_q <= 1'b0;
                  sda_out_q <= cmd_read_q ? cmd_ack_out_q : 1'b1;
                  phase_q   <= 2'd1;
                end
                2'd1: begin scl_out_q <= 1'b1; phase_q <= 2'd2; end
                2'd2: begin
                  scl_out_q <= 1'b1;
                  if (cmd_write_q) rx_ack_q <= i2c_sda_i;
                  phase_q <= 2'd3;
                end
                2'd3: begin
                  scl_out_q <= 1'b0;
                  phase_q   <= 2'd0;
                  state_q   <= I2C_IDLE;
                  done_q    <= 1'b1;
                end
              endcase
            end

            I2C_STOP: begin
              case (phase_q)
                2'd0: begin scl_out_q <= 1'b0; sda_out_q <= 1'b0; phase_q <= 2'd1; end
                2'd1: begin scl_out_q <= 1'b1; sda_out_q <= 1'b0; phase_q <= 2'd2; end
                2'd2: begin scl_out_q <= 1'b1; sda_out_q <= 1'b1; phase_q <= 2'd0;
                  state_q <= I2C_IDLE;
                  done_q  <= 1'b1;
                end
                default: phase_q <= 2'd0;
              endcase
            end

            default: state_q <= I2C_IDLE;
          endcase
        end
      end
    end
  end

  assign irq_o = irq_en_q && done_q;

endmodule

`endif // PERIPH_I2C_SV
