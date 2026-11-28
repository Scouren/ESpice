* V4: the per-step cost split of a 2000 flip-flop design clocked by an
* analog input (device.zig's `profile` flag prints it)
.hdl "v4_ff2000.v"
Vclk clk 0 PULSE(0 5 5n 1n 1n 4n 10n)
Vd d 0 DC 5
N1 clk d q fm
.model fm v4_ff2000
Rl q 0 1k
.tran 0.1n 100n
.end
