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

(* blackbox *)
module DFF (
  input  logic CLK,
  input  logic D,
  output logic Q
);
endmodule

(* blackbox *)
module ODDR (
  input  logic D0,
  input  logic D1,
  input  logic TX,
  input  logic CLK,
  output logic Q0,
  output logic Q1
);
endmodule
