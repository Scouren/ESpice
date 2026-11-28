* Lossless LC phase and energy conservation
* Expected results: the corpus deck tran/lc_energy_trap.expected.json (analytic), copied with method=trbdf2.
L1 out 0 1m
C1 out 0 1u
.ic v(out)=1
.tran 10n 1m 0 10n uic
.options method=trbdf2 reltol=1e-7
.end
