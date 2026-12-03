`timescale 1ns/1ps
// Inverter: y is the complement of a, through the A2D and D2A bridges.
module pd_inv(input a, output y);
  assign y = ~a;
endmodule
