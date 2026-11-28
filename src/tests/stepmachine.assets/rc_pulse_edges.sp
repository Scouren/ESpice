* PULSE-driven RC with 52 edges: 0 <-> 1 V over 0.1 us ramps every 1 us
* from 1 us, behind 1 kohm into 1 nF (tau = 1 us), to 53 us.
* Oracle (analytic): the piecewise-linear source's RC response, segment by
* segment (src/tests/stepmachine.zig `pwlRc`). The method comes from the
* test, which appends `.options method=...`.
Vin in 0 PULSE(0 1 1u 0.1u 0.1u 0.9u 2u)
R1 in out 1k
C1 out 0 1n
.tran 1u 53u
