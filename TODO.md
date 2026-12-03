# TODO: the merged plan

This branch (`development`, also pushed as `claude/serene-ride-ta7dld`) merges `dev/netlist-language` (c57bcd2, which contains `dev/performance`) and `claude/festive-planck-ix4o6j` (c757581). Part A is the netlist-language plan, part B the festive-planck plan, each as written on 2026-11-28; section 0 tracks progress on the merged branch.

## 0. Progress on the merged branch

### Where it stopped (2026-12-03, paused on the owner's request)

- **Branch:** `development`, the same commits as `claude/serene-ride-ta7dld`. Both source branches are merged in: `dev/netlist-language` (c57bcd2, which contains `dev/performance`) and `claude/festive-planck-ix4o6j` (c757581). Nothing is merged to `main`; that needs a PR whose checks pass.
- **CI:** on 091e28b, `test` (release-safe, ubuntu and macos) and `cross` were green. `nix` was red: the `-Dgpu` build did not compile (lanes_ops.zig's `methodCode` lacked `trbdf2`). The fix 58fbaad is pushed; its nix run 47147436456 had not finished at the pause. Read it first.
- **Done on this branch since the merge:** E6c ports, E6b-2a and E6b-2b behavioural tapes, the MATEX Krylov fix, the GPU compile fix, E7a phase 2 (staged and measured), and E7a step 1 (e10fa8f, a pure move of the settings writers out of template.zig).
- **In progress, E7a:** the lead chose option (a) for the step-6 stop. A reserved key (`lmin lmax wmin wmax`) that a device's row declares is written to that device, as the legacy binds it. The spec is amended in sections 2.1 and 10, decisions 9 and 15. The re-staging of steps 3, 5 and 6 under `handoff/spec/E7/` started and is committed as work in progress. It is **not re-run**.
- **Resume E7a here:**
  1. Finish the re-staging of steps 3 and 5 for decision (a): about +5 lines in models.zig. Add a test that a device declaring `lmax` gets the written value, and a test that a device declaring nothing gets nothing; each needs a probe that goes red.
  2. In models_test 11, drop `nf` from the Fake mos1 row; mos1.va has none.
  3. Keep the `scale_wnflag` pair on bsim4.
  4. Re-run steps 3-6 staged.
  5. Implement steps 2-6, one commit each. Each commit must `cmp` against its staged copy and pass the full gate set: check, light, device, frontend-Jobs, tests-espice, fmt, style.
  6. The live step-2 code equals `handoff/spec/E7/step2/` and was green when staged (device 66, frontend-Jobs 154). It was not committed because the commit-time gates had not run.
- **Open oracle holes:**
  - The `regress_test.zig` filter hole (below).
  - E7a test 9 cannot see a swallowed allocation failure, because the model tables live in the arena: probes P3-9 to P3-9d stayed green.
  - `wrong_kind` on a bins set that spans two families has no test.
  - The `-Dgpu` build is compiled only by the nix job, not by the merge gate `test`.
- **Next after E7a, in order:**
  - E7b.
  - E8 topology and shunts.
  - E9 queries and start state. It must also cover the 8 unread options: gshunt, cshunt, rshunt, seed, sampling_method, search, soalimits, vpi.
  - E10 report.
  - E11 live values and variants.
  - E12 statistics.
  - E13 runs.
  - E14 MOSRA, worst case and optimisation.
  - Then E4b and the shrink pass, and Part A step 6.
  - E15 (the swap) needs the owner's go-ahead.
- **Part B (festive-planck) still open:**
  - 5.7.1: the full analysis and espice run.
  - 5.9: perstep.
  - 5.10: multirate.
  - 5.12: gpuhost.
  - 5.13: BLR.
  - 5.1: the VerA patches need push access to Scouren/VerA.
  - 5.11 and 5.12 need a GPU.
- **Method used throughout:** per section, spec, then independent review, then phase 2 (stage under `handoff/spec/<S>/stepN`, run, measure, record in section 14), then implement step by step (`cmp` against the staged copy, RED first, every mutation probe red once, gates), then the TODO line. A step more than 20% over its projection, or a false fact in the spec, stops for a lead decision. Builds: Debug with `-Dgpu=false -Dcuda-arch=none -Dhip-arch=none`, one zig process at a time, `-Dtest-roots=` per part (not `-Dtest-filter` to prove a test ran).

### Log

- 2026-12-03: both branches merged; conflicts resolved (see the merge commit).
- 2026-12-03: CI run 47061876785 (81c4e0f) failed one test, `regress: MATEX runs a linear circuit` (diode pass): exprb's Krylov space hit a near breakdown, then H_m went NaN, then MatexDidNotConverge. Fixed in 7c79169 (krylov.zig: the exactPosterior check also runs when h_next <= 1e-4*w_norm, exprb only). ReleaseSafe analysis root: red 421/427 -> green 422/427 (5 skip); matex-nl 8/8; corpus matex/ 5/5. Logs: /home/user/fix-logs/. Margin: v(l) error at 0.84 of the test's tolerance.
- OPEN (oracle hole): `-Dtest-filter` cannot reach `tran/regress_test.zig`. It is imported only from `tran/Sim.zig`'s unnamed `test {}` block, so a filtered run reports 20/20 with no `regress:` test run. The gate (unfiltered) does run it. Fix: import it from `analysis/root.zig`'s test block, and check that every `*_test.zig` is reachable under a filter.
- 2026-12-03: E7a phase 2 (0f4e4c5): steps 1-6 staged under handoff/spec/E7/ and run on aaef0ab. Steps 1-5 green (device 66, frontend-Jobs 160, light 697 with elab 105 after step 3 and elab 109 after step 5, tests-espice 293 pass 6 skip after step 4); every probe red except step 3's four swallowed-allocation probes (the arena hides them from test 9); lang_deck's hand values within 1.9e-14 to 6.8e-11. STOPPED at step 6: mos1 takes no `nf`, and the legacy binds `lmin lmax wmin wmax` on a device that declares them (bsim4, r2_cmc, r3_cmc), against spec 2.1 and decision 9; options in E7-models.md section 14. Nothing implemented; the lead decides. Logs: /home/user/e7-logs/.
- 2026-12-03: E6b-2b done (fb423e2 phase 2, 3c3004e step 3 `elab/tapes.zig`, 3658dfa step 4 end to end): check 0; light 688 (elab 96), frontend-Jobs 152 (four elab_agree pairs equal to legacy), tests-espice 287 pass 6 skip (lang_deck `controlled` v(b) = 1); every step-3 and step-4 probe red; step 3 +253 vs +231, step 4 +31 vs +37, no STOP. diagnostics.md cannot carry E5003/E5016 rows (its language section lists lang/diag.zig's catalogue only): correction 10 in spec section 14. Logs: /home/user/e6b2a-logs/.
- 2026-12-03: E6b-2a done (5a9ff14 the bind helper, behaviour-preserving; fa55b32 re-staged; 9549281 step 2): check 0; device 61, frontend-Jobs 148 (pairs A-C byte-equal to legacy), tests-espice 286 pass 6 skip, light 681; every step-2 probe red. Logs: /home/user/e6b2a-logs/.
- 2026-12-03: E6b-2a phase 2 (c7e44b1) and step 1 (ac4cde7, `device/bsource_tape.zig`): all 14 step-1 tests green, every probe red; step 2 staged and green (utest device 61, frontend-Jobs 148 with pairs A-C byte-equal to legacy, tests-espice 286 pass 6 skip, light 681) but STOPPED on its line projection (build.zig +156 vs +87); not implemented. After step 1: device 59, frontend-Jobs 145, tests-espice 286 pass 6 skip, light 681, fmt and style clean. Record: spec section 14. Logs: /home/user/e6b2a-logs/.
- 2026-12-03: E6c ports reviewed and implemented (3bc7a31 spec fixes, 8242931, 3872b19, c653dea): the review's fixes folded in (a port's n- past a pwl tail, with its legacy pair red then green; the source's proto once; no allocation without ports). Light core 162, elab 89, esp 99, lang 263, catalog 68; heavy device 45, frontend-Jobs 145, tests-espice 286 pass, 6 skip (292); corpus `--filter port` 15 of 16 (hspice/port_series_z0.sp: SprackNotFound, no sprack on PATH outside the nix shell); `-Dtest-filter=rcreduce:` exit 0. Logs: /home/user/e6c-impl-logs/.

# Part A: dev/netlist-language


Written 2026-11-28 when the session paused. Branch `dev/netlist-language`, PR #267 into
`dev/performance`. Read `handoff/README.md` first (goal, rules, decisions 1-10); this file is the plan
from here. Delete it at the swap (E15), with `handoff/`.

### 1. State

| Section | State | Where |
|---|---|---|
| Gate fix (the four `.espice 1` page tests) | done, pushed | 6f96be7 |
| E2 globals, E3 templates | done, pushed | b90f951..1044987 |
| E4 expand | done, pushed | spec aa13048, code e0adf5e, 22634fd |
| P4 `device.build` | done, pushed | spec 7ea2c50, code e89a8ef..1fda8b3 |
| E5 publish | done, pushed | spec 8a24d62, code 1cbe195..ecfa731 |
| E6a sources and waves | done, pushed | spec 3d90ddc, code de13644, f710dc9 |
| E6b-1 references and filters | done, pushed | spec 8296557, code a826ab6, 427ae8f, fix 62b72c6 |
| E6c ports | done, pushed | spec fixes 3bc7a31, code 8242931, 3872b19, c653dea |
| E6b-2 behavioural tapes | spec done (2e9b2c2, f86fc52, 724f9ca) | spec `handoff/spec/E6b2-tapes.md` |
| E6b-2a tapes, device side | done, pushed | phase 2 c7e44b1, step 1 ac4cde7, bind helper 5a9ff14, re-staged fa55b32, step 2 9549281 (lead: factor, then projection = measured, build.zig +162) |
| E6b-2b tapes, elaboration and end to end | done, pushed | phase 2 fb423e2, step 3 3c3004e, step 4 3658dfa |
| E7a models, bins, scale | phase 2 staged (0f4e4c5); lead chose (a) for the step-6 stop; step 1 done (e10fa8f); steps 2-6 to do (see section 0) | `handoff/spec/E7-models.md` section 14, `handoff/spec/E7/` |
| E7b, E8 to E14 | not started | plan part 4 |
| E4b conditional bodies, shrink pass | not started | `handoff/spec/E4-brief.md`; `handoff/README.md` section 8 |
| E15 swap | blocked (SPRack), needs the owner's go-ahead | plan part 5 |

Measured at 62b72c6 (light, by the lead): core 162, elab 83, esp 99, lang 263, catalog 68; heavy (by the
implementer): device 45/45, frontend-Jobs 133/133, tests-espice 261 pass, 6 GPU-only skips (267).
`loc src/frontend` production 26602, `src/frontend/elab` 2042. CI: the last fully finished gate is
d02133e (both release-safe jobs green, every step incl. allocation-failure/KCL and docs decks; all
four cross builds green; nix flake check green). The run on 62b72c6 had not reported when this was
written: read it first (`pull_request_read get_check_runs`), and fix any red before new work.

### 2. Next steps, in order

1. **CI on 62b72c6.** Any red: a log agent extracts the failing tests; find the commit; fix red then
   green, one commit each, before anything else.
2. **E6c ports: review, then implement.**
   - Run an independent read-only review of `handoff/spec/E6c-ports.md` and `handoff/spec/E6c/` (the previous one was
     stopped before it reported). Ask it: step 1 is a pure move (only the 9 respelled and 12 import lines
     differ; test name list unchanged); re-derive every expected value (port resistor `<source>#res`,
     r = z0, noisy 0; card ranks r=19, v=0, c=9 from net_builder's bucket order `vlifhwkabcdeg...`;
     lang_deck's port point 0.5, and 50/51 for a 1 ohm z0); the two in-phase fixes; that card order is
     unchanged for a deck without a port.
   - **Known gap to close in the review round:** the `.rank = @intCast(device.stageRank(t))` line in
     `handoff/spec/E6c/step2/src/frontend/Jobs.zig` is shown red by no heavy run on its own (the combined
     frontend-Jobs probe's row half fires first). Add one probe that changes only that line and one
     heavy `utest frontend-Jobs` run showing the port-first pair fail.
   - Then commit the spec's fixes, launch an implementer (prompt pattern: section 4), verify, push.
3. **E6b-2 behavioural tapes.** Spec, measure, review, implement. Scope (from E6b-1's section 12): a
   `bsource` to `Design.tapes`, `v(node)` to `NodeId` and `i(name)` to `DeviceId` per instance (own
   scope; the device must have a branch), the device per instance among `bsource`, `_i`, `_d`, `_di`
   (by output and `ddt`), device lowering from `core.expr` to the bsource opcodes with control pins and
   pieces (~300 device-owned lines), `table` as a pwlx tape, `pins_hidden = 8` for a 2-node `bsource`
   (select.zig shows all 10 ports), drop P4's `tapes.len == 0` assert, the `controlled` twin end to
   end. Estimate ~490 production lines: if the spec projects more than 600, split again (the lead's
   rule so far). The legacy `bsrc_tape.zig` does NOT move (P4's decision); E6b-2 writes the lowering
   from `core.expr`.
4. **E7 models, bins, modules** (plan part 4). Must also: delete the three KNOWN GAP (E7) rows
   (E3's two in `template_test.zig`, `root_test.zig`'s `include_lib`); exclude hfet1/hfet2's `m`
   (a knee parameter, not a multiplier) from `takesProduct`; add the old letters `d q j z m` to the
   `m` product's set (`handoff/README.md` decision 9); the oracles `diode_iv`, `bjt_bias`, `cmos_inverter` hashes
   moved here from E4.
5. **E8 topology and shunts**, **E9 queries and start state** (may split DC/small-signal and
   time/periodic; carry `.option reltol=1e-4 temp=50` on its legacy-comparison decks: no differential
   covers `.option` values yet, E5 review), **E10 report** (`opvars` moved here from E5),
   **E11 live values and variants**, **E12 statistics** (`handoff/README.md` decision 9: a global draw shared, a
   local mismatch draw's sigma times 1/sqrt(m); E2's "For E12": a draw's site key names its defining
   global), **E13 runs**, **E14 MOSRA, worst case, optimisation**. One spec each, plan part 4.
6. **Before the swap:** E4b conditional bodies (`handoff/spec/E4-brief.md`); a shrink pass over
   `src/frontend/elab/`; the guide sentences owed (E2 and E3 specs, "Guide sentences owed", plus
   `r=` needing a table time and `r=` past 64 points, E6a section owner); a map from old error names
   to new diagnostics for the 86 error-status corpus decks; another oracle for `select_agree`; the
   `golden.sh pairs` hash comparison (deferred by E5, needs executables); the integration checks each
   spec lists in its section 9 (e.g. that `mfactor` defaults to 1 on every device the product
   reaches, and an inductor's `mfactor` binds as L/m).
7. **E15 swap:** only with the owner's go-ahead, after SPRack writes the final language
   (`handoff/README.md` section 7).

### 3. The method each section followed (keep it)

1. Spec author agent, its own worktree (`git worktree add -b <x>-spec ../ESpice-<x> HEAD`, symlink
   `.zig-cache` to the main checkout's, init `tests/conformance`). Phase 1: design only, no Zig; decisions
   that need the lead come back as a short report (contract columns, sizes over the stop line).
   Phase 2, after the section it builds on lands: compile and MEASURE every number on the staged files
   (RED, GREEN, probes, fmt/style, loc, heavy runs, one combined probe run per heavy root).
2. Independent read-only reviewer agent: re-derives every expected value by hand, checks no value is
   fitted to output, every new test has a probe, nothing the old path uses changes. Fixes go back to
   the author.
3. The lead commits the spec (`handoff: the spec of <X> ...`), removes the author's worktree after
   `diff -r` shows it equals the commit.
4. Implementer agent in the main checkout: the spec literally, every number must match, any
   difference is a STOP; captures full outputs to files (never `| tail` a totals line).
5. The lead re-runs the light suites, `cmp`s every committed file against the staged one, then pushes
   once per finished section (a push cancels the running CI run: push when the section is done, not
   per commit).

Decisions taken as spec author are in each spec's "Decisions" section and `handoff/README.md` section 6.

### 4. This container's toolchain (it is lost with the container)

The proxy refuses GitHub tarballs, so `nix develop .#ci` fails on `github:` inputs; git over https
works. Recreate:

- A launcher, outside the repository, that runs the `ci` shell with every `github:` input as
  `git+https` at its locked rev (each one's NAR hash was checked equal to `flake.lock`'s):
  `nix develop <repo>#ci --no-write-lock-file --override-input <name> "git+https://github.com/<owner>/<repo>?rev=<rev>&shallow=1" ... -c "$@"`
  for `nixpkgs`, `flake-utils`, `flake-utils/systems`, `nix-bundle`, `sprack`, `zig-overlay`,
  `zig-overlay/flake-compat`, `zig-overlay/systems` (owners and revs: `flake.lock`).
- That shell builds the pinned Zig; afterwards call its store path directly (faster), with the
  global cache the shell sets:
  `ZIG_GLOBAL_CACHE_DIR=$HOME/.cache/zig-<basename of the zig store path> <store path>/bin/zig`,
  and pass it to the wrapper as `Q_ZIG=<that script>`. `handoff/bin/q zig` must print
  `0.18.0-dev.349+d924f83bf` twice.
- Zig's own fetcher cannot pass the proxy: clone `OpenFAT/VerA` and `OmarSiwy/Gompute` at the commits
  in `build.zig.zon` with git, `rm -rf .git`, and `zig fetch <dir>`; the printed hash must equal
  `build.zig.zon`'s. `git submodule update --init --depth 1 tests/conformance`.
- Disk: each heavy `q utest` leaves a ~4.6 GB binary. Collect only while no `zig` runs:
  `python3 -I tools/zig_cache_gc.py --budget 22G .zig-cache` (dry run first). Agents stop at
  15 GB free disk or 10 GB free memory.

# Part B: claude/festive-planck-ix4o6j


State of the branch `claude/festive-planck-ix4o6j` on 2026-11-28, and everything
still to do. The work started from three questions:

1. Can a designer use a Verilog (`.v`) model at an analog/digital interface
   directly and have it run as fast as the behavioural rewrite they write
   today?
2. Why do discrete events run slowly, and how do we make them fast?
3. How much faster can a post-layout run get, on a GPU with full-rate FP64 and
   on the CPU: "13 days of ngspice in 20 minutes"?

Every number below is a count measured in a Debug build on a 4-core machine
with no GPU (accepted steps, attempts, Newton iterations, refactors, flops,
bytes). No wall time was measured anywhere, and nothing ran on a card.

### 1. Where each piece stands

| Piece | State | How to turn it on | Evidence |
|---|---|---|---|
| Digital bridge: only visible events synchronize, one retry per late crossing, merged landings | Done in VerA, **not in ESpice yet**: two patches in `dev/digital-bridge/vera/` | lands with a VerA pin bump | `dev/digital-bridge/README.md` |
| `.v` devices in `.pss`, `.envelope`, `.pac`, `.pxf`, `.pnoise`; reasoned refusal in `.hb`, `.qpss`, oscillator `.pss` | Merged | default | `src/tests/periodic_digital.zig` |
| Soft breakpoints (digital-only landings classified apart) | Merged; changes no output (the measured cut stays 0.1) | `ZP_TRAN_SOFT_BP=<cut>` to sweep | `src/tests/stepmachine.zig` |
| TR-BDF2 integrator | Merged, opt-in, scalar CPU path, refuses stateful devices | `.option method=trbdf2` | `src/analysis/tran/trbdf2.zig` |
| RC reduction (TICER) | Merged, opt-in | `.option rcreduce=<fmax>` | `src/frontend/ticer.zig`, `rc_reduce.zig` |
| Stale-LU-preconditioned GMRES | Merged, opt-in; a net loss on every circuit measured | `ESPICE_SOLVER=reuse` | `src/solver/reuse.zig` |
| Nested dissection ordering | Merged, opt-in | `ESPICE_ND_ORDER=1` | `src/solver/nd.zig` |
| Nonlinear `.matex` (exprb32) | Merged; replaces a silently wrong frozen linearization | `.matex` on a nonlinear deck | `src/analysis/tran/exprb.zig`, `dev/research/matex-nonlinear.md` |
| `-Dtest-roots` build option | Merged | `zig build test -Dtest-roots=solver,...` | `build.zig`, `AGENTS.md` |
| Per-step speed: charge reuse, fused matrix pass, `.options iter1tol`, one-solve linear steps | **Not merged**: `dev/wip/perstep/`. Two parts verified bitwise; the one-solve part proved unsound and is switched off in a commit that was never built | | section 5.9 |
| Multirate stepping | **Not merged**: probe verified, driver fails one oracle; `dev/wip/multirate/` | | `dev/research/multirate.md` |
| Device-LU compact tables (run form) | **Not merged**: bitwise on host, never run on a card; `dev/wip/gpulutab/` | | `dev/research/gpu-lu-memory.md` |
| GPU code path on a host device (`-Dgpu-host`), resident Newton loop | **Not merged**: stage 1 partly verified; `dev/wip/gpuhost/` | | `dev/research/gpu-resident-and-multi-device.md` |
| Block low-rank LU kernel | **Not merged**: kernel verified, not wired; `dev/wip/blr/` | | `dev/research/blr-circuit-matrices.md` |
| Research: where one transient step spends its time | Done | | `dev/research/per-step-speed.md` |

### 2. What needs a person first

1. **Land the VerA patches and bump the pin.** This session had no push access
   to `Scouren/VerA`. Apply `dev/digital-bridge/vera/*.patch` with `git am`
   (they apply cleanly to VerA d26fe7f as well as to 0bc0092b, the commit
   ESpice pins), run `zig build check test-vdev test-sim test-unit`, release,
   then set the new URL and hash in `build.zig.zon`, run the `hdl/` corpus and
   add the four changelog lines kept at the end of
   `dev/digital-bridge/README.md`. Until then ESpice behaves as before.
2. **Register the block low-rank tests.** `dev/wip/blr/` needs one line in the
   `test {}` block of `src/solver/root.zig`: `_ = @import("blr/root.zig");`.
   The agent's own commit of that line was refused by the permission system,
   and it asked the lead to make the edit instead; the lead did not, so it is
   listed here for you. Without it `-Dtest-filter=blr:` selects no test.
3. **Run the GPU-path work on a card** before any of it merges
   (`dev/wip/gpulutab/`, `dev/wip/gpuhost/`): section 5.11 and 5.12 list the
   commands.
4. **Give the changelog lines their issue numbers.** `CHANGELOGS.md` cites an
   issue per line; the lines added here cite none because no issue exists.
5. **Open the pull request.** None was opened. The merge gate (ReleaseSafe,
   every suite, the whole corpus, `cross`, `nix`) has not run on this branch:
   see section 3.

### 3. What was verified on the merged tree, and what was not

Run on this branch after the merges, Debug, `-Dgpu=false -Dcuda-arch=none
-Dhip-arch=none`:

| Run | Result |
|---|---|
| `-Dtest-filter=rcreduce: -- --filter layout/` (every test root) | exit 0; the regression test for expression-read nets failed before its fix and passes after |
| `-Dtest-roots=espice,analysis,corpus -Dtest-filter=periodic-digital: -- --filter pss/` | exit 0, 33 of 33 tests, 21 of 21 decks (before the `.pac`/`.pxf`/`.pnoise` follow-up; see the last row) |
| `-Dtest-roots=espice,analysis -Dtest-filter=stepmachine:` | exit 0 |
| `-Dtest-roots=solver,analysis -Dtest-filter=reuse-lu:` | exit 0 |
| `-Dtest-roots=solver -Dtest-filter=nd-order:` | exit 0; the knob wiring test failed with the wiring removed (`expected 2077512, found 2083386`) |
| VerA `zig build test-vdev` on the patched VerA | exit 0, 18 of 18 steps |
| `zig build check` (type-checks every test root), after the last merge | exit 0 |
| `-Dtest-roots=espice,analysis,corpus -Dtest-filter=matex-nl: -- --filter matex/`, after the last merge | exit 0, 5 of 5 decks, the five linear decks' hashes unchanged |
| `-Dtest-roots=espice,analysis,corpus -Dtest-filter=periodic-digital: -- --filter pss/`, after the last merge | exit 0, 21 of 21 decks; `.pac`, `.pxf` and `.pnoise` within 1.4e-12 of the analog twin |

Not run on the merged tree:

- `zig build test` with no filter (every unit suite at once), in any mode.
- The full corpus (about 950 decks, 26 minutes in ReleaseFast on a large
  machine): only the `layout/`, `pss/`, `matex/` folders above. Each agent ran
  the folders its brief named in its own worktree before the merge
  (`op/`, `hdl/`, `tran/rc`, `tran/pwl`, `tran/source`, `convergence/`,
  `envelope/`, `hb/`, `qpss/`). `tests/VERDICTS.tsv` was not re-measured.
- ReleaseSafe (the gate's mode), ReleaseFast, the fuzz targets, the
  allocation-failure suites under `-Dcertify=true`, `tools/doc_decks.sh` (two
  docs gained decks or prose: `docs/using/analyses.md`, `reference.md`).
- Anything on a GPU, `cross.yml`, `nix.yml`.
- `tools/check_style.py` on the merged tree (the agents ran it on their own
  files).

### 4. The three questions, answered so far

#### 4.1 Verilog at the interface as fast as a behavioural source

Measured on one deck (`dev/digital-bridge/d2_plain.sp`: a toggle flip-flop on
an analog clock into an RC, 200 ns) against its analog twin (`d2_twin.sp`: the
same circuit with the flip-flop replaced by the PULSE source its bridge is):

| | Accepted | Attempts | Newton iterations | Rejected for events |
|---|---|---|---|---|
| `.v`, VerA as pinned | 427 | 487 | 974 | 40 |
| `.v`, VerA with the patches | 357 | 387 | 774 | 10 |
| analog twin | 407 | 422 | 844 | 0 |

So today the module costs 15 % more solver work than its twin, and with the
patches 8 % less. The waveforms agree to 67 mV at default tolerances and
9.5 mV at reltol = 1e-5 (5 V swing): the gap shrinks with the tolerance.
Limits of this answer: one small deck; counts, not time; the digital engine's
own cost per active step is not in the counts (section 5.1, item 4).

#### 4.2 Why events are slow

The name is breakpoint handling: locating the event (reject the step, land on
the event time) and restarting the integrator after it (order drops to 1 and
the next step is cut to a tenth), made worse by the one global timestep that
makes every unknown pay for one node's event. What was done about each part:

- Locating: the VerA patches cut rejections per waking crossing from 7.00 to
  1.00 and stop internal ticks from being events at all.
- Restarting: `method=trbdf2` needs no order drop and no cut (165 accepted
  steps against the trapezoid's 583 on a 52-edge PULSE RC, 664 Newton
  iterations against 1168), but it refuses circuits with Verilog modules
  today. A larger cut after digital-only landings was measured and rejected
  (the backward Euler step at a D2A ramp corner loses accuracy too fast).
- The global timestep: multirate stepping is prototyped and unfinished
  (section 5.10).

#### 4.3 Post-layout: 13 days to 20 minutes

Nothing here was timed, so this is still a plan. The earlier estimate stands:
a device-eval-and-LU port to an H100-class card with full-rate FP64 puts a
13-day ngspice run at very roughly 2.5 to 16 hours (an estimate from the
recorded RTX 4060 numbers, unmeasured). Twenty minutes needs the factors
below multiplied together, and each is now a switch or a patch:

| Lever | What exists | Measured so far |
|---|---|---|
| Fewer unknowns | `.option rcreduce` | 1004 rows to 128, 3008 nonzeros to 380 on a 1000-section ladder, same 312 steps, 2.9e-4 V error |
| Fewer steps | `method=trbdf2`; multirate (unfinished) | 583 steps to 165; multirate estimate 19x fewer unknown-solves on a two-timescale deck |
| Cheaper factor | `ESPICE_ND_ORDER`; BLR kernel (unwired) | 3D grid: 9.87e9 flops to 4.10e9, critical path -79 %; 2D RC Schur blocks at eps 1e-4: 0.13 to 0.26 of dense flops |
| Fewer factors and passes | `ESPICE_SOLVER=reuse`; charge reuse and the fused matrix pass (unmerged) | reuse is a net loss while factors are this cheap, untested on large matrices; 79 charge passes to 0 and 348 matrix passes to 158 on a small RC test; one solve per linear step proved unsound |
| Bigger factor on the card | run-form tables (unmerged) | table bytes 5.3x smaller on a mesh, 53x on a dense tail; the u32 offsets now cap at about 20 GB of device memory |
| Less bus traffic per iteration | host device census; resident Newton design (unbuilt) | 262 to 756 bytes up and 346 to 3018 down per Newton evaluation on three small decks |

The first real measurement to make is on an extracted post-layout netlist of
1e5 to 1e6 nodes, with every lever on and off: none of the decks used here is
one.

### 5. Remaining work, piece by piece

#### 5.1 Digital bridge (VerA)

1. Land and pin (section 2, item 1).
2. A design of 2000 separate one-flip-flop processes overflows the stack in
   `initState` (`dev/digital-bridge/v4_dff_procs.sp` reproduces it, before and
   after the patches): `State` holds two snapshot buffers of about 256 bytes
   per process and is returned by value.
3. A re-rise inside the hysteresis band still costs one retry
   (`verilog_tff_hysteresis` near 18 ns): track the A2D bit to remove it.
4. Per active step the engine is rebuilt from a snapshot: after the patches
   (rebuild + restore + save) / run = 1.30 on a 2000-flip-flop device (3.93
   before). Keeping the engine alive between steps would remove the rest.
5. More twins: the comparison in 4.1 is one deck. Add a bus, a divider and a
   mixed deck with hundreds of modules, and compare time once a ReleaseFast
   build exists.
6. `look_cap = 1024`: an internal clock no pin reads still costs one landing
   per 1024 of its ticks. Measure on a real design whether that is low enough.

#### 5.2 `.v` devices in periodic analyses

1. An output edge exactly on the period boundary fails with
   `DigitalStateNotPeriodic`: the restored operating-point state holds no
   ramp. Restoring the end-of-period device state instead would fix it
   (`src/analysis/pss/Shoot.zig`, `period.zig` `periodStart`).
2. `.hb` and `.qpss` refuse `.v` devices. An HB pre-pass (a transient period
   to tabulate the digital outputs as sources) was not attempted.
3. Messages name a loaded `.v` type `'device'`, not its module name: the batch
   does not carry it.
4. `.ptdnoise` shares the `.pnoise` path and warning but has no test of its
   own; multi-tone HB on GPU lanes still refuses as "hb".
5. A `$display` in a design prints once per period integration under `.pss`.

#### 5.3 Step machine

1. **TR-BDF2 with stateful devices**, Verilog modules above all: today it
   refuses anything with `update_state`, `commit_state`, `state_ctl` or
   `bound_step` (`trbdf2.refusal`), because a rejected step must restore
   device state and the stage point must not commit it. This is the change
   that would bring its breakpoint behaviour to mixed-signal decks.
2. TR-BDF2 on the CPU lanes and the GPU lanes (both fall back to the scalar
   path), Spectre's `tran method=`, `--emir`, tangents, delay lines.
3. The soft cut stays 0.1. Revisit it once TR-BDF2 handles digital devices:
   the limit was backward Euler's error at the ramp corner.
4. Its accuracy on the 52-edge deck is 3.8 mV against the trapezoid's 1.9 mV
   at the same tolerances: compare at matched accuracy.

#### 5.4 RC reduction

1. Measure on a real extracted netlist (DSPF or SPEF derived). The mesh case
   reduces little (903 rows to 429) because an interior node's star would add
   fill and the no-growth rule refuses it.
2. TICER's slow-node rule, coupling capacitors between nets of different
   drivers, and inductors are not handled.
3. `.four`, `.fft`, `.temp` sweeps, `.step`, `.alter`, Monte Carlo and
   `.noise` run unreduced by design; `--emir` reports reduced elements without
   card names; `.print` inside `.control` blocks is not scanned.
4. Decide whether it should ever be on by default for decks that save only
   named nodes.

#### 5.5 Stale-LU GMRES (`ESPICE_SOLVER=reuse`)

1. Measure refactor flops / nnz(L+U) and GMRES steps per solve on a large
   post-layout matrix. It pays only when that ratio exceeds about 2g + 4 for g
   steps per solve (15 to 22 at the measured g of 5 to 9); every circuit here
   sits at 0.66 to 1.4.
2. If it pays, gate it on that ratio at run time, then consider GCRO-DR
   recycling and a factor cache per step-size rung (a 2^(1/4) ladder would
   leave 35 distinct values where an RC ladder run had 79).
3. Under the pin an exactly singular matrix can pass the residual certificate
   with a huge x; only a refactor reports `SingularMatrix`.

#### 5.6 Nested dissection

1. Measure on real extracted netlists; turn `.select` on by default for blocks
   of 512 columns or more only if it is chosen on most of them with a
   critical-path cut of 2x or more. In the corpus it would change two
   opamp-sweep decks (12.7 % fewer flops) and nothing else.
2. `freq_solve`, `freq_batch` and `freq_held` do not read the knob.
3. The pseudo-peripheral search and the separator refinement were written
   from memory of George and Liu and of METIS; the header says so. Check them
   against the sources.
4. The ordering slab is larger even with the knob off (`order.wsSize`).

#### 5.7 Nonlinear `.matex`

1. Run the owed check: the full `analysis` and `espice` suites with no filter
   and `-- --filter tran/rc`.
2. Nonlinear charge is refused: add the d/dt[q(x) - C_n x] remainder in
   `exprb.zig` `Stepper.attempt`, with a closed-cycle charge test.
3. Compare work at matched accuracy: at the same nominal tolerance it takes
   1.06 to 8.1 times the steps of `.tran` and is 130 to 870 times more
   accurate.

#### 5.8 `-Dtest-roots`

Done. The gate still runs every part; `test.yml` was not changed.

#### 5.9 Per-step speed (`dev/wip/perstep/`, unmerged)

Before is fdb6ca6, after is the branch at d71939c, Debug, `ZP_TRAN_STATS=1`.

| Part | Count | Before | After | State |
|---|---|---|---|---|
| Charges of an accepted point taken from the last Newton stamp | charge-only passes on a 12-section RC test | 79 | 0 | verified: a Debug check compares them bitwise with a fresh pass at every reuse |
| G + alpha C formed, compared and copied in one pass (`direct.Solver.stageCombined`) | passes over the matrix values, same test | 348 | 158, one per Newton iteration | verified against the separate passes on random patterns |
| `.options iter1tol=1e-2` (opt-in): accept a first iterate that close | Newton iterations per accepted step, `bench_ngspice_mosamp` | 2.140 | 1.959 | within the deck's tolerance; no gain on an inverter chain or a ring (their first iterates score 10 or more on 99 % of steps) |
| One solve per step on a linear circuit | Newton iterations, 1000-section RC ladder | 470 | 235 | **unsound**: see below |

With the first, second and fourth parts on, 104 of 104 `tran/` and two
`stress/` decks gave byte-identical raw output to the baseline (a 105th timed
out in both).

The one-solve part is not the same bits in general. Its own Debug check found
linear solves whose skipped second iterate would not have been accepted (a
source across a capacitor at a 1e-22 s floor step scores 1.52e3), and six
unit tests (the floor-retry tests) abort on it. The last full run was
therefore **red**: 69 `op/` decks green, six unit tests aborted. The WIP
commit ca67fed switches the part off (`sim_init.oneSolveOf` returns
`linear = false`) and was never built.

1. Apply the series on fdb6ca6 and build the WIP commit; rerun
   `-Dtest-roots=core,device,solver,frontend,analysis,corpus,espice
   -- --filter op/`. Two perstep tests assert the one-solve tier and must be
   changed or removed (`src/analysis/tests/perstep.zig`).
2. Rebase onto this branch: it touches `converger.zig`, `direct.zig`,
   `Sim.zig` and `sim_init.zig`, which the reuse solver, the step machine and
   the nested-dissection knob also changed, and it bumps the device ABI to 40
   (`Hooks.lim_exact`).
3. Rerun `-Dtest-filter=perstep:` with `-- --filter tran/rc`, `tran/pwl` and
   `hdl/`, then compare the whole corpus byte for byte against the baseline in
   ReleaseSafe: these are default-on changes.
4. `iter1tol`: run its three decks under `-Dcertify=true`; count how often
   charge reuse applies on nonlinear decks.
5. Bring the one-solve tier back only behind a conditioning bound or as an
   option (`converger.verifyLinear` is its oracle).
6. Not started from the shortlist in `dev/research/per-step-speed.md`: the
   nonlinear one-solve acceptance with an order-matched predictor (C1b + C9),
   partial refactorization (C4), residual-only evaluation (C10).

#### 5.10 Multirate (`dev/wip/multirate/`, unmerged)

Verified: `ESPICE_MULTIRATE_PROBE=1` leaves the waveform bit for bit and
prints the fast-set share and the estimated saving. The fast set is tiny on
every deck (0.005 % to 2.9 % of rows); the step ceiling, not the error
estimate, sets most steps, so the estimated saving is 0.5x to 4x at the
default ceiling and 2.2x to 28x with `tran_ceiling=duration`.

The WIP commit holds `.options multirate=1`, a linear driver
(`tran/multirate.zig`, `tran/subsystem.zig`). Last built state: the
two-timescale deck passes its oracle with 24.5x fewer unknown-solves
(1,342,004 to 54,792; error 2.1e-2 V against 1.2e-2 V single-rate); the
RC-ladder deck **fails** (0.385 V against a 1.8e-2 V bound). The last edit
(slow unknowns that move past tolerance join the fast set; slab capped at 16x)
was never built.

1. Build and run `-Dtest-roots=analysis,espice -Dtest-filter=multirate:`.
2. If the ladder still fails: take the macro step with backward Euler, or add
   a buffer of graph hops around the fast set.
3. The oracle bound was loosened to 2 x max(deck tolerance, the single-rate
   run's own error): decide whether that is acceptable.
4. Split `multirate.zig` (633 lines), run the corpus folders, record substeps
   in the waveform, then stage 3: evaluate only the instances touching the
   fast set.

#### 5.11 Device-LU run-form tables (`dev/wip/gpulutab/`, unmerged)

Verified on the host: every form bitwise against the host LU at 1 and 4
threads on 200 seeded patterns, a circuit, a mesh and a dense tail; an
off-by-one in the run records fails the oracle. Table bytes: mesh 547 MB to
104 MB, dense tail 20.6 GB to 388 MB. Static PTX instruction counts per
multiply-add fall from 12 to 15 to about 7.

1. Run on the final tree: `-Dtest-roots=solver,analysis,espice,corpus
   -Dtest-filter=lu-tables: -- --filter op/dev`, then no filter with
   `-- --filter op/`.
2. On a card: `zig build test -- --backend cuda --jobs 1`;
   `ESPICE_GPU_LU_CHECK=1` with and without `ESPICE_GPU_LU_RUNS=1`;
   `ESPICE_GPU_LU_BENCH` old form against runs; force a device `AllocFailed`
   once to exercise the fallback in `GpuLu.upload`.
3. Show the old kernels' PTX is unchanged from before the branch; build the
   AMDGCN target.
4. Lift the u32 offsets (`n_idx`, value slots): both forms stop at about 18 to
   22 GB of device memory, so cards above 24 GB gain nothing until then.

#### 5.12 GPU path on a host device (`dev/wip/gpuhost/`, unmerged)

Verified: with `-Dgpu-host=true` the device code path runs on the CPU and the
corpus passes under `--backend cuda` (`op/dev` 14, `dc/dev` 58, `tran/rc` 12
passed, 0 failed), and the bus census matches the research note's model.

The WIP commit's tests (bitwise against the CPU path, 1 against 4 threads, a
device-memory capacity test) were **never compiled** after their last edit;
before it they compared empty arrays, so they have proved nothing yet.

1. `zig build check` and `-Dtest-roots=gpu_host,gpu_host_unit
   -Dtest-filter=gpu-host:` with `ESPICE_LANES=0`; see a test go red first.
2. Show the default build unchanged: `-Dtest-roots=analysis,corpus
   -- --filter op/dev` without the option.
3. `src/analysis/tests/gpu.zig`'s first test needs `or @hasDecl(gompute,
   "host_device")`.
4. Stage 2, the resident Newton loop (design in the research note, section
   4): `converger.newton` gains `sys.residentNewton`, `lu.zig` gains
   `solveDevice`, and per-unknown update and gate kernels.
5. Stage 3, one LU across two devices: measured as not worth building (a
   48x48 mesh sends 80,416 bytes across per refactor; a chain has no
   independent subtrees).

#### 5.13 Block low-rank LU (`dev/wip/blr/`, unmerged)

Verified with the missing test hook applied locally: backward error within
the paper's bound on 100 seeded matrices per kind, agreement with dense LU at
eps = 0, refinement verdicts against a recomputed residual, and two mutations
that fail the oracles. 2D RC Schur blocks compress (0.19 to 0.26 of dense
bytes, 0.13 to 0.20 of dense flops at eps 1e-4, m = 1000 to 2000); 3D ones
barely (0.47 of bytes, 0.68 of flops); at m = 256 it costs 1.2 to 1.9 times
dense LU.

1. Section 2, item 2 (the test hook).
2. The WIP commit measures transistor-level blocks captured with espice
   (`fourbitadder`, `invchain4k`, `opamp200`); it passes `ast-check` and was
   never compiled. Those decks' blocks are trivially sparse, so they will not
   settle whether transistor matrices compress: capture a real one.
3. Wire it in through a `SparseLu.factorPrefix` hook, as the research note
   specifies, only if step 2 shows compression.

### 6. Restoring an unmerged branch

Each directory under `dev/wip/` is a `git format-patch` series on commit
fdb6ca6 (an ancestor of this branch):

```sh
git switch -c wp/<name> fdb6ca6
git am dev/wip/<name>/*.patch
git rebase claude/festive-planck-ix4o6j     # drop the -Dtest-roots patch: it is already here
```

`gpuhost`'s copy of the `-Dtest-roots` patch also adds its own two parts
(`gpu_host`, `gpu_host_unit`) to `build.zig`: keep those hunks.

### 7. Notes for the next cloud session

- `nix develop .#ci` could not fetch the flake's GitHub tarballs through the
  session proxy. What worked: fetch each locked input with git at the revision
  in `flake.lock`, check its `nix hash path --sri` against the locked
  `narHash`, and pass each as `--override-input <name> path:<dir>`. The Zig
  dependencies in `build.zig.zon` were exported from git the same way and
  loaded with `zig fetch <dir>`; the hashes matched.
- A Debug `zig build test` links about 20 GB of binaries (each test root is
  2 to 2.5 GB), and a session has about 70 GB. Use `-Dtest-roots`, run one
  build at a time, and evict old linked outputs from `.zig-cache/o`.
- A narrowed build (`-Dtest-roots=espice,analysis,corpus`) compiled and ran
  in about 70 seconds; a full one took far longer than the queue could bear
  with twelve agents sharing one slot.
