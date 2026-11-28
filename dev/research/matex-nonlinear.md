# `.matex` on nonlinear circuits: exponential Rosenbrock (exprb32)

Scope: `src/analysis/tran/exprb.zig` (new), `src/analysis/tran/krylov.zig`
(the R-MATEX kernel, moved out of `matex.zig` unchanged), and the dispatch
in `src/analysis/tran/matex.zig`. Tests: `src/tests/matex_nl.zig` with its
decks in `src/tests/matex_nl.assets/`. All counts below were measured on
this branch in Debug builds; no wall-clock claims.

## 0. What `.matex` did with a nonlinear deck before this change

It was neither refused nor linearized at the operating point. `matex.run`
evaluated the circuit once at x_op to take G and C, then took the source
vector as b(t) = -F(0, t), an evaluation **at x = 0**, and integrated
C x' + G_op x = b(t). The true linearization at x_op is
C x' + G_op (x - x_op) + F(x_op, t) = 0, which differs by the constant
F(x_op) - G_op x_op + F(0): for a diode, I_d(v_op) - g_d(v_op) v_op,
nonzero at any forward bias. So the run left its own operating point and
then kept the Jacobian frozen there (code reading of `matex.zig` at
fdb6ca6).

Measured, by running this branch's tests against fdb6ca6's `matex.zig`
(the same build, only that file swapped):

| test | before (fdb6ca6) | after |
|---|---|---|
| X2 error at t = 1, h = 1/8 and 1/16 | 1.756e-1 both: no convergence | 9.284e-5, 1.065e-5 |
| X3 diode clipper worst | 83.5 | 0.012 |
| X3 rectifier worst | 142.7 | 0.024 |
| X3 MOS inverter worst | 1065.6 | 0.050 |
| X3 RC line + diodes worst | 148.5 | 0.250 |
| nonlinear charge, delay line, switch | ran, no refusal | refused |

**X1, linear decks untouched.** A golden test hashes (Wyhash, every f64
bit) the MATEX rows of the five `matex/` corpus decks. The hashes were
recorded from fdb6ca6's `matex.zig` and match on this branch. The golden
caught a dispatch bug before the first commit: `vsource` and `isource`
declare no constant Jacobian, so every `.matex` deck with a source,
linear ones included, had gone to the new path. The corpus had passed
anyway, since that path is accurate. Linear is now "every batch has a
constant Jacobian or is an independent source" (`matex.linear`). The R-MATEX
kernel moved to `krylov.zig` with its arithmetic unchanged. The linear path
calls it with `tol_vec = null`, which keeps the old posterior.

## 1. The scheme as implemented

The MNA DAE is d/dt q(x) + F(x, t) = 0, with F the residual-current plane,
G = dF/dx and C = dq/dx (`Circuit.eval`: `rhs`, `g_vals`, `c_vals`). F splits
as F = I(x) - b(t), b the independent sources.

At an accepted point (t_n, x_n), with A = -C^-1 G_n (never formed) and the
source secant d = (b(t_n + h) - b(t_n)) / h:

1. **Exponential Rosenbrock-Euler stage.**
   U = x_n + h phi1(hA) C^-1 (-F_n) + h^2 phi2(hA) C^-1 d.
   This is Hochbruck & Ostermann (Acta Numerica 19, 2010) eq. (2.53),
   the non-autonomous Rosenbrock-Euler step, with the time derivative v_n
   replaced by the secant of the sources over the step, as Zhuang, Yu,
   Kang, Wang & Cheng (DAC 2015, arXiv 1511.04515) eqs. (13)-(14) do for
   piecewise-linear sources. For PWL and PULSE sources between corners the
   two coincide.
2. **exprb32 completion.** With the nonlinear remainder at the stage
   N = -F(U, t_n + h) + F_n + G_n (U - x_n) - h d
   (Acta Numerica eq. (2.51) in these variables; the source part cancels
   exactly because d is the secant),
   x_{n+1} = U + 2h phi3(hA) C^-1 N.
   These are the coefficients of exprb32 (Acta Numerica, example 2.23:
   b1 = phi1 - 2 phi3, b2 = 2 phi3, embedded b1-hat = phi1), written in the
   reformulated form (2.48). exprb32 has order 3, and its embedded
   Rosenbrock-Euler solution has order 2 (Theorem 2.22 with Table 2.3).
