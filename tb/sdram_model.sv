// =============================================================================
// Behavioral model of a 256 Mbit SDR SDRAM (4 banks x 8192 rows x 512 columns x 16 bits), as on
// the Sipeed SDRAM module (Winbond W9825G6KH-6). For simulation only.
//
// Checks the command protocol and the data sheet timing, and stops the simulation on the
// first violation. clk_i is the clock at the SDRAM pin. Read data is driven tAC after the
// clock edge and removed tOH after the next one; outside that window it is garbage, so a
// controller that samples too early or too late reads wrong data here as on a board.
// +SDRAM_HEX=FILE loads 32-bit words at address 0 (256 KB; the rest of the file's range is 0).
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================
`timescale 1ns/1ps

module sdram_model #(
  parameter real T_INIT = 200_000.0,   // stable clock before the first command
  parameter real T_RCD  = 15.0,        // ACTIVE to READ or WRITE
  parameter real T_RP   = 15.0,        // PRECHARGE to the next command
  parameter real T_RAS  = 42.0,        // ACTIVE to PRECHARGE
  parameter real T_RC   = 60.0,        // ACTIVE to ACTIVE, and refresh cycle
  parameter real T_REFI = 7_812.5,     // average refresh interval (8192 in 64 ms)
  parameter real T_AC   = 6.0,         // clock edge to valid read data, at most
  parameter real T_OH   = 3.0          // read data held after the next clock edge, at least
) (
  input  logic        clk_i,
  input  logic        cke_i, cs_ni, ras_ni, cas_ni, we_ni,
  input  logic [1:0]  ba_i, dqm_i,
  input  logic [12:0] addr_i,
  input  logic [15:0] dq_i,
  input  logic        dq_oe_i,         // the controller drives the bus
  output logic [15:0] dq_o
);
  localparam logic [15:0] GARBAGE = 16'hDEAD;

  logic [15:0] mem [0:(1 << 24) - 1];
  logic [31:0] image [0:65535];
  string       hex_path;

  logic        open [0:3];
  logic [12:0] row  [0:3];
  realtime     t_act [0:3], t_ready [0:3];  // last ACTIVE; earliest next command to the bank
  realtime     t_busy, t_start, t_ref;      // chip busy until; time of power-up, last refresh
  int          n_ref;
  logic        moded, precharged;
  realtime     now;
  int          mrd;                         // clocks until LOAD MODE has taken effect
  int          b;
  int          pre_in [0:3];                // clocks until an auto-precharge starts (0 = none)

  // Read pipeline, CAS latency 2
  logic [15:0] q1;
  logic        v1;
  logic [1:0]  m1;

  task automatic bad(input string what);
    $display("[SDRAM] VIOLATION at %0t: %s", $time, what);
    $fatal(1);
  endtask

  initial begin
    for (b = 0; b < 4; b++) begin
      open[b] = 1'b0; row[b] = '0; t_act[b] = 0; t_ready[b] = 0; pre_in[b] = 0;
    end
    t_busy = 0; t_start = $realtime; t_ref = 0; n_ref = 0; mrd = 0;
    moded = 1'b0; precharged = 1'b0; v1 = 1'b0; q1 = '0; m1 = '0; dq_o = GARBAGE;
    if ($value$plusargs("SDRAM_HEX=%s", hex_path)) begin
      for (int i = 0; i < 65536; i++) image[i] = 32'd0;
      $readmemh(hex_path, image);
      for (int i = 0; i < 65536; i++) begin
        mem[2 * i]     = image[i][15:0];
        mem[2 * i + 1] = image[i][31:16];
      end
    end
  end

  wire [23:0] cell_a = {ba_i, row[ba_i], addr_i[8:0]};

  always @(posedge clk_i) begin
    now = $realtime;

    // ---- Read data: valid from tAC after this edge until tOH after the next one ----
    dq_o <= #(T_OH) GARBAGE;
    if (v1) dq_o <= #(T_AC) {m1[1] ? GARBAGE[15:8] : q1[15:8], m1[0] ? GARBAGE[7:0] : q1[7:0]};
    v1   <= 1'b0;
    if (mrd != 0) mrd = mrd - 1;

    for (b = 0; b < 4; b++) begin
      if (pre_in[b] == 1) begin
        if (now - t_act[b] < T_RAS) bad("auto-precharge before tRAS");
        open[b]    = 1'b0;
        t_ready[b] = now + T_RP;
      end
      if (pre_in[b] != 0) pre_in[b] = pre_in[b] - 1;
    end

    if (moded && (now - t_ref > 9.0 * T_REFI)) bad("no refresh for 9 intervals");

    if (cke_i && !cs_ni && ({ras_ni, cas_ni, we_ni} != 3'b111)) begin
      if (now - t_start < T_INIT) bad("command before the power-up delay is over");
      if ((now < t_busy) || (mrd != 0)) bad("command while a refresh or mode change is in progress");
      case ({ras_ni, cas_ni, we_ni})
        3'b011: begin                                               // ACTIVE
          if (!moded)              bad("ACTIVE before initialisation");
          if (open[ba_i])          bad("ACTIVE to an open bank");
          if (now < t_ready[ba_i]) bad("ACTIVE before tRP");
          if ((t_act[ba_i] != 0) && (now - t_act[ba_i] < T_RC)) bad("ACTIVE before tRC");
          open[ba_i] = 1'b1; row[ba_i] = addr_i; t_act[ba_i] = now;
        end
        3'b101, 3'b100: begin                                       // READ, WRITE
          if (!open[ba_i] || (pre_in[ba_i] != 0)) bad("READ or WRITE to a closed bank");
          if (now - t_act[ba_i] < T_RCD) bad("READ or WRITE before tRCD");
          if (we_ni) begin
            if (dq_oe_i) bad("controller drives the bus while reading");
            q1 <= mem[cell_a]; v1 <= 1'b1; m1 <= dqm_i;
          end else begin
            if (!dq_oe_i) bad("WRITE without data");
            if (!dqm_i[0]) mem[cell_a][7:0]  = dq_i[7:0];
            if (!dqm_i[1]) mem[cell_a][15:8] = dq_i[15:8];
          end
          if (addr_i[10]) pre_in[ba_i] = we_ni ? 1 : 2;             // write: tWR = 2 clocks
        end
        3'b010: begin                                               // PRECHARGE
          for (b = 0; b < 4; b++) begin
            if (addr_i[10] || (b == int'(ba_i))) begin
              if (open[b] && (now - t_act[b] < T_RAS)) bad("PRECHARGE before tRAS");
              open[b] = 1'b0; t_ready[b] = now + T_RP;
            end
          end
          if (addr_i[10]) precharged = 1'b1;
        end
        3'b001: begin                                               // AUTO REFRESH
          if (!precharged) bad("REFRESH before PRECHARGE ALL");
          for (b = 0; b < 4; b++)
            if (open[b] || (now < t_ready[b])) bad("REFRESH with a bank open or before tRP");
          t_busy = now + T_RC; t_ref = now; n_ref = n_ref + 1;
        end
        3'b000: begin                                               // LOAD MODE
          if (n_ref < 2) bad("LOAD MODE before two refreshes");
          if ({ba_i, addr_i[12:10], addr_i[8:0]} != {5'd0, 9'b0_010_0_000})
            bad("this model supports CAS latency 2 and burst length 1 only");
          moded = 1'b1; mrd = 2;
        end
        default: bad("unsupported command");
      endcase
    end
  end
endmodule
