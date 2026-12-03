`timescale 1ns/1ps
// V4: 2000 flip-flops clocked by the analog input: a 2000-bit register
// shifting in d xor its last bit, so every clock edge moves many bits.
module v4_ff2000(input clk, input d, output q);
  reg [1999:0] r;
  initial r = 2000'd0;
  always @(posedge clk) r <= {r[1998:0], d ^ r[1999]};
  assign q = r[1999];
endmodule
