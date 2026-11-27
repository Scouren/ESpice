## What this branch is

176 commits on `dev/netlist-language` since b788538d: a second reader for the ESPice language (`src/frontend/esp`), a device catalog and core contract types, none of them called by `espice` yet.
Beside them, 36 user-visible fixes found by regression studies (each with its red test), and a cleanup that moves tests out of production files and code to its owner.

## Fixes

VISIBLE commits by area (36, plus 5 already in the changelog under `zig build goldens`): analysis 22 (2 of them GPU), output 5, espice 4, core 3, solver 1, device 1.

- `.acmatch` and `.sens ... ac` solved a transmission line in its DC form: v(b) was 2/3 + 0j where ngspice 44.2 `.ac` gives 0.5393 - 0.3919j at 100 MHz (ae89d102).
- A default `.sens ... ac`/`.acmatch` published 0 for parameters it cannot differentiate (`v(t1:td)` = 0 against -2.46e8 - 3.39e8j); they are left out with one `[ac-unmodelled]` warning (f990fbcd).
- `.matex` marched a diode clamp as linear (5.000 V where ngspice settles at 0.6929 V); it refuses with `MatexNonlinearCircuit` (3596e653).
- `temperature__=400.15` on a card ran the resistor at 127 °C; VerA's reserved fields are no card keys (5b5031ec).
- An optimizer goal on `@m1[gm]` stopped at `wm` = 10 against 40 by hand; such cards get no tangent and use finite differences (bdf24258).
- Cold `.mc`/`.temp` lanes ignored `.nodeset`; they solve as `.op` does (20e5b992).
- `$bound_step` was skipped on some step-control branches: 62 of 906 steps over the bound on a T-line deck (ff951b41).
- `.trannoise` short of t_stop published 4 of 11 points with exit 0; it fails with `TimestepTooSmall` (0dcbcb34).
- Touchstone files of 3+ ports put the frequency on its own line, which scikit-rf 2.2.0 refuses (c6bed907).
- `--lanes` could batch `.op` rows with different Newton starts, so a row was not bitwise its run alone (7a58df44).

## Cleanup

Production code lines (`$S/bin/loc`; BASE from `git archive b788538d src`, HEAD from the worktree):

| Directory | BASE | HEAD | Change |
|---|---:|---:|---:|
| src/core | 2998 | 4815 | +1817 |
| src/solver | 12278 | 11282 | -996 |
| src/analysis | 28734 | 28036 | -698 |
| src/output | 3040 | 2873 | -167 |
| src/device | 5553 | 6798 | +1245 |
| src/frontend | 20922 | 24716 | +3794 |
| src/espice | 2419 | 2514 | +95 |
| total | 75944 | 81034 | +5090 |

Where it grew:
- src/frontend: +3794 is exactly `src/frontend/esp` (3794), new code not yet called; the rest of the directory is 20922 on both sides.
- src/device: `src/device/catalog/` 1111, `select.zig` 127 and `catalog.zig` 35 -> 45: the catalog, which only tests name.
- src/core: new and not called: `expr.zig` 452 (only `applyScalar` is called, from the measure fold since b308185f), `expr_lanes.zig` 189, `design`/`plan`/`report`/`diag`/`variants` 416; `intern.zig` 85 -> 273 (on the shipped path); moved in from analysis and solver: `fft.zig` 131, `qz.zig` 244, `mosra.zig` 130.
- src/espice: +57 of it is bdf24258 (its body: 2457 -> 2514).
- The solver and analysis shrink includes moves: QZ, MOSRA (out of analysis to core), Arnoldi (analysis to solver, 197), FFT (solver to core), and test harnesses moved into `*_tests.zig` files, which `loc` counts as test.

## Performance

No measured end-to-end speed change of the shipped executable exists in this range.

