// =============================================================================
// Nucleus 32-bit CPU SoC - Debug Module over the console UART (Nucleus Debug Link)
//
// A stock board with one USB cable can be debugged: the module shares UART0's pins.
// It ignores everything on the line until it sees the 8-byte attach key
//     1E 'N' 'U' 'C' 'D' 'B' 'G' 1E
// then opens a session: host bytes go to this module instead of UART0, and its replies
// are inserted between console characters. Console output keeps flowing.
//
// Host -> target frame, 6 bytes: CMD D0 D1 D2 D3 CHK      CHK = 5A ^ CMD ^ D0..D3
// Target -> host reply, 6 bytes: A0|ST D0 D1 D2 D3 CHK    D = DSCRATCH, CHK likewise
//   ST[0] halted   ST[1] the command failed (instruction trapped, or core not halted)
//   ST[2] the program has executed HALT          ST[3] bad frame or unknown command
//
//   01 STATUS                         06 EXEC  D = one MS32 instruction, run it
//   02 HALT                           07 READ_NEXT   lw t0,0(t1); D = t0; t1 += 4
//   03 RESUME (at DPC)                08 WRITE_NEXT  sw D,0(t1);          t1 += 4
//   04 RESET  D0[0] = halt before     09 PUTC  D0 -> UART0 receive FIFO
//      the first instruction          0F DETACH (resumes the core, closes the session)
//   05 WRITE  DSCRATCH = D
//
// Registers, CSRs and memory are all reached with injected instructions, so the module
// needs no extra register-file port or bus master. The host side is scripts/nucleus_dbg.py.
//
// Security: lock_i (SYSCTRL.DEBUG_CTRL, sticky until power-on reset) closes any session
// and makes the attach key inert.
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef NUCLEUS_DEBUG_SV
`define NUCLEUS_DEBUG_SV

module nucleus_debug #(
  parameter int unsigned CLK_FREQ_HZ = 50_000_000,
  parameter int unsigned BAUD        = 115_200
) (
  input  logic        clk_i,
  input  logic        rst_por_ni,        // power-on reset only: a session survives a system reset
  input  logic        lock_i,

  // Serial line shared with UART0
  input  logic        rx_i,
  output logic        tx_o,
  output logic        tx_active_o,       // this module drives the TX pin
  output logic        session_o,         // UART0 must not see the RX pin
  output logic        console_hold_o,    // UART0 must not start another character
  input  logic        console_busy_i,    // UART0 is sending a character
  output logic        putc_valid_o,
  output logic [7:0]  putc_data_o,

  // Core
  output logic        halt_req_o,
  output logic        resume_req_o,
  input  logic        halted_i,
  input  logic        core_stopped_i,    // HALT instruction executed
  output logic        exec_valid_o,
  output logic [31:0] exec_instr_o,
  input  logic        exec_done_i,
  input  logic        exec_err_i,
  output logic        data_we_o,
  output logic [31:0] data_o,
  input  logic [31:0] data_i,
  output logic        sys_reset_req_o
);

  localparam logic [15:0] BAUD_DIV  = 16'(CLK_FREQ_HZ / BAUD);
  localparam int unsigned GAP_LIMIT = CLK_FREQ_HZ / 50;        // 20 ms: resynchronise framing

  localparam logic [7:0] CMD_STATUS = 8'h01, CMD_HALT  = 8'h02, CMD_RESUME = 8'h03, CMD_RESET  = 8'h04,
                         CMD_WRITE  = 8'h05, CMD_EXEC  = 8'h06, CMD_RDNEXT = 8'h07, CMD_WRNEXT = 8'h08,
                         CMD_PUTC   = 8'h09, CMD_DETACH = 8'h0F;

  // Fixed MS32 instructions (tests/test_debug_link.py checks them against the assembler)
  localparam logic [31:0] I_LW_T0_T1   = 32'h50A6_0000;        // lw    t0, 0(t1)
  localparam logic [31:0] I_WR_DSCR_T0 = 32'hB005_07B2;        // csrrw zero, dscratch, t0
  localparam logic [31:0] I_INC_T1     = 32'h20C6_0004;        // addi  t1, t1, 4
  localparam logic [31:0] I_RD_T0_DSCR = 32'hB0A0_17B2;        // csrrs t0, dscratch, zero
  localparam logic [31:0] I_SW_T0_T1   = 32'h6806_2800;        // sw    t0, 0(t1)

  // ---------------------------------------------------------------------------
  // Serial receiver (8N1, mid-bit sampling)
  // ---------------------------------------------------------------------------
  logic [2:0]  rx_sync_q;
  logic        rx_busy_q, rx_valid_q;
  logic [3:0]  rx_bit_q;
  logic [7:0]  rx_shift_q;
  logic [15:0] rx_cnt_q;

  always_ff @(posedge clk_i or negedge rst_por_ni) begin
    if (!rst_por_ni) begin
      rx_sync_q  <= 3'b111;
      rx_busy_q  <= 1'b0;
      rx_valid_q <= 1'b0;
      rx_bit_q   <= 4'd0;
      rx_shift_q <= 8'd0;
      rx_cnt_q   <= 16'd0;
    end else begin
      rx_sync_q  <= {rx_sync_q[1:0], rx_i};
      rx_valid_q <= 1'b0;
      if (!rx_busy_q) begin
        if (rx_sync_q[2:1] == 2'b10) begin
          rx_busy_q <= 1'b1;
          rx_bit_q  <= 4'd0;
          rx_cnt_q  <= {1'b0, BAUD_DIV[15:1]};
        end
      end else if (rx_cnt_q != 16'd0) begin
        rx_cnt_q <= rx_cnt_q - 16'd1;
      end else begin
        rx_cnt_q <= BAUD_DIV - 16'd1;
        rx_bit_q <= rx_bit_q + 4'd1;
        if (rx_bit_q == 4'd0) begin
          if (rx_sync_q[2]) rx_busy_q <= 1'b0;                 // glitch, not a start bit
        end else if (rx_bit_q <= 4'd8) begin
          rx_shift_q <= {rx_sync_q[2], rx_shift_q[7:1]};
        end else begin
          rx_busy_q  <= 1'b0;
          rx_valid_q <= rx_sync_q[2];                          // valid stop bit
        end
      end
    end
  end

  // ---------------------------------------------------------------------------
  // Attach key matcher and frame assembly
  // ---------------------------------------------------------------------------
  function automatic logic [7:0] key_byte(input logic [2:0] i);
    case (i)
      3'd1:    key_byte = "N";
      3'd2:    key_byte = "U";
      3'd3:    key_byte = "C";
      3'd4:    key_byte = "D";
      3'd5:    key_byte = "B";
      3'd6:    key_byte = "G";
      default: key_byte = 8'h1E;
    endcase
  endfunction

  logic        session_q;
  logic [2:0]  idx_q;              // key position, or byte position within a frame
  logic [39:0] frame_q;            // CMD in [7:0], then D0..D3
  logic [7:0]  rx_chk_q;
  logic [31:0] gap_q;
  logic        cmd_valid_q, cmd_bad_q;
  logic [7:0]  cmd_q;
  logic [31:0] arg_q;
  logic        cmd_take, close_session;

  assign session_o = session_q;

  always_ff @(posedge clk_i or negedge rst_por_ni) begin
    if (!rst_por_ni) begin
      session_q   <= 1'b0;
      idx_q       <= 3'd0;
      frame_q     <= 40'd0;
      rx_chk_q    <= 8'd0;
      gap_q       <= 32'd0;
      cmd_valid_q <= 1'b0;
      cmd_bad_q   <= 1'b0;
      cmd_q       <= 8'd0;
      arg_q       <= 32'd0;
    end else begin
      if (cmd_take) cmd_valid_q <= 1'b0;

      if (rx_valid_q || (idx_q == 3'd0)) gap_q <= GAP_LIMIT;
      else if (gap_q != 32'd0)           gap_q <= gap_q - 32'd1;
      else                               idx_q <= 3'd0;

      if (rx_valid_q) begin
        if (!session_q) begin
          if (rx_shift_q == key_byte(idx_q)) begin
            idx_q <= idx_q + 3'd1;
            if (idx_q == 3'd7) begin
              session_q   <= 1'b1;                             // idx wraps to 0
              cmd_valid_q <= 1'b1;                             // answer with a STATUS reply
              cmd_bad_q   <= 1'b0;
              cmd_q       <= CMD_STATUS;
            end
          end else begin
            idx_q <= (rx_shift_q == 8'h1E) ? 3'd1 : 3'd0;
          end
        end else if (idx_q != 3'd5) begin
          frame_q  <= {rx_shift_q, frame_q[39:8]};
          rx_chk_q <= ((idx_q == 3'd0) ? 8'h5A : rx_chk_q) ^ rx_shift_q;
          idx_q    <= idx_q + 3'd1;
        end else begin
          idx_q       <= 3'd0;
          cmd_valid_q <= 1'b1;
          cmd_bad_q   <= (rx_shift_q != rx_chk_q);
          cmd_q       <= frame_q[7:0];
          arg_q       <= frame_q[39:8];
        end
      end

      if (lock_i || close_session) begin
        session_q   <= 1'b0;
        idx_q       <= 3'd0;
        cmd_valid_q <= 1'b0;
      end
    end
  end

  // ---------------------------------------------------------------------------
  // Command execution
  // ---------------------------------------------------------------------------
  typedef enum logic [2:0] { S_IDLE, S_EXEC, S_WAIT, S_QUIET, S_REPLY, S_SEND } state_t;
  state_t      state_q;
  logic [1:0]  step_q;             // micro-instruction index
  logic [7:0]  op_q;
  logic [31:0] ir_q;
  logic        fail_q, bad_q, halt_req_q, detach_q;
  logic [3:0]  rst_cnt_q;

  // Reply shifter: 6 frames of {stop, byte, start}
  logic [9:0]  tx_shift_q;
  logic [39:0] tx_buf_q;
  logic [7:0]  tx_chk_q;
  logic [2:0]  tx_byte_q;
  logic [3:0]  tx_bit_q;
  logic [15:0] tx_cnt_q;

  assign cmd_take        = (state_q == S_IDLE) && cmd_valid_q;
  assign close_session   = detach_q && (state_q == S_IDLE);
  assign halt_req_o      = halt_req_q && !halted_i;
  assign sys_reset_req_o = (rst_cnt_q != 4'd0);
  assign console_hold_o  = (state_q == S_QUIET) || (state_q == S_REPLY) || (state_q == S_SEND);
  assign tx_active_o     = (state_q == S_QUIET) || (state_q == S_SEND);
  assign tx_o            = tx_shift_q[0];
  assign exec_valid_o    = (state_q == S_EXEC);

  wire last_step = (op_q == CMD_EXEC) || (step_q == 2'd2);
  always_comb begin
    exec_instr_o = ir_q;
    if (op_q == CMD_RDNEXT) begin
      exec_instr_o = (step_q == 2'd0) ? I_LW_T0_T1   : (step_q == 2'd1) ? I_WR_DSCR_T0 : I_INC_T1;
    end else if (op_q == CMD_WRNEXT) begin
      exec_instr_o = (step_q == 2'd0) ? I_RD_T0_DSCR : (step_q == 2'd1) ? I_SW_T0_T1   : I_INC_T1;
    end
  end

  wire [7:0] status_byte = {4'hA, bad_q, core_stopped_i, fail_q, halted_i};

  always_ff @(posedge clk_i or negedge rst_por_ni) begin
    if (!rst_por_ni) begin
      state_q      <= S_IDLE;
      step_q       <= 2'd0;
      op_q         <= 8'd0;
      ir_q         <= 32'd0;
      fail_q       <= 1'b0;
      bad_q        <= 1'b0;
      halt_req_q   <= 1'b0;
      detach_q     <= 1'b0;
      rst_cnt_q    <= 4'd0;
      resume_req_o <= 1'b0;
      data_we_o    <= 1'b0;
      data_o       <= 32'd0;
      putc_valid_o <= 1'b0;
      putc_data_o  <= 8'd0;
      tx_shift_q   <= 10'h3FF;
      tx_buf_q     <= 40'd0;
      tx_chk_q     <= 8'd0;
      tx_byte_q    <= 3'd0;
      tx_bit_q     <= 4'd0;
      tx_cnt_q     <= 16'd0;
    end else begin
      resume_req_o <= 1'b0;
      data_we_o    <= 1'b0;
      putc_valid_o <= 1'b0;
      if (rst_cnt_q != 4'd0) rst_cnt_q <= rst_cnt_q - 4'd1;

      case (state_q)
        S_IDLE: begin
          detach_q <= 1'b0;
          if (cmd_take) begin
            op_q    <= cmd_q;
            ir_q    <= arg_q;
            step_q  <= 2'd0;
            fail_q  <= 1'b0;
            bad_q   <= cmd_bad_q;
            state_q <= S_REPLY;
            if (!cmd_bad_q) begin
              case (cmd_q)
                CMD_STATUS: ;
                CMD_HALT:   halt_req_q <= 1'b1;
                CMD_RESUME: begin halt_req_q <= 1'b0; resume_req_o <= 1'b1; end
                CMD_RESET:  begin
                  halt_req_q <= arg_q[0];
                  rst_cnt_q  <= 4'd15;
                  tx_bit_q   <= 4'd0;
                  tx_cnt_q   <= BAUD_DIV - 16'd1;
                  state_q    <= S_QUIET;
                end
                CMD_WRITE:  begin data_we_o <= 1'b1; data_o <= arg_q; fail_q <= !halted_i; end
                CMD_EXEC, CMD_RDNEXT, CMD_WRNEXT: begin
                  data_we_o <= (cmd_q == CMD_WRNEXT);
                  data_o    <= arg_q;
                  fail_q    <= !halted_i;
                  if (halted_i) state_q <= S_EXEC;
                end
                CMD_PUTC:   begin putc_valid_o <= 1'b1; putc_data_o <= arg_q[7:0]; end
                CMD_DETACH: begin halt_req_q <= 1'b0; resume_req_o <= 1'b1; detach_q <= 1'b1; end
                default:    bad_q <= 1'b1;
              endcase
            end
          end
        end

        S_EXEC: state_q <= S_WAIT;

        S_WAIT: begin                    // every memory access is bounded by the bus timeout
          if (exec_done_i) begin
            fail_q  <= exec_err_i;
            step_q  <= step_q + 2'd1;
            state_q <= state_t'((exec_err_i || last_step) ? S_REPLY : S_EXEC);
          end else if (!halted_i) begin  // a reset or watchdog took the core away
            fail_q  <= 1'b1;
            state_q <= S_REPLY;
          end
        end

        S_QUIET: begin                   // the reset may have cut a console character short:
          if (tx_cnt_q != 16'd0) begin   // keep the line idle until any receiver has resynchronised
            tx_cnt_q <= tx_cnt_q - 16'd1;
          end else begin
            tx_cnt_q <= BAUD_DIV - 16'd1;
            tx_bit_q <= tx_bit_q + 4'd1;
            if (tx_bit_q == 4'd10) state_q <= S_REPLY;
          end
        end

        S_REPLY: begin                   // let UART0 finish its character, then own the line
          if (!console_busy_i && !sys_reset_req_o) begin
            state_q    <= S_SEND;
            tx_shift_q <= {1'b1, status_byte, 1'b0};
            tx_chk_q   <= 8'h5A ^ status_byte;
            tx_buf_q   <= {8'd0, data_i};
            tx_byte_q  <= 3'd0;
            tx_bit_q   <= 4'd0;
            tx_cnt_q   <= BAUD_DIV - 16'd1;
          end
        end

        S_SEND: begin
          if (tx_cnt_q != 16'd0) begin
            tx_cnt_q <= tx_cnt_q - 16'd1;
          end else begin
            tx_cnt_q <= BAUD_DIV - 16'd1;
            if (tx_bit_q != 4'd9) begin
              tx_bit_q   <= tx_bit_q + 4'd1;
              tx_shift_q <= {1'b1, tx_shift_q[9:1]};
            end else if (tx_byte_q == 3'd5) begin
              tx_shift_q <= 10'h3FF;
              state_q    <= S_IDLE;
            end else begin
              tx_bit_q   <= 4'd0;
              tx_byte_q  <= tx_byte_q + 3'd1;
              tx_buf_q   <= {8'd0, tx_buf_q[39:8]};
              tx_chk_q   <= tx_chk_q ^ tx_buf_q[7:0];
              tx_shift_q <= {1'b1, (tx_byte_q == 3'd4) ? tx_chk_q : tx_buf_q[7:0], 1'b0};
            end
          end
        end

        default: state_q <= S_IDLE;
      endcase

      // Request served. During a reset command the old halted state does not count: the halt
      // must stay pending until the core comes out of reset.
      if (lock_i || (halted_i && !sys_reset_req_o && !(cmd_take && (cmd_q == CMD_RESET)))) halt_req_q <= 1'b0;
    end
  end

endmodule

`endif // NUCLEUS_DEBUG_SV
