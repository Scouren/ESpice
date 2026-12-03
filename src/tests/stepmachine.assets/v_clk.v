`timescale 1ns/1ps
// A free-running clock: y starts at 0 and toggles every 5 ns.
module v_clk(output reg y);
  initial y = 1'b0;
  always #5 y = ~y;
endmodule