Numbers in commit bodies:
- 9216cce4: the device catalog's leaf test harness 120.5 s -> 25.8 s (comptime work); `bench_find` 34.2 / 31.7 / 50.1 ns per lookup at x86_64 / v2 / v3. Shipped path: no (`git grep -nE 'Builtins|catalog/' -- src ':!src/device/catalog/'` finds only `src/device/catalog.zig`, `src/device/root.zig` re-exports and `src/device/tests/catalog.zig`).
- faeb230e: a temporary ReleaseFast bench of the kernels' host instantiation: periodic inverse+forward x10 461447, 488274, 400574, 385090 us before, 244423, 326387, 325325, 325725, 334514 us after; GMRES "not slower". Shipped path: only as GPU kernels (`src/solver/lane_device.zig`, a kernel image root, through `src/analysis/gpu/krylov.zig` and `gpu/periodic.zig`); the bench timed the host form, not the GPU code.
- 91ed6a03: stage table of the new reader's parse (ladder 46.6-57.4 ms, models 30.3-41.7 ms median by level). Shipped path: no (nothing outside `src/frontend/esp` and build.zig's test root names it).
- c9d34f8f and 0c6c6d47: assembly IDENTICAL and EQUIVALENT; no speed claimed.

7e0d5302 records a measured number in a code comment, not its body: four `.step` points at `--jobs=4` took 10.8-15.3 s with `--lanes` against 5.1-6.3 s without, the cost its change removes; the after time is not measured.

## Not wired yet

- `src/frontend/esp/` (3794 lines): the new reader, its vector lexer and benches; run only by the `test-frontend-esp-tests` root.
- `core.expr` except `applyScalar`; `core.expr_lanes`; `core.design`, `core.plan`, `core.report`, `core.diag`; `core.variants.Builder`; `Query.header`, `Kind.recordsPoints`, `measurable`, `streamsRows`.
- The device catalog (`src/device/catalog/`, `select.zig`, `Builtins`): two test roots (`device-catalog-tests`, `device-tests-select_agree`) only.
- Known gaps recorded in the tree: the five `$simparam` fields a card can still name (5b5031ec), VerA's Debug-only `su_ok` field (1eac6c42).

## Still to prove before a release

State of the tip (`dev/netlist-language` at 1fb488bb; 2c357ec6 plus one docs-only commit):

- Passed at the tip, Debug, on the build machine: `core` 161 of 161, `solver` 231 of 231, `output` 57 of 57, `output-measure` 31 of 31, `tests-c_api` 23 of 23, `c_api` 5 of 5 (the last two at 2c357ec6).
- Not run at the tip: `tests-espice`, `analysis`, `device` and its five test roots, `main`, the five `frontend-*` roots, `models-ltra_ac`, `tests-test_correctness`, `tests-benchmark-runner`, the three `tools-*` roots, and the corpus. Each section passed its own roots on its own branch before the merge; the last full local gate (every root and the corpus, Debug) was at d6fbf2bc, 109 commits earlier.
- Why: the Debug build of `tests-espice` needs more than 7.5 GB of memory in one compiler process, and the 15.5 GB build machine is shared. Two attempts were stopped (one killed inside its memory box, one stopped by hand when the machine ran low).
- The project's merge gate is `zig build test` in ReleaseSafe on Linux and macOS (TESTING.md). It has not run on this branch since b788538d. It runs in CI when the branch is pushed.
- No build on the build machine compiles the GPU path (`-Dgpu=false`): bfc1201d, 3876271e, 51dd2029 and the `gpuShots` half of 7119f4de are unbuilt here. TESTING.md's release criterion `zig build test -- --backend auto --jobs 1` on CUDA hardware is open.
- a90eb9cb was never compiled alone (its neighbours c30d51bc and 6026fb9b were).
- f800cebb: `--emir` with an explicitly requested GPU backend fails with `EmirNeedsCpu`. Whether that combination ran on the CPU before is unchecked.
- 97557a23 removed the listing's second pass over `PARAM` cards. Read, not run: a `.meas` name binds at read time against the cards already read (`src/frontend/Netlist/reader_measures.zig:65`, `:367`), so no deck names a later card.
- The docs commit 1fb488bb is covered by no test run yet (`frontend-lang` reads `docs/using/diagnostics.md`).
- Open, for the owner: three commits the notes could not class (2c49c28e, 9c3fbf0d, d17356a3: internal or user-visible?); 127 of the 176 commits carry no proof in their message.
