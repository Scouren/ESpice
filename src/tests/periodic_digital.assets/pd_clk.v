`timescale 1ns/1ps
// Free-running clock: y toggles every 500 ns, a 1 us period.
module pd_clk(output reg y);
  initial y = 1'b0;
  always #500 y = ~y;
endmodule
