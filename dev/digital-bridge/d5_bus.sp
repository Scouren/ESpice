* D5: a skewed bus, 8 bits 1 ps apart every 10 ns, ttol = 20 ps
* Oracle (count): with the 20 ps merge window each bus update is one
* landing at its last bit (plus the ramps' common end).
.hdl "d5_bus.v"
N1 q7 q6 q5 q4 q3 q2 q1 q0 bm
.model bm d5_bus ttol=20p
R7 q7 0 1k
R6 q6 0 1k
R5 q5 0 1k
R4 q4 0 1k
R3 q3 0 1k
R2 q2 0 1k
R1 q1 0 1k
R0 q0 0 1k
.tran 0.1n 100n
.end
