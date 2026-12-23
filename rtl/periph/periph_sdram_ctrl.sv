// =============================================================================
// Nucleus 32-bit CPU SoC - 16-bit SDR SDRAM Controller (0x2000_0000 window)
// Targets 40-pin Sipeed Tang Primer 25K Dock 32 MB SDRAM Expansion Module
// Splits 32-bit Nucleus bus requests into 2 x 16-bit SDRAM beats with DQM
//
// The clock pin of the SDRAM must be driven with the INVERTED clk_i, best through an output DDR
// cell: commands then change half a cycle before the chip samples them. Read data (CAS latency 2)
// is captured on the falling edge of clk_i, the chip's own clock edge, which tolerates a slow
// clock pin. The byte masks must be connected: byte and halfword stores need them.
// tb/tb_sdram.sv checks all this against the data sheet timing (make sim_sdram).
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef PERIPH_SDRAM_CTRL_SV
`define PERIPH_SDRAM_CTRL_SV

module periph_sdram_ctrl #(
  parameter int unsigned CLK_FREQ_HZ    = 50_000_000,
  parameter bit          SIM_FAST_INIT  = 1'b0
) (
  input  logic        clk_i,
  input  logic        rst_ni,

  // 32-bit Native Bus Port (0x2000_0000 .. 0x23FF_FFFF)
  input  logic        req_i,
  input  logic        we_i,
  input  logic [3:0]  be_i,
  input  logic [25:0] addr_i,
  input  logic [31:0] wdata_i,
  output logic        gnt_o,
  output logic        rvalid_o,
  output logic [31:0] rdata_o,

  // Physical 16-bit SDR SDRAM Interface (8K rows x 512 cols x 4 banks x 16-bit = 32 MB)
  output logic        sdram_cke_o,
  output logic        sdram_cs_no,
  output logic        sdram_ras_no,
  output logic        sdram_cas_no,
  output logic        sdram_we_no,
  output logic [1:0]  sdram_ba_o,
  output logic [12:0] sdram_addr_o,
  output logic [1:0]  sdram_dqm_o,
  input  logic [15:0] sdram_dq_i,
  output logic [15:0] sdram_dq_o,
  output logic        sdram_dq_oe_o
);

  // Command encodings {cs_n, ras_n, cas_n, we_n}
  localparam logic [3:0] CMD_NOP       = 4'b0111;
  localparam logic [3:0] CMD_ACTIVE    = 4'b0011;
  localparam logic [3:0] CMD_READ      = 4'b0101;
  localparam logic [3:0] CMD_WRITE     = 4'b0100;
  localparam logic [3:0] CMD_PRECHARGE = 4'b0010;
  localparam logic [3:0] CMD_REFRESH   = 4'b0001;
  localparam logic [3:0] CMD_LOAD_MODE = 4'b0000;

  localparam int unsigned INIT_WAIT_CYC = SIM_FAST_INIT ? 16 : (CLK_FREQ_HZ / 5000 + 1)  /* 200 us */;
  localparam int unsigned REF_INT_CYC   = (CLK_FREQ_HZ / 1000000) * 7; // ~7.8us per row

  typedef enum logic [3:0] {
    ST_INIT_WAIT = 4'd0,
    ST_INIT_PRE  = 4'd1,
    ST_INIT_REF1 = 4'd2,
    ST_INIT_REF2 = 4'd3,
    ST_INIT_MRS  = 4'd4,
    ST_IDLE      = 4'd5,
    ST_ACT       = 4'd6,
    ST_RW_LO     = 4'd7,
    ST_RW_HI     = 4'd8,
    ST_RD_WAIT   = 4'd9,
    ST_PRE       = 4'd10,
    ST_REF       = 4'd11
  } sdram_state_t;

  sdram_state_t state_q;
  logic [3:0]   cmd_q;
  logic [15:0]  wait_cnt_q, ref_cnt_q;
  logic         ref_pending_q;

  logic         lat_we_q;
  logic [3:0]   lat_be_q;
  logic [25:0]  lat_addr_q;
  logic [31:0]  lat_wdata_q;
  logic [15:0]  rd_lo_q, dq_neg_q;

  always_ff @(negedge clk_i) dq_neg_q <= sdram_dq_i;

  // Address decode for 32 MB (256 Mbit, 13 row, 9 col, 2 bank, 16-bit word)
  wire [1:0]  req_ba  = lat_addr_q[24:23];
  wire [12:0] req_row = lat_addr_q[22:10];
  wire [8:0]  req_col = {lat_addr_q[9:2], 1'b0}; // 16-bit word aligned base

  assign {sdram_cs_no, sdram_ras_no, sdram_cas_no, sdram_we_no} = cmd_q;
  assign sdram_cke_o = 1'b1;
  assign gnt_o       = (state_q == ST_IDLE) && !ref_pending_q && (wait_cnt_q == 16'd0);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q       <= ST_INIT_WAIT;
      cmd_q         <= CMD_NOP;
      wait_cnt_q    <= 16'(INIT_WAIT_CYC);
      ref_cnt_q     <= 16'(REF_INT_CYC);
      ref_pending_q <= 1'b0;
      sdram_ba_o    <= 2'd0;
      sdram_addr_o  <= 13'd0;
      sdram_dqm_o   <= 2'b11;
      sdram_dq_o    <= 16'd0;
      sdram_dq_oe_o <= 1'b0;
      lat_we_q      <= 1'b0;
      lat_be_q      <= 4'd0;
      lat_addr_q    <= 26'd0;
      lat_wdata_q   <= 32'd0;
      rd_lo_q       <= 16'd0;
      rvalid_o      <= 1'b0;
      rdata_o       <= 32'd0;
    end else begin
      cmd_q         <= CMD_NOP;
      sdram_dq_oe_o <= 1'b0;
      rvalid_o      <= 1'b0;

      if (ref_cnt_q == 16'd0) begin
        ref_pending_q <= 1'b1;
        ref_cnt_q     <= 16'(REF_INT_CYC);
      end else begin
        ref_cnt_q <= ref_cnt_q - 16'd1;
      end

      if (wait_cnt_q != 16'd0) begin
        wait_cnt_q <= wait_cnt_q - 16'd1;
      end else begin
        case (state_q)
          ST_INIT_WAIT: begin
            cmd_q        <= CMD_PRECHARGE;
            sdram_addr_o <= 13'h0400; // All banks
            wait_cnt_q   <= 16'd2;
            state_q      <= ST_INIT_REF1;
          end
          ST_INIT_REF1: begin
            cmd_q      <= CMD_REFRESH;
            wait_cnt_q <= 16'd7;
            state_q    <= ST_INIT_REF2;
          end
          ST_INIT_REF2: begin
            cmd_q      <= CMD_REFRESH;
            wait_cnt_q <= 16'd7;
            state_q    <= ST_INIT_MRS;
          end
          ST_INIT_MRS: begin
            cmd_q        <= CMD_LOAD_MODE;
            sdram_ba_o   <= 2'd0;
            sdram_addr_o <= 13'b000_1_00_010_0_000; // CAS=2, Burst=1, Write=Single
            wait_cnt_q   <= 16'd2;
            state_q      <= ST_IDLE;
          end

          ST_IDLE: begin
            sdram_dqm_o <= 2'b00;
            if (ref_pending_q) begin
              cmd_q         <= CMD_REFRESH;
              ref_pending_q <= 1'b0;
              wait_cnt_q    <= 16'd7;
            end else if (req_i) begin
              lat_we_q    <= we_i;
              lat_be_q    <= be_i;
              lat_addr_q  <= addr_i;
              lat_wdata_q <= wdata_i;
              cmd_q       <= CMD_ACTIVE;
              sdram_ba_o  <= addr_i[24:23];
              sdram_addr_o<= addr_i[22:10];
              wait_cnt_q  <= 16'd2; // tRCD
              state_q     <= ST_RW_LO;
            end
          end

          ST_RW_LO: begin
            sdram_ba_o   <= req_ba;
            sdram_addr_o <= {4'b0000, req_col};
            if (lat_we_q) begin
              cmd_q         <= CMD_WRITE;
              sdram_dq_o    <= lat_wdata_q[15:0];
              sdram_dq_oe_o <= 1'b1;
              sdram_dqm_o   <= ~lat_be_q[1:0];
            end else begin
              cmd_q       <= CMD_READ;
              sdram_dqm_o <= 2'b00;
            end
            state_q <= ST_RW_HI;
          end

          ST_RW_HI: begin
            sdram_ba_o   <= req_ba;
            sdram_addr_o <= {4'b0010, req_col[8:1], 1'b1}; // A10=1 auto-precharge on beat 2
            if (lat_we_q) begin
              cmd_q         <= CMD_WRITE;
              sdram_dq_o    <= lat_wdata_q[31:16];
              sdram_dq_oe_o <= 1'b1;
              sdram_dqm_o   <= ~lat_be_q[3:2];
              rvalid_o      <= 1'b1;
              wait_cnt_q    <= 16'd2; // tWR + tRP
              state_q       <= ST_IDLE;
            end else begin
              cmd_q       <= CMD_READ;
              sdram_dqm_o <= 2'b00;
              wait_cnt_q  <= 16'd1; // CAS=2 wait for beat 0
              state_q     <= ST_RD_WAIT;
            end
          end

          ST_RD_WAIT: begin
            rd_lo_q <= dq_neg_q;
            state_q <= ST_PRE;
          end

          ST_PRE: begin
            rdata_o    <= {dq_neg_q, rd_lo_q};
            rvalid_o   <= 1'b1;
            wait_cnt_q <= 16'd1;
            state_q    <= ST_IDLE;
          end

          default: state_q <= ST_IDLE;
        endcase
      end
    end
  end

endmodule

`endif // PERIPH_SDRAM_CTRL_SV
