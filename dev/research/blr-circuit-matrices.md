# Do circuit matrices compress? Block low-rank LU on the trailing Schur block

Branch `wp/blr`. Kernel: `src/solver/blr/` (`root.zig`, `lowrank.zig`, `refine.zig`),
oracles in `tests.zig`, extraction and measurement in `measure.zig`. Every number below
was printed by those tests (Debug build). The flop and byte numbers are counts the code
keeps; none is a timing.

## Method

- **Kernel.** Compress-then-update BLR LU (CUF, Higham and Mary, "Solving block low-rank
  linear systems by LU factorization is numerically stable", MIMS EPrint 2019.15, Alg. 4.2
  and section 4.3; opened). Global threshold: each truncation keeps
  ||B - X Y^T||_F <= eps ||A||_F. Compression is truncated Householder QR with column
  pivoting whose stop test is the exact Frobenius norm of the trailing block (Businger and
  Golub 1965, from memory, unverified). Low-rank updates are recompressed (paper's
  Lemma 3.4). Partial pivoting inside diagonal blocks only. A low-rank block is kept while
  r (rows + cols) <= rows cols, else it is dense.
- **Trailing blocks.** RC meshes: the engine's ordering (`order.order`, BTF + AMD) with
  voltage-source branches and their nodes moved first (the LU pivots them on the node row;
  a split between them leaves A11 singular). S = A22 - A21 A11^-1 A12 exactly, A11 factored
  by `direct.Solver`, one solve per column. Oracle: dense elimination of the same ordered
  matrix (`blr: the extracted Schur complement equals dense elimination ...`).
- **Transistor decks.** No hook exposes the engine's Jacobian, and the brief forbids
  editing `direct.zig`. So Z22 = (G^-1)[sel, sel] was measured with espice itself: one
  `.ac lin 1 1u 1u` run per kept node with 1 A AC injected there, at the deck's DC
  operating point (`measure.assets/capture.py`, provenance in the `.txt` files). S = Z22^-1
  is then the Schur complement of the nodal Jacobian onto `sel`. `sel` = the last 256 nodes
  of a minimum-degree ordering of the node graph, which is not the engine's ordering
  (source-held nodes and branch currents are eliminated).
- **Columns.** ranks: off-diagonal blocks with rank 0 / <= b/16 / <= b/8 / <= b/4 / <= b/2 /
  dense. bytes: packed values against 8 m^2. flops: 2 x counted multiply-adds (compression
  included) against (2/3) m^3. backward err: (2.11) of the paper for one BLR solve. refine:
  refinement steps until ||b - Ax||_2 <= 1e-12 ||b||_2. GMRES: iterations of right-
  preconditioned GMRES(60) to 1e-12.

## Results: RC meshes (`ESPICE_BLR_MEASURE=full`, b = 125)

| matrix | n | m | eps | ranks | mean rank | bytes / 8m^2 | flops / (2/3)m^3 | backward err | refine steps | GMRES its |
|---|---|---|---|---|---|---|---|---|---|---|
| rc2d 150x150 | 22507 | 1000 | 1e-4 | 2/24/18/12/0/0 | 9.6 | 0.260 | 0.199 | 5.7e-5 | 10 | 8 |
| rc2d 150x150 | 22507 | 1000 | 1e-8 | 0/4/9/29/14/0 | 24.6 | 0.469 | 0.756 | 3.2e-9 | 2 | 3 |
| rc2d 150x150 | 22507 | 1000 | 1e-12 | 0/2/8/20/24/2 | 31.4 | 0.580 | 1.084 | 2.1e-13 | 1 | 2 |
| rc2d 150x150 | 22507 | 2000 | 1e-4 | 4/107/114/15/0/0 | 8.4 | 0.189 | 0.132 | 8.5e-5 | 25 | 11 |
| rc2d 150x150 | 22507 | 2000 | 1e-8 | 0/28/42/114/56/0 | 22.3 | 0.397 | 0.648 | 3.6e-9 | 2 | 3 |
| rc2d 150x150 | 22507 | 2000 | 1e-12 | 0/24/22/96/94/4 | 28.0 | 0.492 | 0.998 | 2.3e-13 | 1 | 2 |
| rc3d 25^3 | 15632 | 1000 | 1e-4 | 0/14/8/18/10/6 | 20.1 | 0.470 | 0.683 | 1.0e-4 | 15 | 7 |
| rc3d 25^3 | 15632 | 1000 | 1e-8 | 0/0/2/10/18/26 | 38.5 | 0.820 | 1.501 | 4.0e-9 | 2 | 2 |
| rc3d 25^3 | 15632 | 1000 | 1e-12 | 0/0/0/2/14/40 | 49.8 | 0.949 | 1.342 | 2.7e-13 | 1 | 2 |

