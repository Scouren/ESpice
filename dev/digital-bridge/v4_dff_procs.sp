* V4 reproducer: 2000 single-flip-flop processes (stack overflow in initState)
* and d into one 2000-stage chain; VerA 0bc0092 fails it the same way.
.hdl "v4_dff_procs.v"
Vclk clk 0 PULSE(0 5 5n 1n 1n 4n 10n)
Vd d 0 DC 5
N1 clk d q fm
.model fm v4_dff_procs
Rl q 0 1k
.tran 0.1n 100n
.end
