* D3: a divide-by-8 counter clocked by a 50 MHz sine (no source
* breakpoints), its MSB into 1 kohm
* Oracle (analytic): clk = 2.5 - 2.5 cos(2 pi 50e6 t) rises through
* vth = 2.5 V at t = 5 + 20 k ns (k = 0, 1, ...); n counts from k = 0, so q
* toggles at k = 3, 7, 11, 15: 65, 145, 225, 305 ns. Each output
* ramp starts at most ttol = 20 ps after its crossing.
.hdl "d3_div8.v"
Vclk clk 0 SIN(2.5 2.5 50MEG 0 0 -90)
N1 clk q dm
.model dm d3_div8
Rl q 0 1k
.tran 0.1n 350n
.end
