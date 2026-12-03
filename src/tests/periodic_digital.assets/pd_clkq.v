`timescale 1ns/1ps
// Clock with a 1 us period whose edges sit at 250 ns and 750 ns, a quarter
// period away from t = 0, so no edge falls on a period seam.
module pd_clkq(output reg y);
  initial y = 1'b0;
  always begin
    #250 y = 1'b1;
    #500 y = 1'b0;
    #250;
  end
endmodule