3. **Error estimate.** x_{n+1} - U = 2h phi3(hA) C^-1 N, the gap between the
   order-3 solution and the order-2 one. The step passes when for every
   unknown |x_{n+1} - U|_i <= reltol * max(|x_n,i|, |x_{n+1},i|) + vntol
   (abstol on a branch-current row): the per-unknown scale of the Newton
   test, from the query's own `.options`. The next step is
   h * clamp(0.9 * err^(-1/3), 0.2, 5). A rejection (or a non-finite stage,
   or a Krylov space that did not converge) retries the same linearization
   with the smaller h. Source spots and `h_output_cap` (`tstep`) bound h, as
   on the linear path.

**Singular C.** Every h^k phi_k(hA) C^-1 v here is, up to the factor
(k-1)!, y(h) of C y' = -G_n y + v tau^(k-1) from y(0) = 0: the response to a
polynomial forcing. The response is
y(h) = expm(hA) (y(0) - y_p(0)) + y_p(h) with a polynomial particular
solution y_p built from G_n solves only (constant forcing r: y_p = -G^-1 r;
for the stage, a ramp; for the completion, a quadratic, whose coefficients
are a2 = G^-1 Q, a1 = -2 G^-1 C a2, a0 = -G^-1 C a1). C^-1 never appears:
the same cancellation the linear MATEX eq. 5 and Zhuang et al. eq. (23)
use. expm(hA) is applied with the R-MATEX operator S = (C + gamma G_n)^-1 C
exactly as the linear path applies it (`krylov.expApply`, unchanged code):
starting the Arnoldi space at S z removes the algebraic (C-null) components,
which the DAE's solution operator sends to zero, so H_m stays regular. On
algebraic rows the stage is one Newton step on the constraint at t_n + h
and the completion a second, chord step with G_n; the estimate there is
that chord correction.

**Cost per step and attempt.** Per accepted point: one device evaluation
(F_n, G_n), one factorization of C + gamma G_n and one of G_n (both skipped
by the solver when the values did not change), one G solve for G^-1 F_n.
Per attempt: one source evaluation (the circuit at x = 0, for b(t + h)),
one device evaluation at U, five G solves, and two Krylov builds (the
stage's expm, and the completion's, whose vector is small). No Newton
iteration. Retries reuse both factorizations. gamma stays
`Matex.gamma` (t_stop/1000 by default) for the whole run, so a retry never
refactors.

