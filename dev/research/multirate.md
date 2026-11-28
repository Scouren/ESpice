# Multirate transient: measured potential and a linear prototype

Scope: whether ESpice's transient would gain from multirate stepping, and
what an opt-in prototype (`.options multirate=1`) costs and guarantees today.
Every number below was measured on this branch (`wp/multirate`) with a
Debug build (`-Doptimize=Debug -Dgpu=false`), from counts the code prints;
no wall-clock time is claimed.

Sources opened: V. Savcenco, W. Hundsdorfer, J. G. Verwer, "A multirate
time stepping strategy for stiff ordinary differential equations", BIT 47
(2007) 137-155 (CWI copy, ir.cwi.nl/pub/11555), Sec. 1, 2.3, 3.1.1-3.1.4,
3.2, Lemma 3.1, eqs. (3.1)-(3.15). Gear and Wells (1984) and Verhoeven et
al. (2008) were not opened; anything said about them here is unverified.

## 0. What the source prescribes (Savcenco et al. 2007)

- Sec. 3.1.1: take one step of the time slab for all components; the
  components whose local error estimate exceeds the tolerance form J1 and
  are recomputed with two steps of half the size; J2 (still failing at
  either sub-point) with four; and so on until the estimator passes. The
  values of non-refined components at intermediate times come from
  interpolation of the slab's ends (linear and quadratic both tried; "nearly
  identical results"). With an order-p method, interpolation of order p-1
  "often produces an order of accuracy equal to p".
- Eq. (3.5): work per unit time of a slab with refinement sets of sizes
  m_0 = m, m_1, ..., m_s is C = (m_0 + 2 m_1 + ... + 2^s m_s) / dt_n,
  work for m components taken proportional to m^r with r = 1 for banded
  solves.
- Lemma 3.1: refining is worth it only while m_l > rho m, rho = (1/2)^(1/r).
- Sec. 3.1.2: the next slab is 2^s tau*, tau* the single-rate step estimate.
- The paper does not correct the slow components after a refinement, and
  says nothing about conservation at the interface.

## 1. Stage 1: the probe (`ESPICE_MULTIRATE_PROBE`)

