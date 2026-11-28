* D2's analog twin: the flip-flop of d2_plain.sp replaced by the source its
* D2A bridge is. The clock rises through vth = 2.5 V at 5.5 + 20 k ns; q
* toggles there and its ramp starts ttol/2 = 10 ps later (trise = tfall =
* 1 ns, rout = 1 ohm, 0 to 5 V), so q is a 40 ns PULSE behind 1 ohm.
* Oracle (twin): v(q) of d2_plain.sp agrees with this deck's, and the two
* take the same order of accepted steps: the bridge costs no more than the
* behavioural source a designer would write in its place.
Va a 0 PULSE(0 5 5n 1n 1n 9n 20n)
Vq ys 0 PULSE(0 5 5.51n 1n 1n 19n 40n)
Rout ys y 1
R1 y q 1k
C1 q 0 1p
.tran 2n 200n
.end
