`timescale 1ns/1ps
// V4, not loadable: 2000 flip-flops as 2000 processes overflow the stack in
// initState (VerA 0bc0092 as well): State holds two `snapshot.bound` buffers.
// Kept as the reproducer; v4_ff2000.v is the measured design.
// a 2000-stage shift register fed by d; the last stage is the output.
module v4_dff(input clk, input d, output reg q);
  initial q = 1'b0;
  always @(posedge clk) q <= d;
endmodule

module v4_dff_procs(input clk, input d, output q);
  wire [2000:0] s;
  assign s[0] = d;
  genvar i;
  generate
    for (i = 0; i < 2000; i = i + 1) begin : st
      v4_dff f(.clk(clk), .d(s[i]), .q(s[i + 1]));
    end
  endgenerate
  assign q = s[2000];
endmodule