Implementation: `src/analysis/tran/fastset.zig`. `fastset.drive` is
`Sim.drive` with its numerics routed through `ProbeOps`, which calls
`HostOps` for every answer and, at the acceptance bound of each attempt
(the `bound` call whose method is the attempt's own), classifies every
unknown by its own CKTterr bound (`fastset.stateBound`, the per-state
replay `integrator.diagnoseBound` uses). The tally is kept only once the
step commits. Reporting only: the test "multirate: the probe leaves the
waveform bit for bit" compares the result bytes with the plain run.

Definitions (per accepted step that ran an LTE, weighted by steps):

- fast set: unknowns (rows), LTE charge states (the device charge tape when
  live) and device instances whose bound is under 2x the step taken
  (`fastset.level` == 0). A chargeless row (source branch, resistive node)
  takes the level of its fastest neighbour in the pattern (one hop); an
  instance takes its fastest row's.
- level L of a component: floor(log2(bound/dt)) capped at 6, and capped
  again at the level the step ceiling `effective_dt_max` allows (nothing
  steps past the ceiling under any driver).
- work model: W = I + F per single-rate step, I device instances, F refactor
  multiply-adds (the sparse LU's sum over U entries of the L column each
  updates, `direct.parWorthIt`'s count), a level's share of F in
  proportion to its unknowns. `ideal` steps each component at its own rate
  (2^-L of the steps). `recursive` is Savcenco's eq. (3.5) with M = 6
  levels: a level-L component is computed at every refinement level from 0
  to M - L, i.e. (2^(1-L) - 2^-M) of the steps. Saving = W_single / W_mr.

### 1.1 Gate 1: measured fast-set fractions and estimated savings

Command, per deck (no `.hdl`: plain; the mixed deck through `erun`):
`ESPICE_MULTIRATE_PROBE=1 zig-out/bin/espice <deck>.sp`, the probe line
from stderr. "default" is the deck as written (ngspice's ceiling
min(tstep, span/50)); "duration" appends `.options tran_ceiling=duration`
(ceiling span/10), so the LTE rather than the ceiling sets the steps.

| Deck | ceiling | steps | n | inst | F | fast rows | fast states | fast inst | fast-row hist (0, <=1, <=5, <=10 %) | save ideal | save recursive |
|---|---|---|---|---|---|---|---|---|---|---|---|
| mixed_tff_ladder (`.v` TFF on 50 fF + 400-cell RC ladder) | default 1 ns | 966 | 406 | 805 | 403 | 0.005 % | 0.005 % | 0.008 % | 946, 20, 0, 0 | 4.02x | 2.07x |
| mixed_tff_ladder | duration | 926 | 406 | 805 | 403 | 0.003 % | 0.003 % | 0.004 % | 916, 10, 0, 0 | 39.06x | 28.10x |
| tran/device_mos6_inverter (4-stage chain) | default | 313 | 45 | 98 | 327 | 0.227 % | 0.071 % | 0.179 % | 290, 0, 20, 3 | 1.03x | 0.52x |
| tran/device_mos6_inverter | duration | 76 | 45 | 98 | 327 | 3.363 % | 1.665 % | 5.263 % | 29, 0, 31, 8 (+8 in <=25 %) | 4.24x | 2.19x |
| stress/scaling_inverter_chain_256 | default | 1045 | 261 | 770 | 1286 | 2.867 % | 0.364 % | 32.93 % | 80, 4, 936, 25 | 1.34x | 0.67x |
| stress/scaling_inverter_chain_256 | duration | 1045 | 261 | 770 | 1286 | 2.867 % | 0.364 % | 32.93 % | 80, 4, 936, 25 | 5.87x | 3.08x |
| tran/device_mesa_oscillator_fast (ring, tmax 20 ps) | deck's 20 ps | 319 | 148 | 57 | 1230 | 0 % | 0 % | 0 % | 319, 0, 0, 0 | 1.06x | 0.53x |
| rc_ladder_1000 (driven at one end) | default 0.4 ns | 103 | 1003 | 2001 | 1002 | 0.349 % | 0.338 % | 0.360 % | 70, 21, 12, 0 | 1.90x | 0.96x |
| rc_ladder_1000 | duration | 79 | 1003 | 2001 | 1002 | 0.981 % | 0.967 % | 1.003 % | 34, 21, 24, 0 | 4.97x | 2.59x |
| two_timescale_1000 (1 fast cell + 1000 slow) | default 4 ns | 606 | 1006 | 2004 | 2004 | 0.078 % | 0.039 % | 0.059 % | 368, 238, 0, 0 | 7.44x | 3.95x |
| two_timescale_1000 | duration | 606 | 1006 | 2004 | 2004 | 0.078 % | 0.039 % | 0.059 % | 368, 238, 0, 0 | 29.51x | 19.17x |

The decks of this work are in `src/tests/multirate.assets/` (generated by
the script recorded in this note's history; each names its parameters in
its header).

Arithmetic, two_timescale_1000 at the duration ceiling (the probe prints
the sums): F/n = 2004/1006 = 1.992. rows_by_level = {476, 120, 200, 19318,
160680, 63330, 365512}, inst_by_level = {714, 180, 300, 38382, 320220,
126189, 728439}. Level work w_L = inst_L + 1.992 rows_L = {1662, 419, 698,
76864, 640301, 252346, 1456560}. Recursive weights 2^(1-L) - 2^-6 =
{1.984, 0.984, 0.484, 0.234, 0.109, 0.047, 0.016}, so W_rec = 3298 + 412 +
338 + 18015 + 70033 + 11829 + 22759 = 126684 (printed 1.2668e5).
W_single = steps (I + F) = 606 x (2004 + 2004) = 2428848. Saving
2428848 / 126684 = 19.17x.

What the table says:

- Gate 1 passes: five decks show a recursive (Savcenco eq. 3.5) saving
  above 2x: two_timescale_1000 (3.95x at its own ceiling, 19.2x at
  duration), mixed_tff_ladder (2.07x, 28.1x), rc_ladder_1000 (2.59x at
  duration), the 256-stage inverter chain (3.08x at duration) and the
  4-stage mos6 chain (2.19x at duration).
- The fast set as the brief defines it (bound under 2x the step) is tiny
  everywhere: under 3 % of the unknowns on the mean step, and 0 % on the
  ring oscillator, whose 20 ps tmax sets every step. The saving comes from
  the slow end: most components could step 8 to 64 times longer.
- The step ceiling decides most of it. At ngspice's default ceiling
  (min(tstep, span/50)) every deck but two_timescale and the mixed deck
  is at or below 1x recursive: the steps are pinned by the ceiling, not by
  any component's error, and no driver can lift a component past it.
- The mixed deck's steps are set by the digital block's breakpoints (966
  steps for 20 clock edges), not by the LTE. The estimate assumes a
  breakpoint limits only the components it drives; under the prototype's
  driver (one breakpoint list, macro steps land on every breakpoint) that
  saving is not reachable. Local events are a precondition (section 5).
- The 256-stage chain's 33 % fast instances is the one-hop closure of the
  chargeless supply rail: vdd takes its fastest neighbour's level and
  every PMOS touches vdd. A source-held rail should not join the fast set;
  the estimate for that deck is therefore pessimistic.

## 2. Stage 2: the linear prototype (`.options multirate=1`)

Status: WIP. Committed as a `WIP:` commit; type-checks (`zig build check`
exit 0 before the last two edits); the two-timescale test passes, the RC
ladder test fails its accuracy oracle. The last edit (slab-end movement
regrowth, `slab_ratio = 16`) was never built.

Implementation (`src/analysis/tran/multirate.zig`, `subsystem.zig`):

- `drive` is `Sim.drive` with numerics through `MrOps` (every call is
  `HostOps`' except `bound` and `advance`). `admit` refuses (error
  `MultirateUnsupported`) GPU, VPI, stateful charge, delay lines, gear,
  tangents, `--emir`, digital devices and any batch without a constant
  Jacobian other than vsource/isource. Lanes and GPU lanes run each query
  alone under the option (`tran.runLanes`, `tran.runGpuLanes`).
- Acceptance (`Mr.acceptBound`): per-row CKTterr bound; rows failing
  0.9 dt are the fast set F, closed over chargeless rows; |F| > n/2
  rejects as single-rate (Lemma 3.1, r = 1).
- `Mr.fine`: F alone re-integrated over the slab with its own LTE, slow
  columns linearly interpolated (trap) or held at the end value (BE), on a
  sub-system LU of F's rows (`Subsystem`), landing on device breakpoints.
- `Mr.refine`: the slow set re-solved at the slab end with the fine-grid
  integral of the F->S coupling replacing the macro endpoint rule
  (corr = ag0 (J - E)), alternated with `fine` until the interface charge
  gap is under chgtol (at most 8 passes).
- Slab size (`slabBound`): the bound after the n/16 smallest, at most
  `slab_ratio` x the smallest (Savcenco Sec. 3.1.2 in spirit).
- Local events: `Circuit.bp_hidden` hides device breakpoints from
  `Sim.end` while the driver runs; substeps land on them
  (`Circuit.nextDeviceBreakpoint`, `src/analysis/circuit_devices.zig`).

Measured (test binary of `zig build test -Dtest-roots=analysis,espice
-Dtest-filter=multirate:`, decks with `.options tran_ceiling=duration`,
reference = single-rate at reltol 1e-4, abstol 1e-13, vntol 1e-7,
chgtol 1e-15; unknowns solved = n per full Newton solve + set size per
sub-system solve):

| Deck | run | steps | unknowns solved | max node error vs reference | interface gap |
|---|---|---|---|---|---|
| two_timescale_1000 | single-rate | 607 | 1,342,004 | 1.152e-2 V | - |
| two_timescale_1000 | multirate | 21 macro, 76 substeps | 54,792 (24.5x fewer) | 2.112e-2 V (tol 2.305e-2) | 0 (no interface) |
| rc_ladder_1000 | single-rate | 80 | 160,480 | 9.043e-3 V | - |
| rc_ladder_1000 | multirate (LTE regrowth build) | 22 macro, 141 substeps | 118,728 | 3.852e-1 V: FAILS | 1.19e-14 C (chgtol 1e-14): FAILS |
| rc_ladder_1000 | multirate, hold (negative control) | 21 macro, 493 substeps | 297,108 | 9.162e-1 V | 1.98e-12 C |

The negative control is red as required (hold: 0.92 V error, gap 2e-12 C).
The ladder's own oracle is red: a macro trap step of several ns over a
1 ps-per-section diffusion leaves slow nodes ahead of the front wrong
(0.39 V at n15, t = 12.05 ns) while their macro-grid LTE passes (trap is
not L-stable; Savcenco uses L-stable ROS2, Sec. 2.2).

## 3. Accuracy contract with the option on

With the option on today: only the two-timescale deck meets the oracle,
at a tolerance of 2x the larger of the deck tolerance and the single-rate
run's own global error (1.83x observed). The waveform holds macro points
only (substeps are not recorded), and `.meas` sees only macro points. No
contract is claimed for coupled diffusive circuits (the ladder fails).

## 4. What the driver costs today, and why

Per refined slab: one full Newton solve (2 x n unknowns), per relaxation
pass the fast substeps (2 x |F| each) and a slow re-solve (2 x |S|), plus
O(n) device evaluation per substep (every device is still evaluated;
Stage 3 was not started), an O(n log n) sort per acceptance
(`slabBound`), and a fresh symbolic LU per fast-set change
(`Subsystem.build`).

## 5. Next steps, with expected gain

1. Build and run the last edit (`Mr.acceptBound`: slow unknowns that move
   past their Newton tolerance from the macro solution join F;
   `slab_ratio` 16) on rc_ladder_1000. If still red: macro step under BE
   (L-stable) or a buffer of graph hops around F.
2. Split `multirate.zig` (633 lines) below 500: move `Mr` to its own file.
3. Record substeps in the waveform.
4. Stage 3: evaluate only instances touching F in substeps.
5. Expected gain where events are local and the ceiling is not binding:
   the Gate 1 recursive estimates (2-28x); measured 24.5x fewer unknowns
   solved on two_timescale_1000.