Two factorizations per step, not one: the brief asked for one, but the
particular solutions need G_n^-1, and Zhuang et al. factor G_n (their
invert Krylov uses G alone). Reusing a single factorization would need
either the invert-Krylov operator G^-1 C (whose H_m is singular on a
singular C, the #51 failure) or phi functions of S evaluated through
H_m^-1 on vectors that keep algebraic components (the same failure).

## 2. Charges

The first version restricts charge to be linear in x: C is taken at the
operating point and every later linearization compares its C plane to it
value for value. A move fails the run with `MatexNonlinearCharge` at that
step. So charge is conserved exactly as on a linear circuit: q(x) = C x +
const, and the scheme integrates C x' with the same C. A nonlinear
capacitor driven around a closed cycle (X4) is therefore refused, and the
refusal is the tested contract (`matex-nl: a nonlinear junction
capacitance is refused`). Treating a nonlinear q properly needs the
charge-remainder term d/dt[q(x) - C_n x] in N, which the stage cannot
observe without a second charge evaluation; not attempted.

## 3. What is refused, and why

`MatexUnsupportedDevice`, before the first step:
- VPI and digital (`.v`) engines: time only moves forward there, and the
  attempts rewind it.
- Newton-history devices (`advance_iteration`, `check_convergence`): they
  read the previous Newton iterate, and no Newton runs.
- Accepted-point state that is not charge state: delay lines
  (`commit_state`, `min_delay`, or history without `accept_q`, such as the
  T line) and switch latches. Their F changes between accepted points by
  something the step cannot see.

Admitted with a certificate: charge state (`accept_q`, the VDMOS path
latch, MOS1 `$prev` caps). After each accepted step the driver evaluates
the planes, runs `updateStates` + `stateCtl(.commit)`, and the next
linearization requires F, G and C to come out identical; otherwise
`MatexUnsupportedDevice`. A device asking for a step rejection from
`updateStates` is refused the same way.

Limiting devices are supported: `clearLimits` runs first, so every
evaluation reads x itself; limiting is a Newton aid and no Newton runs.

## 4. Accuracy contract and evidence

**Contract.** Per step, the exprb32-minus-Rosenbrock-Euler estimate is
held to a quarter of reltol * max(|x_n|, |x_{n+1}|) + vntol (abstol on a
branch-current row) in every unknown, and each expm's Krylov error to a
tenth of that (Saad's first-term a-posteriori estimate, checked per
unknown along v_{m+1}). The propagated solution is the order-3 one. The
quarter (`tol_share`) was set from a measurement: at a share of 1, the MOS
inverter deck ended 2.53x outside the X3 bound, because a driven
transition takes about 50 steps whose errors do not damp. Source curvature
between spots is not estimated: a SIN source is followed by its secant, so
`tstep` bounds that error as on the linear path.

**X2, order.** R = 1, C = 1 and a B source I = V^2 on one node from
v(0) = 1: v' = -v - v^2, v(t) = v0 e^-t / (1 + v0 (1 - e^-t)). Fixed steps
(tolerances of 1e30, so every step is `h_output_cap`), gamma = h, error at
t = 1:

| h | error | observed order |
|---|---|---|
| 1/8 | 9.284e-5 | |
| 1/16 | 1.065e-5 | 3.123 |
| 1/32 | 1.271e-6 | 3.067 |
| 1/64 | 1.551e-7 | 3.035 |

Theory: 3 (exprb32). Within 0.3: yes.

**X3, differential.** Each deck against the ordinary transient at
reltol 1e-4, vntol 1e-7, abstol 1e-13, Gear (BDF, L-stable), with TMAX a
tenth to a fiftieth of the step so linear interpolation of the reference
is far below the bound. Bound per point and node voltage:
7 * (1e-3 |v_ref| + 1e-6), trtol times the default Newton scale. "Worst" is
the largest ratio over every node voltage at every accepted point. The
ordinary `.tran` at the deck's default tolerance is measured against the
same reference as a baseline.

| deck | reference points | .matex points | .matex worst | .tran points | .tran worst |
|---|---|---|---|---|---|
| diode clipper (SIN 1 V, 1 kHz, 2 ms) | 40007 | 514 | 0.012 | 412 | 1.548 |
| diode rectifier + RC (SIN 2 V, 3 ms) | 60005 | 4907 | 0.024 | 608 | 20.960 |
| VDMOS inverter, 10 k load (PULSE, 2 us) | 20038 | 628 | 0.050 | 249 | 25.631 |
| 500-section RC line, 5 clamp diodes (PULSE, 3 ns) | 15017 | 338 | 0.250 | 320 | 99.917 |

Two oracle corrections were needed on the way, both recorded in the test:
the first reference sampled at a tenth of the step, and its interpolation
error at the inverter's knee was a large part of the bound; and with a
trapezoidal reference, the RC line's far nodes 10 ps after the input
corner disagreed by 3.5x the bound (3.3e-5 V against 8.4e-6 V at n340).
That run also had the shift-inverted Krylov posterior (section 1), so how
the 3.5 split between the two is not measured. With the Gear reference and
the per-unknown Krylov posterior together it is 0.250.

**X4, charge.** Refused, by contract (section 2); tested.

**X6, red before green.** With the stage's phi_1 replaced by the identity
(explicit linearized Euler, U = x_n + h C^-1(-F_n) + (h^2/2) C^-1 d, with C
read on its diagonal and the exprb32 completion kept), patched into the
working tree for one run and never committed:
- the order test observed 1.070 (error 3.760e-2 at h = 1/8, 1.791e-2 at
  1/16) and failed;
- X3 failed with `MatexDidNotConverge` on the diode clipper (explicit
  Euler is unstable on the stiff diode);
- the linear decks were unaffected (X1 hashes equal, `matex/` 5/5).

The green tree then passed all of them. A first red attempt read C as
`c0[0]`, which is not the diagonal slot, and failed with
`MatexDidNotConverge` before measuring an order. It is not counted.

## 5. Work counts (X5)

Same decks, `.matex` against `.tran` at the same (default) tolerance, one
run each with `ZP_TRAN_STATS=1 ESPICE_LANES=0` (the lanes driver prints no
stats). `.matex` counts are exact (`exprb.Counts`). For `.tran` the stats
line gives accepted steps, attempts and Newton iterations; each Newton
iteration is one device evaluation, one factorization (or a free bypass on
unchanged values) and one solve, so those three columns are bounded by
the Newton count, plus one charge-only device sweep per converged attempt
(dev/research/per-step-speed.md, section 0) not listed.

| deck | | accepted | rejected | device evals | source evals | factorizations | solves | Krylov dim mean / max |
|---|---|---|---|---|---|---|---|---|
| clipper | .matex | 513 | 22 | 1048 | 536 | 866 | 5296 | 0.97 / 1 |
| | .tran | 411 | 1 | 834 | - | <= 834 | 834 | - |
| rectifier | .matex | 4906 | 26 | 9838 | 4933 | 9812 | 49294 | 1.00 / 1 |
| | .tran | 607 | 0 | 1274 | - | <= 1274 | 1274 | - |
| inverter | .matex | 627 | 42 | 1923 | 670 | 1032 | 6601 | 0.96 / 1 |
| | .tran | 248 | 6 | 531 | - | <= 531 | 531 | - |
| RC line | .matex | 337 | 10 | 684 | 348 | 618 | 5711 | 4.24 / 15 |
| | .tran | 319 | 0 | 646 | - | <= 646 | 646 | - |

(`.matex` device evals include the inverter's 627 state certificates;
`source evals` are evaluations at x = 0.)

**Plainly:** at the same nominal tolerance the exponential path does more
work on all four decks. Steps: 1.06x (RC line), 1.25x (clipper), 2.5x
(inverter), 8.1x (rectifier). Device evaluations, counting source
evaluations: 1.6x to 11.6x. Factorizations: 0.96x (RC line) to 7.7x.
Triangular solves: 6x to 39x. It is also far more accurate on every deck,
by 130x to 870x on the worst-point metric: the ordinary transient at
default tolerance misses the 7x-Newton-scale bound by 1.5x to 100x. A
work comparison at matched accuracy, the ordinary transient tightened
until its worst ratio is below 1, was not measured.

## 6. Verdict

Not the default transient for any shape measured here. The linear MATEX
advantage (two factorizations for a whole run, steps bound only by
sources) does not survive nonlinearity: each step refactors both C +
gamma G_n and G_n, and the step is held by the device nonlinearity's error
estimate, not by stability. So the exponential path buys nothing on
non-stiff or strongly nonlinear decks (the rectifier, the inverter). What
it keeps is that a stiff linear part never limits h and never needs a
Newton iteration to converge. On the post-layout-shaped deck that is the
only place it comes near the ordinary transient's work: 0.96x the
factorizations, 1.06x the steps, at 400x the accuracy, but 9x the solves
(Krylov dimension up to 15).

It should be the default only when all of these hold: (a) the linear RC
part dominates the matrix and is stiff (time constants far below the
output step); (b) the nonlinear devices are few, so G_n changes in a few
entries per step and the refactorization is cheap relative to the
companion-matrix refactor the ordinary transient pays per Newton
iteration; (c) the charges are linear (or the nonlinear-charge extension
is built); (d) accuracy at the default tolerance matters, since that is
where the gap is largest.

**What would decide it:** one extracted post-layout netlist (10^4 to 10^5
RC elements, 10^2 to 10^3 transistors with charge models linearized or
refused), run three ways against one tight Gear reference: `.matex`; and
`.tran` at default and at tightened tolerance, raising until its worst
ratio is <= 1. For each, record accepted steps, device evaluations,
factorizations, fill (nnz of L+U for C + gamma G and G against
G + ag0 C), triangular solves and Krylov dimensions. The exponential path
earns the default if, at matched accuracy, it does fewer factorizations x
fill and fewer device evaluations. Wall time on a release build would
confirm it, which this environment cannot measure.

## 7. What is not done

- Nonlinear charge (section 2).
- The posterior on the linear path is still the shift-inverted one
  (`posteriorOk`). Changing it changes linear results, which this work
  must not do; the per-unknown posterior is there to adopt.
- One factorization per step (section 1).
- GPU and lane paths: host scalar only, as the brief scopes.
