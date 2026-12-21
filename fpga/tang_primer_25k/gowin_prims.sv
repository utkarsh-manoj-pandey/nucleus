// Blackbox declarations of the Gowin GW5A primitives used by the Tang Primer 25K top,
// so the slang frontend can elaborate them; Yosys keeps them as hard cells for nextpnr.
// (The Gowin IDE flow supplies its own primitive library and does not need this file.)
(* blackbox *)
module CLKDIV #(
  parameter string DIV_MODE = "2"
) (
  input  logic HCLKIN,
  input  logic RESETN,
  input  logic CALIB,
  output logic CLKOUT
);
endmodule