All rows certified (LAWN 41 ratio <= 30 after refinement). Small sizes (gate run, b = 32,
m = 256): rc2d 48x48 bytes 0.59 / 0.82 / 0.84 and flops 1.25 / 1.87 / 1.77; rc3d 12^3
bytes 0.75 / 0.96 / 0.97, flops 1.44 / 1.25 / 1.21: at m = 256 BLR costs more flops than
dense LU.

## Results: transistor-level Jacobians

Not measured. The assets were captured (Z22 of `tran/bench_tran_fourbitadder` 252 nodes,
`stress/scaling_inverter_chain_4k` 256 of 4000, `stress/sweep_opamp_wl_200` 256 of 600) and
the test that factors them (`blr: B3 compressibility of transistor-level Jacobian blocks
...`) is written, but the session ended before its build ran. Structure known without the
run: the opamp array is 200 independent OTAs once the source-held rails are eliminated, so
its S is block diagonal with 3x3 blocks and every off-diagonal BLR block is exactly zero;
the inverter chain is a path, so S onto any node subset is tridiagonal in path order. Both
"compress" trivially because the corpus has no transistor circuit whose trailing block is
dense; that is a property of the corpus, not evidence about real transistor Jacobians.

## Verdicts

- **2D RC meshes: compressible.** At eps = 1e-4 (a preconditioner) the m = 2000 block needs
  0.19 of the dense bytes and 0.13 of the flops, at 11 GMRES iterations; at 1e-8, 0.40 and
  0.65 with 2 refinement steps. The saving grows with m (bytes 0.47 -> 0.40 at 1e-8 from
  m = 1000 to 2000).
- **3D RC meshes: weakly compressible.** 0.47 bytes and 0.68 flops at 1e-4; at 1e-8 the
  flops exceed dense (1.50).
- **Transistor Jacobians: not measured** (see above).
- **Device memory.** A dense m = 2000 trailing block is 32 MB; BLR at 1e-4 holds it in
  6.0 MB and at 1e-8 in 12.7 MB (2D mesh). This kernel still allocates the dense slab
  (m^2 f64); the byte column is what a packed copy would take.

## How it would be wired (not done)

- As the preconditioner of a Krylov solve on the assembled matrix, beside the stale-LU
  GMRES another branch adds (`ESPICE_SOLVER=reuse`): M^-1 = sparse L11, U11 for the leading
  columns and the BLR factor of S for the trailing m, applied through `op.precond` of
  `gmres.Gmres.solve`, at eps = 1e-4 (the cheapest row that GMRES closes in <= 11 iterations).
- Which matrices: only when the trailing dense block is large (m >= 1000) and comes from a
  2D-like extracted RC mesh; not 3D meshes at eps <= 1e-8, and not until a transistor deck
  with a dense trailing block has been measured.
- The hook: a partial factor in `sparse_lu.zig`/`lu_factor.zig`,
  `SparseLu.factorPrefix(col_ptr, vals, n1, s_out)`: the same left-looking column loop,
  pivots chosen only for steps < n1, and every column j >= n1 scatters its unpivoted
  remainder rows into dense S. Plus `blr.Blr.init` sized from the engine's m and a solve
  that chains L11/U11 with `Blr.solve`.

## Oracles (all tests named `blr:`)

- K1: ||P A - L U||_F / ||A||_F <= xi_p eps + gamma_c ||L|| ||U|| / ||A|| (paper Thm 4.6,
  Table 4.1, xi_p = p^2/sqrt(6); c = b + 2 b^1.5 + p) on 100 seeded matrices of each kind.
  Worst err/eps: random 3.5e-4 (0/100 compressed, so full rank and still correct), kernel
  4.57, Laplace separator 3.84, block diagonal + rank r0 0.97, RC mesh trailing blocks 6.96.
- K2: eps = 0 solve against `dense_lu` within 2 x 30 m eps kappa_inf, both LAWN <= 30.
- K3: refinement verdict agrees with an independent LAWN ratio (328 certified, 72 not
  compressible at eps in {1e-4, 1e-8, 1e-12, 0.3}); every eps <= 1e-8 certifies.
- K4 red before green: threshold misapplied (squared norm against an unsquared tol) failed
  K1 (`kernel seed 0: m 63 b 8 eps 1e-4: 5.37e-3 > 2.61e-3`); recompression skipped left
  K1 green (concatenation is exact) and failed the rank oracle (`block (1,2) rank 6 > r0 3`),
  the exact off-diagonal rank of block diagonal + rank r0.
