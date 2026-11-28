* D4: verilog_tff_hysteresis's flip-flop on a 100-edge clock
* Oracle (analytic): 100 rising crossings of 3 V at 5.6 + 10 k ns
* (k = 0..99), each toggles q once; the falling ones wake nothing.
.hdl "../../tests/conformance/tests/netlist/hdl/verilog_tff_hysteresis.assets/v_tff.v"
Vclk clk 0 PULSE(0 5 5n 1n 1n 4n 10n)
N1 clk q tffm
.model tffm v_tff vhys=1 ttol=0.5p
Rl q 0 1k
.tran 0.1n 1004n
.end
