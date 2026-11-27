* Verilog free-running clock into an RC: the Thevenin driver (rout = 1 kohm)
* ramps 0 <-> 5 V over trise = tfall = 0.2 ns at every 5 ns edge, into
* C1 = 1 pF (tau = 1 ns); 40 edges, 5 ns to 200 ns.
* Oracle (analytic): over a source segment u(s) = u0 + S s, an RC low-pass
* gives v(s) = u(s) - S tau + (v0 - u0 + S tau) exp(-s/tau), applied
* segment by segment from v(0) = 0 (src/tests/stepmachine.zig).
.hdl "v_clk.v"
N1 y ck
.model ck v_clk rout=1k trise=0.2n tfall=0.2n
C1 y 0 1p
.tran 1n 205n
.end
