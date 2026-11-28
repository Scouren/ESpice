`timescale 1ns/1ps
// Buffer: y follows a, through the A2D and D2A bridges.
module pd_buf(input a, output y);
  assign y = a;
endmodule
