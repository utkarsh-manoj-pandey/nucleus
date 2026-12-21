// =============================================================================
// Nucleus 32-bit CPU SoC - 4x Hardware Debug Address Triggers (0x7A0..0x7A3)
// Supports Fetch (EXEC), Data Read (LOAD), and Data Write (STORE) watchpoints
// License: Solderpad Hardware License v2.1 (SPDX: Apache-2.0 WITH SHL-2.1)
// =============================================================================

`ifndef MS32_TRIGGERS_SV
`define MS32_TRIGGERS_SV

module ms32_triggers (
  input  logic        clk_i,
  input  logic        rst_ni,

  // CSR access (0x7A0..0x7A3)
  input  logic        csr_we_i,
  input  logic [11:0] csr_addr_i,   // WB-stage write address
  input  logic [31:0] csr_wdata_i,
  input  logic [11:0] csr_raddr_i,  // EX-stage read address
  output logic [31:0] csr_rdata_o,
  output logic        csr_hit_o,

  // Port 0: IF fetch address match
  input  logic [31:0] if_addr_i,
  output logic        if_trig_hit_o,
  output logic        if_trig_dbg_o,    // 1=Debug Halt, 0=EXC_BREAKPOINT

  // Port 1: MEM load/store address match
  input  logic [31:0] mem_addr_i,
  input  logic        mem_read_i,
  input  logic        mem_write_i,
  output logic        mem_trig_hit_o,
  output logic        mem_trig_dbg_o
);
  import ms32_isa_pkg::*;

  logic [1:0]  tselect_q;
  logic [31:0] tdata1_q [0:3];
  logic [31:0] tdata2_q [0:3];
  logic [31:0] tdata3_q [0:3];

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      tselect_q <= 2'd0;
      for (int i = 0; i < 4; i++) begin
        tdata1_q[i] <= 32'h2000_0000; // C-13: TYPE=2 mcontrol, no match enables
        tdata2_q[i] <= 32'h0000_0000;
        tdata3_q[i] <= 32'h0000_0000;
      end
    end else if (csr_we_i) begin
      case (csr_addr_i)
        CSR_TSELECT: tselect_q            <= csr_wdata_i[1:0];
        CSR_TDATA1:  tdata1_q[tselect_q]  <= csr_wdata_i & MS32_TDATA1_WRITABLE; // C-03
        CSR_TDATA2:  tdata2_q[tselect_q]  <= csr_wdata_i;
        CSR_TDATA3:  tdata3_q[tselect_q]  <= csr_wdata_i;
        default: ;
      endcase
    end
  end

  always_comb begin
    csr_hit_o   = 1'b1;
    csr_rdata_o = 32'h0000_0000;
    case (csr_raddr_i)
      CSR_TSELECT: csr_rdata_o = {30'd0, tselect_q};
      CSR_TDATA1:  csr_rdata_o = tdata1_q[tselect_q];
      CSR_TDATA2:  csr_rdata_o = tdata2_q[tselect_q];
      CSR_TDATA3:  csr_rdata_o = tdata3_q[tselect_q];
      default:     csr_hit_o   = 1'b0;
    endcase
  end

  always_comb begin
    if_trig_hit_o  = 1'b0;
    if_trig_dbg_o  = 1'b0;
    mem_trig_hit_o = 1'b0;
    mem_trig_dbg_o = 1'b0;

    for (int i = 3; i >= 0; i--) begin
      if (tdata1_q[i][31:28] == 4'd2) begin
        // Execute match
        if (tdata1_q[i][2] && (if_addr_i == tdata2_q[i])) begin
          if_trig_hit_o = 1'b1;
          if_trig_dbg_o = tdata1_q[i][12];
        end
        // Data load/store match
        if (((mem_read_i && tdata1_q[i][0]) || (mem_write_i && tdata1_q[i][1])) &&
            (mem_addr_i == tdata2_q[i])) begin
          mem_trig_hit_o = 1'b1;
          mem_trig_dbg_o = tdata1_q[i][12];
        end
      end
    end
  end

endmodule

`endif // MS32_TRIGGERS_SV
