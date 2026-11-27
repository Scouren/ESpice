- `--tangents` prints `d(<card>)/d(<param>): OpVarTangentUnavailable (...)` for a `.meas` card that reads a device operating-point variable (`@m1[gm]`), and `espice_copy_point_tangents` gives NaN for it, while a probe card beside it keeps its slope. The optimizer and `.wcd` take their Jacobian by finite differences for an analysis with such a card. Before, the tangent left out the variable's direct derivative: `d(gmv)/d(wm)` printed 0, and an optimizer goal of gm = 2 mS on a level-1 NMOS stopped at `wm` = 10, where the hand solution is 40 and the finite-difference run reached 39.9998.
<!-- bdf24258 ; numbers from: commit body -->
- A default `.sens ... ac` or `.acmatch` (no variation block) publishes no column for a parameter whose AC derivative ESPice does not model (a parameter of a device whose small-signal entries depend on frequency, or one with an `ac=` value), and one warning tagged `[ac-unmodelled]` names them all by card; a variation block that names one fails with `UnmodelledAcSensitivity`. Before, such a column read 0: `v(t1:td)` was 0 where the `.ac` central difference is -2.462109107e8 - 3.388802461e8j at 100 MHz.
<!-- f990fbcd ; numbers from: commit body -->
- An allocation failure while a transient sets up its tangent waveforms returns `OutOfMemory` with nothing leaked, where it freed part of a slice it had allocated whole.
<!-- 630993fc ; numbers from: diff (no number) -->
- `.trannoise` that stops short of its stop time fails with `TimestepTooSmall`, as `.tran` does, and its first step obeys `dt_max` and the stop time. Before, where `.tran` printed `TimestepTooSmall`, `.trannoise` published 4 of 11 points and exited 0.
<!-- 0dcbcb34 ; numbers from: diff (test comment "Deck check") -->
- `espice_release_points` frees each point's tangent rows and tangent-step table with the point: 35 released batches grew the Problem's arena by 52682 bytes with `tangent_step` set and by 0 without it, before this change (measured).
<!-- b95d0154 ; numbers from: diff (test comment "Red at b788538d") -->
- `.matex` refuses a circuit whose stamp moves with x, keeps a delay history or runs a digital engine with `MatexNonlinearCircuit`, and a march that ends short of the stop time fails with `MatexDidNotConverge`. Before, a diode clamp marched as a linear circuit: v(out) reached 5.000 V where ngspice 44.2 `.tran` settles at 0.6929 V.
<!-- 3596e653 ; numbers from: diff (test comment) -->
- `--emir` on a `.step temp` point writes the temperature that point ran at, where its document held `"temp": null`, and `Options.point.emir` in the Zig and C API runs on the CPU as a deck's `emirfile` does, where it kept the `auto` backend; an explicitly requested GPU with it fails with `EmirNeedsCpu` (#237).
<!-- f800cebb ; numbers from: diff (no number) -->
- When a split GPU lane batch's tape builder fails `GpuLanes.init`, the other slices stop waiting at once, where they waited until the builder had run its own lanes on the CPU.
<!-- bfc1201d ; numbers from: diff (no number) -->
- A delay line whose echo table is full (256 pending echoes) gives a new echo the slot of an echo that has passed, where it dropped the new echo, so every source corner's arrival at the far end is a time point, late periods included (deck check: a 2-period run lands 4 of 4 arrivals in each period).
<!-- 54ea4cae ; numbers from: diff (test comment) -->
- Monte Carlo statistics and `--measures` count a run as a trial only when its variant row is a `monte` row, so a `.step` over a parameter named `monte` is no Monte Carlo run. Before, its three points were read as trials (`n: 3`), because their plot names held `(monte=`.
<!-- a6848df6 ; numbers from: diff (test comment "Red at b788538d") -->
- A Verilog-A `$bound_step` caps the next step after every accepted point, whichever branch of step control chose it (Verilog-AMS LRM 9.17.2). Before, a T line with a 1 pF load, TD = 1 ns and a 0.25 ns bound took 62 of 906 steps above the bound.
<!-- ff951b41 ; numbers from: diff (test comment "Deck check") -->
- After a multi-GPU lane split, a pooled worker thread gets its own device ordinal back, where it kept the ordinal of the slice it had run and later tasks on it used that device.
<!-- 3876271e ; numbers from: diff (no number) -->
- With `--lanes` and more than one worker, AC-family rows form no CPU lane batch and run in parallel. Such a batch ran its members one after another on one worker: four `.step` points at `--jobs=4` took 10.8-15.3 s with `--lanes` against 5.1-6.3 s without (measured, user/wall 0.96 against 2.5-2.9).
<!-- 7e0d5302 ; numbers from: diff (code comment) -->
- Driven `.hb`, `.hbac`, `.hbxf`, `.hbnoise`, `.hblin` and `.qpss` start their harmonic balance from the session's operating point, with its `.nodeset` rows and its ladder, where each solved its own DC point from zero.
<!-- f0d6a6a3 ; numbers from: diff (no number) -->
- With `--lanes`, `.op` rows share a lane batch only when their Newton starts alike (the deck's guess, the warm point or cold), so each row's operating point is bitwise its run alone. Before, a warm row and a cold one (a row at another temperature) could share a batch, which solves every lane from one start.
<!-- 7a58df44 ; numbers from: diff (no number) -->
- `.pac` and `.pxf` about a `.pss` whose shooting did not converge print `Warning: pac: shooting did not converge; the transfer is about its last period` (or `pxf:`) and add ` (PSS not converged)` to the plot name, as `.pnoise` does, where they published the plot with no sign of it.
<!-- 33911e3c ; numbers from: diff (no number) -->
- A query in a lane batch that never reached it ends with its batch leader's error (such as `OutOfMemory`), where it ended with `QueryCancelled` though nobody cancelled it.
<!-- d88a5adb ; numbers from: diff (no number) -->
- A multi-tone `.hbxf` whose output is ground gives zero transfers, as the one-tone path does, where it drove the ground row.
<!-- 9d5c95ee ; numbers from: diff (no number) -->
- `.acmatch` and `.sens ... ac` linearize and sweep the AC system in the AC analysis state, so a delay, a transmission line or an `idt` stamps its small-signal form. Before, they solved a line in its DC form: v(b) was 2/3 + 0j at every frequency where ngspice 44.2 `.ac` gives 5.393446629166e-01 - 3.91856834862e-01j at 100 MHz.
<!-- ae89d102 ; numbers from: diff (test comment) -->
- `.acmatch` with no AC source publishes `acm_mag`, `acm_phase`, `acm_re` and `acm_im` as 0, where `acm_mag` and `acm_phase` were 0/0 = NaN.
<!-- c8fcb21e ; numbers from: diff (test comment) -->
- A cold `.mc` or `.temp` lane of a deck with `.nodeset` rows takes the operating point's own solve, which forces the rows, as `.op` does; it ran the lanes' plain Newton without them. On two cross-coupled level-1 inverters under `.nodeset v(q)=5 v(qb)=0`, a zero-variation trial lands at v(q) = 5, v(qb) = 0.123821, as ngspice 44.2 `.op` does (5.000000, 0.1238205).
<!-- 20e5b992 ; numbers from: diff (test comment) -->
- An `.sp` query is refused with `InvalidQueryOptions` before it solves when it is a `.net` outside its documented form (`lin` set, no group delay, no noise, at most two ports) or a balanced query past 16 legs. Before, a `.net` with group delay built through the API read `x[4294967295]` and stopped on an index out of bounds, and a 17-leg query passed admission and failed inside the frequency loop with no card line.
<!-- 69cefc52, eb1c28a5, 511f64f1 ; numbers from: diff (test comments) -->
- A `.dcmatch` or `.acmatch` variation table with an unlabelled group that has no member fails with `InvalidVariation`, where naming the group read its first member, which does not exist.
<!-- 69792705 ; numbers from: diff (no number) -->
- A device card binds no field in VerA's own namespace (a name ending `__` or `__retained`, and `su_ok`): `r1 a 0 1k tc1=1e-3 temperature__=400.15` ran the resistor at 127 °C (-0.909 mA for -1 mA), where ngspice 44.2 stops with "unknown parameter (temperature__)". The five `$simparam` fields (`nom_temp__`, `reltol__`, `abstol__`, `vntol__`, `gmin__`) can still be named on a card, a known gap; the host overwrites them after the card.
<!-- 5b5031ec ; numbers from: diff (test comment) -->
- Releasing a `.mc` query that ran split into lane rows (from two trials) frees its lane rows and its operating point with it, where they kept their executors.
<!-- dd88b1eb ; numbers from: diff (no number) -->
- `.pac`, `.pxf`, `.pnoise`, `.hbac`, `.hbxf`, `.hbnoise`, `.hblin` and `.phasenoise` refuse a circuit with a digital device type with `DigitalDeviceUnsupported` and a warning naming the type, as `.pss` does; six of them published rows.
<!-- 5a906d29 ; numbers from: diff (test comment in a708de4e) -->
- An allocation failure inside a pinned JFNK solve, or in its preconditioner's factor, returns `OutOfMemory` to the caller, where the solve went on along another numerical path (#83).
<!-- b8d55652 ; numbers from: diff (no number) -->
- `.qpss` starts from the static operating point, as `.hb` does, so a node with no DC path refuses it with `FloatingNode`, where it was admitted and the run exited 0.
<!-- 50ff3137 ; numbers from: diff (test comment "Red at b788538d") -->
- `--format=psf` writes one `VALUE` section for every point, gives each value its own type when there is no sweep (no `TRACE` section then), and writes every number with a signed exponent (`1.5e+0`), as psf_utils 1.11 reads it. Before, it wrote a `VALUE` section per point, a `TRACE` section without a `SWEEP`, and bare exponents (`1e0`).
<!-- 02f655a0 ; numbers from: diff -->
- Touchstone files of three ports and more put the frequency at the head of the first matrix row and hold at most four pairs to a line (Touchstone 1.1, "Data Lines" and "3-port and 4-port networks"), where the frequency stood on a line of its own, which scikit-rf 2.2.0 refuses ("cannot reshape array").
<!-- c6bed907 ; numbers from: diff (test comment) -->
- A `.meas` clause such as `TD=` that names an earlier `PARAM` card reads that card's value, in the printed listing and in `--measures` alike, as ngspice 45 does (`wd = 4.50000e+00` for `when v(a)=1 td=2.6`). Before, `PARAM` cards were evaluated after every other card, so the clause read the card before it had a value.
<!-- bef44822 ; numbers from: diff (test comment) -->
- A `.biaschk` or `.check irdrop` excursion is clipped to the window it is checked in: it starts no earlier than the window's start and ends no later than its end, where it was measured from where the waveform left the band, inside the window or not.
<!-- 40f9a038 ; numbers from: diff (no number) -->
- A `.dout` state expected at a time outside the run is a violation whichever state is expected, where with one threshold (`VTH`) an expected 0 passed.
<!-- fda7cf0c ; numbers from: diff (no number) -->
- A query built through the API is held to the frontend's rules: a `.dc` temperature sweep (either axis, or an explicit point list) below absolute zero, and an `.hblin` that `.hbac`'s harmonic, size or frequency checks refuse (such as zero harmonics), fail with `InvalidQueryOptions`, where both passed.
<!-- cc4e86c0 ; numbers from: diff (no number) -->
