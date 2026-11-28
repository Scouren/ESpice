`timescale 1ns/1ps
// D5: an 8-bit register whose bits change 1 ps apart, every 10 ns.
module d5_bus(output reg [7:0] q);
  integer k;
  initial begin
    q = 8'd0;
    forever begin
      #10;
      for (k = 0; k < 8; k = k + 1) begin
        q[k] = ~q[k];
        if (k < 7) #0.001;
      end
    end
  end
endmodule
