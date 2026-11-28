`timescale 1ns/1ps
// D2, the reference: q toggles on every rising edge of a.
module d2_plain(input a, output reg q);
  initial q = 1'b0;
  always @(posedge a) q <= ~q;
endmodule
