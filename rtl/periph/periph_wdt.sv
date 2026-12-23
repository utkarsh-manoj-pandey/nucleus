// =============================================================================
// Nucleus 32-bit CPU SoC - Industrial Windowed Watchdog Timer (0xF000_5000, IRQ8)
// Features:
//   - Unlock/Feed KEY register ("WDT1" = 0x5744_5431, "UNLK" = 0x554E_4C4B)
//   - Windowed refresh guard (flags & optionally resets on premature kick)
//   - Irreversible LOCK bit until POR/system reset
//   - Pre-warning interrupt (IRQ8) at half-timeout before hard reset pulse
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef PERIPH_WDT_SV
`define PERIPH_WDT_SV

module periph_wdt #(
  parameter int unsigned DEFAULT_LOAD = 32'h02FA_F080 // 50,000,000 cycles (1.0s @ 50 MHz)
) (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic        freeze_i,        // stop counting: the core is halted by a debugger

  // Register Bus Interface (0xF000_5000)
  input  logic        req_i,
  input  logic        we_i,
  input  logic [7:0]  addr_off_i,
  input  logic [31:0] wdata_i,
  output logic        rvalid_o,
  output logic [31:0] rdata_o,

  // Outputs
  output logic        irq_o,
  output logic        wdt_reset_req_o
);

  localparam logic [31:0] KEY_FEED   = 32'h5744_5431; // "WDT1"
  localparam logic [31:0] KEY_UNLOCK = 32'h554E_4C4B; // "UNLK"

  logic [31:0] load_q, count_q, window_q;
  logic        en_q, rst_en_q, prewarn_en_q, window_en_q, lock_q;
  logic        prewarn_pend_q, window_fault_q, reg_unlocked_q;
  logic [2:0]  rst_pulse_q;

  wire [31:0] prewarn_thresh = {1'b0, load_q[31:1]};

  assign wdt_reset_req_o = (rst_pulse_q != 3'd0);
  assign irq_o           = prewarn_en_q && prewarn_pend_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      load_q         <= DEFAULT_LOAD;
      count_q        <= DEFAULT_LOAD;
      window_q       <= 32'd0;
      en_q           <= 1'b0;
      rst_en_q       <= 1'b1;
      prewarn_en_q   <= 1'b1;
      window_en_q    <= 1'b0;
      lock_q         <= 1'b0;
      prewarn_pend_q <= 1'b0;
      window_fault_q <= 1'b0;
      reg_unlocked_q <= 1'b0;
      rst_pulse_q    <= 3'd0;
      rvalid_o       <= 1'b0;
      rdata_o        <= 32'd0;
    end else begin
      rvalid_o <= req_i;

      if (rst_pulse_q != 3'd0) begin
        rst_pulse_q <= rst_pulse_q - 3'd1;
      end

      // MMIO Reads
      if (req_i && !we_i) begin
        case (addr_off_i)
          8'h00: rdata_o <= load_q;
          8'h04: rdata_o <= count_q;
          8'h08: rdata_o <= {27'd0, lock_q, window_en_q, prewarn_en_q, rst_en_q, en_q};
          8'h0C: rdata_o <= 32'd0;
          8'h10: rdata_o <= {27'd0, reg_unlocked_q, lock_q, window_fault_q, prewarn_pend_q, en_q};
          8'h14: rdata_o <= window_q;
          default: rdata_o <= 32'd0;
        endcase
      end

      // Countdown & Expiration
      if (en_q && (rst_pulse_q == 3'd0) && !freeze_i) begin
        if (count_q == prewarn_thresh && (prewarn_thresh != 32'd0)) begin
          prewarn_pend_q <= 1'b1;
        end
        if (count_q == 32'd0) begin
          prewarn_pend_q <= 1'b1;
          if (rst_en_q) begin
            rst_pulse_q <= 3'd4;
          end else begin
            count_q <= load_q;
          end
        end else begin
          count_q <= count_q - 32'd1;
        end
      end

      // MMIO Writes
      if (req_i && we_i) begin
        case (addr_off_i)
          8'h00: begin
            if (!lock_q || reg_unlocked_q) begin
              load_q <= (wdata_i == 32'd0) ? 32'd1 : wdata_i;
              if (!en_q) count_q <= (wdata_i == 32'd0) ? 32'd1 : wdata_i;
              reg_unlocked_q <= 1'b0;
            end
          end
          8'h08: begin
            if (!lock_q || reg_unlocked_q) begin
              en_q         <= wdata_i[0];
              rst_en_q     <= wdata_i[1];
              prewarn_en_q <= wdata_i[2];
              window_en_q  <= wdata_i[3];
              if (wdata_i[4]) lock_q <= 1'b1; // Irreversible LOCK
              if (wdata_i[0] && !en_q) begin
                count_q <= load_q;
              end
              reg_unlocked_q <= 1'b0;
            end
          end
          8'h0C: begin
            if (wdata_i == KEY_FEED) begin
              if (en_q && window_en_q && (count_q > window_q)) begin
                window_fault_q <= 1'b1;
                if (rst_en_q) rst_pulse_q <= 3'd4;
              end else begin
                count_q        <= load_q;
                prewarn_pend_q <= 1'b0;
              end
            end else if ((wdata_i == KEY_UNLOCK) && !lock_q) begin
              reg_unlocked_q <= 1'b1;
            end
          end
          8'h10: begin
            if (wdata_i[1]) prewarn_pend_q <= 1'b0;
            if (wdata_i[2]) window_fault_q <= 1'b0;
          end
          8'h14: begin
            if (!lock_q || reg_unlocked_q) begin
              window_q       <= wdata_i;
              reg_unlocked_q <= 1'b0;
            end
          end
          default: ;
        endcase
      end
    end
  end

endmodule

`endif // PERIPH_WDT_SV
