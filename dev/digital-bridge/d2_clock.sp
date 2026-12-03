* D2 (clock): a toggle flip-flop on an analog clock into an RC load
* Oracle (metamorphic): d2_plain.sp and d2_clock.sp differ only in an
* internal clock no output reads, so v(q) agrees within 1e-9 V at common
* times and the accepted-step counts are equal.
.hdl "d2_clock.v"
Va a 0 PULSE(0 5 5n 1n 1n 9n 20n)
N1 a y tm
.model tm d2_clock
R1 y q 1k
C1 q 0 1p
.tran 2n 200n
.end
