`timescale 1ns/1ps
// D2, the variant: d2_plain plus a free-running 1 ns internal clock feeding
// a counter that drives no output. No pin can tell the two apart.
module d2_clock(input a, output reg q);
  reg c;
  reg [7:0] n;
  initial begin
    q = 1'b0;
    c = 1'b0;
    n = 8'd0;
  end
  always #1 c = ~c;
  always @(posedge c) n <= n + 8'd1;
  always @(posedge a) q <= ~q;
endmodule
