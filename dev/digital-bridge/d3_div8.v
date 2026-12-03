`timescale 1ns/1ps
// D3: divide-by-8 counter on an analog clock; its MSB is the only output.
module d3_div8(input clk, output q);
  reg [2:0] n;
  initial n = 3'd0;
  always @(posedge clk) n <= n + 3'd1;
  assign q = n[2];
endmodule
