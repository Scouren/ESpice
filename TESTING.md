# Testing

How ESPice proves a result is right, and which gate runs each proof. Rules every change obeys
are in [AGENTS.md](AGENTS.md#testing); this file is the map behind them, after the posts
"Exhaustive Testing" and "Large-Project Maintainer" (2026-10-21).

An **oracle** is the independent thing that says an output is wrong. Every layer below names one.
The main bug class in a simulator is a wrong number inside the plausible range, so certificates
and differential oracles come first; coverage and fuzzing alone cannot see it.

## Domains

| Domain | Components | What "correct" means |
|---|---|---|
| Compiler front end | `src/frontend/` (the ngspice dialect, `.meas`, expressions, `.vec`, Touchstone; ESPice's own language, `src/frontend/lang/`, lowered to ngspice cards) | every deck parses to the netlist ngspice's reference defines, or is refused with a declared error; a deck in another dialect runs as `sprack translate`'s ngspice of it or fails |
| Device models | `models/*.va` through VerA, `src/device/` | currents, charges and their Jacobians match the model's equations |
| Numerical solver | `src/solver/` (sparse LU, lanes, GMRES), `src/analysis/` (Newton, integrators, AC, noise, PSS, HB, PZ) | each solve satisfies its equations to the stated tolerance |
| Stateful and parallel | lane batches, `--jobs` scheduler, `Problem` sessions, the C ABI | results equal the serial, one-at-a-time run |
| GPU kernels | CUDA and HIP device eval, LU, lane kernels (Gompute) | equal to the CPU path within each deck's tolerance |
| Output | raw (ASCII, binary), CSV, FSDB, SST2 writers | readers get back every bit written |

## Bug class → oracle → layer → where

| Bug class | Oracle | Layer | Where |
|---|---|---|---|
| Wrong number on a real deck | reference simulator or analytic derivation, recorded in each `.expected.json` with its provenance and the deck's hash | differential corpus | `tests/test_correctness.zig` over `tests/conformance/tests/netlist/` (`zig build test`) |
| A deck silently moving between PASS and XFAIL | the name list `tests/VERDICTS.tsv` | ratchet | full CPU run of `zig build test` |
| A tolerance too loose to see an error | every expected value moved 0.1%: a deck that still passes is LOOSE | perturbation (`--perturb`, reports) | `tests/test_correctness.zig`; nightly |
| A golden tighter than its oracle converged (ngspice at `reltol=1e-3` recorded at `rtol=1e-6`) | ngspice rerun on the deck at `reltol=1e-9`: a golden it fails was checking ngspice's Newton iterates | differential, against the oracle itself | `tests/conformance/tools/ngspice-converged.conf`, when a golden is recorded |
| A missing feature hidden as a skip | `* KNOWN GAP:` line in the deck: XFAIL keeps the run green, XPASS fails it | ratchet | same |
| Wrong Newton point, no crash | independent KCL residual under `abstol + reltol·max\|I\|` | certificate (`-Dcertify=true`) | `src/analysis/Circuit.zig` `kcl_cert`; nightly over the corpus |
| Wrong LU solve | LAPACK scaled residual ≤ 30 | certificate | `src/solver/tests.zig`, `src/solver/direct.zig` probes |
| Wrong device derivative | central finite difference at random voltages | property | `src/device/tests/jacobian_fd.zig` |
| Wrong integrator order | observed order `log2(e_h / e_{h/2})` on RC and RLC | convergence order | `src/analysis/tests/transient.zig` |
| Engine depends on node names, element order, impedance scale | rename, reorder, split, scale by k, 0 A source | metamorphic | `tests/metamorphic.zig` (in `test`) |
| Parser panic, leak, undeclared error | no panic, no leak, error from the declared set; same digest on reparse and after no-op rewrites | fuzz (`std.testing.fuzz`, structured and raw) | `src/frontend/tests/{fuzz,expr,measure,source,vec}.zig`, `src/frontend/fit/tests/sparam.zig`; corpus replay in `test`, `--fuzz` nightly |
| A deck in another dialect run untranslated, or a failed translation run anyway | the corpus runner translates every `tokenizer` deck with `sprack project --from <tokenizer> --to espice` first, and runs it from the translated tree: no `sprack` on PATH is `SprackNotFound`, sprack's exit 1 is `SprackRefused` (an error oracle's `unsupported_input`), any other exit `SprackFailed` | contract | `tests/test_correctness.zig` `translate` (in `test`) |
| A translation that loses input and still runs (HSPICE CTYPE=1, LTYPE=1, RELV, GMINDC through SpiceRack) | ESPice's own drop warning (`ignor…`, `skipped`, `unchanged`) on a routed deck: `DroppedInput` unless its `.expected.json` lists the line as a `stderr_line` check; a field ngspice's behavioural R, C or L network drops is warned, by name, and m= and tc1= are not | contract | `tests/test_correctness.zig` `droppedInput` (unit test) and `netlist/behavioural_dropped`; `src/frontend/reader_rcl.zig` |
| A statement in the ESPice language (`.espice 1`) written as the wrong legacy card | the legacy card written by hand from the spec's **Legacy** entry, per construct | unit | `src/frontend/tests/lang_lower.zig`, `lang_{analyses,devices,meas,stats,sweeps}.zig` (`test-frontend-lang`) |
| A deck in the language elaborating to another netlist than its legacy spelling | the legacy reader as reference implementation: the deck and its hand-written legacy twin read to the same dump (devices, models, analyses, options, measures); from disk through `Jobs.prepare`, a deck including a legacy file, a legacy deck including one in the language, a `.hdl` module and `.alter`, every query and `.meas` line bit for bit; each twin seen red on a planted port-order mutant | differential (twin) | `src/frontend/tests/lang_twin.zig` and the twin tests of each `lang_*.zig`; `src/tests/lang_deck.zig` |
| The spec page and the front end drifting apart | the `.espice 1` front's own page, `src/frontend/tests/lang_page.md` (`docs/using/language.md` at b788538, before 2353a42 rewrote it for the new reader; it goes with that front at the swap): every `espice` fence parses and lowers with no row; `diagnostics.md` lists exactly the catalogue's codes and severities | executed docs | `src/frontend/tests/lang_spec.zig`, `src/frontend/tests/lang.zig` |
| A legacy capability with no spelling in the language | name lists: every dot-card keyword of `tokenizer.Token.keywords` and every element letter of reference.md's Elements table is reached by lowering the page's fences, or is in `retired` with its reason; a retired name a fence reaches fails | name list | `src/frontend/tests/lang_spec.zig` "nothing lost" |
| Language front end panic, leak, undeclared error | any bytes after the header give coded rows or text, never a panic, a leak or another error; 2000 seeded token decks hold every oracle; each allocation failing once surfaces as `OutOfMemory` | fuzz, fault injection | `src/frontend/tests/lang_fuzz.zig` |
| A free instance name (`<letter>@<name>`, `?@`) read by its first letter | the conventionally named twin, its devices renamed: the same points, the same columns once the names are mapped back, the same `.meas` text; a `?@` card naming a `.model` of each type digests as that type's legacy card | metamorphic, differential | `src/tests/free_names.zig`; `src/frontend/tests/fuzz.zig` |
| An X card's actual read in the callee's scope: a Monte Carlo actual refused (`wn={wn}`) or silently bound to the callee's formal (`p={r}`) | metamorphic: renaming a subcircuit's formals changes no trial's value, over `p={p}`, `p={p*2}`, a two-level nest and `p={r}`; the nominal run equals the sweepless deck and the analytic divider | metamorphic, analytic | `src/tests/x_actuals.zig` |
| `.alter` replacing the wrong card: a lowered `?@name` or `<letter>@name` head appended beside its base card, or a legacy `name` that misses it | the legacy twin, whose alter card replaces its base card; metamorphic: an alter that re-states an instance unchanged runs as the base deck | differential, metamorphic | `src/frontend/tests/lang_twin.zig` |
| The spec page's signatures and the schema rows drifting apart | name lists: each analysis and reliability statement's `key=` and `[flag]` words on that page (`lang_page.md`) against its row's keys, both ways | name list | `src/frontend/tests/lang_spec.zig` |
| A docs deck in the language that runs differently from its legacy twin, or a refused deck said twice | each `docs/examples/X.esp` against `X.sp`: stdout (deck name masked) and the raw file (Date aside), byte for byte; every deck with `-r` and in the default mode; the first-circuit exercise and a V/L loop under `.op` each print one topology line naming the node or card, and the Error line, in both modes | executed docs, differential | `tools/doc_decks.sh` |
| A topology refusal blind to the analysis: a V/L loop or a cutset refused under `uic`, a node with no DC path run by a static operating point, a loop of V sources alone run at all | the closed forms of the `uic` run (an inductor across a source ramps as V t / L, a current into a capacitor as I t / C, a capacitor-only node keeps its charge); the list by hand of which queries solve a static, a transient's or no operating point | analytic, unit | `src/tests/topology.zig`; `src/core/validate.zig`; `src/frontend/tests/builder.zig` |
| An echoed expression (`FAIL=`, a `.wcd` bound) spelled as typed, so twins print differently | the hand-written canonical spellings; the legacy twin with other blanks reads to the same text | unit, differential | `src/frontend/Netlist/card_table.zig` `canonical`; `src/frontend/tests/lang_twin.zig` |
| Expression folding wrong | recursive reference evaluator | differential fuzz | `src/frontend/tests/expr.zig` |
| A card split or tokenized differently by the one-scan reader (`Ast.parse`) than by the line rules | the line splitter, PAT rewrite and tokenizer it shortcuts (`tokenizer.Lines`, `pattern.rewrite`, `Split`), card for card and token for token; hand-written line-rule cases and 20,000 seeded byte soups | differential | `src/frontend/Parse.zig` |
| A reader refactor changing what a deck parses to | the reader before the change: the SHA-256 of every deck's dumped `Netlist`, `.alter` runs, error and log lines, byte for byte over the corpus | golden, before and after by hand (`zig build nldump`; `nldump --ast` prints a deck's cards and tokens) | `tools/nldump.zig` |
| A reader refactor changing an error path or a message no corpus deck reaches (found by hand: a codemod rewrote three refusal messages and every corpus dump stayed identical) | the reader before the change, over seeded one-edit mutants of every corpus deck: the same dump, error and log lines; and the tree's string literals before and after, as multisets | differential and diff, before and after by hand (`reader_refactor.py mutants`, then `nldump --list` on both builds; `reader_refactor.py literals`; `--self-test`) | `tools/reader_refactor.py` |
| A binder or planner refactor changing the circuit a deck binds to, the plan the analyses get or the report the output gets | the front end before the change: the SHA-256 of every deck's dumped bound circuit (nodes, matrix pattern, batches, each instance's card name, rows and parameter bits), plan and report (every `core.Deck` field, each in one of the two; `Temper.eval`'s values; the nested runs) and of the cards elaboration may never reach (every `.model` card, every `.subckt` block), error and log lines included, byte for byte over the corpus, one process per deck so a crash is a row | golden, before and after by hand (`zig build goldens`, then `tools/golden.sh diff OLD NEW`; `prepdump --text bound`, `plan`, `report` or `rows` prints a deck's dump; `tools/golden.sh --self-test`) | `tools/prepdump.zig`, `tools/golden.sh` |
| The same circuit read from another text (a legacy deck and its translation into the ESPice language; one deck through two readers) binding, planning or reporting differently | the other text's dumps, by their semantic SHA-256: the same four dumps without what is only spelling (the title, a `.four`/`.fft` plot label, the log; `prepdump --fields` lists every field's class) and with every name in lower case and in path form, `flat_name.flatName` (`m.x1.m1` is `x1.m1`, `i(v.x1.vs)` is `i(x1.vs)`), the one map a recorded expectation's vector names take too. Required equal for every pair but the decks whose text uses `.vec`, a `PAT` source, a `POLY` form or an R, C or L that reads the circuit, which the tool marks and prints by name on every run: their own numeric expectation is their oracle | differential (twin), by hand (`tools/golden.sh pairs LEGACY NEW`); the map on the names of a hierarchical deck, and the markers on hand-written cards, in every build | `tools/flat_name.zig`, `tools/prepdump_text.zig`, `tools/prepdump_value.zig` (`test-tools-flat_name`, `test-tools-prepdump_text`, `test-tools-prepdump_value`), `tools/golden.sh` |
| A per-instance compile cache keyed wrong: a subcircuit instance reads another body card's expression, a wrong number with no crash (found by a planted key bug: the corpus golden and its mutants stayed identical, no deck has two body values at one column or two braced B texts of one length) | values derived by hand for two instances of a cell whose cards collide on the wrong key (same column; same length), and the card's next field read after the cached value | unit, every build (`values:` tests) | `src/frontend/tests/netlist.zig` |
| Swallowed out-of-memory | `checkAllAllocationFailures`: each allocation fails once | fault injection | 38 files under `src/` |
| SIMD lane differs from scalar | the `W == 1` instantiation of the same kernel, bitwise | differential | `src/solver/lane/`, `src/analysis/tests/` lane tests |
| Batch or lane leaks into a neighbour | each lane bitwise equal to its run alone, NaN and failing lanes included | differential | `src/analysis/tests/` "lane batches" tests |
| A `.four`/`.fft` reading a `.tran`'s result (#231) differs from its own run | the reader appended alone, bitwise; a `.tran` with other options, OP, columns or measures is not read | differential | `src/analysis/tests/session.zig` "read a matching .tran" |
| Parallel nondeterminism | `--jobs=1` against N and permuted ready sets: byte-identical | determinism | `src/analysis/tests/session.zig`; whole corpus nightly: `tools/determinism.sh` |
| Threaded device stamp differs from serial, or stalls on an unscheduled lane | the serial stamp, bitwise: the planes at one iterate (a bypass replay on tied terminals included, and against a fresh eval), a pass no worker ever runs, whole decks at 1 to 4 device threads | determinism | `src/analysis/tests/circuit.zig` "threaded", "bypass replay"; `src/tests/espice.zig` "same deck, same bytes"; whole corpus nightly: `tools/determinism.sh` |
| Crash, hang or blow-up on huge or deep input | exit 0 or a diagnostic, never a signal or a timeout, under an 8 GB cap | adversarial sizes | `tools/adversarial.py`; nightly |
| C ABI misuse | model of valid states under random call sequences, forged handles | stateful fuzz | `src/c_api.zig` |
| Output corruption | round trip of every f64 bit pattern | round trip | `src/output/` tests |
| `--measures` JSON disagrees with the printed `.meas` or mislabels a variant | the printed text line for line; the deck's own `.step`/`.data` values bit for bit; RC closed forms | differential | `src/output/measure.zig`, `src/tests/espice.zig` "--measures" tests |
| A corpus `measure` check passes a wrong value its printed 6 or 7 digits round away (tran/meas_param_expr) | the deck's oracle on the exact `--measures` f64 (a `.meas` result, an optimized parameter, a Monte Carlo `mean()`/`sigma()`); each stdout line is that f64 rounded to the 6 or 7 digits it prints | differential | `tests/test_correctness.zig` `measure`, "a measure compares the exact --measures value"; `src/tests/espice.zig` "--measures: an optimized parameter" |
| `--emir` terminal current wrong, mis-signed or mislabelled | Ohm's law on a divider, transient, `.op` and a `.dc`'s first point; Kirchhoff at every internal net, floating sources included; a sine's RMS and half-wave mean; `.meas EM_AVG` of the same branch and window; a CMOS inverter's load EM_AVG and supply average against C·V·f and its peak against the PMOS saturation current; the netlist's own nets and `.model` names under a mixed (partitioned) batch; the `.step` values; 1 job against 4, byte for byte | analytic, certificate, differential | `src/tests/espice.zig` "--emir" tests |
| `.option soa` excursion missed, doubled or mis-windowed, or a `soalimits` file shadowing a card (#238) | a limit set to the solved voltage itself (passes) and 1 mV under it (one excursion); a PWL ramp's crossings; the `.step`/sweep values; ngspice 45 `warn=1` warnings on the same deck | analytic, differential | `src/tests/espice.zig` ".option soa" tests (the ngspice windows inline: no dialect defines SOA output, so the suite keeps no SOA oracle) |
| `.wcd` worst-case distance wrong, or a guess reported as converged (#240) | closed-form β of a linear margin, signed; the exact design point of a parabola; Breitung's factor against a quadrature of the exact P_f; `.dcmatch`'s σ on a 5T OTA within 2 %; tangent rows against a finite-difference batch; 1 job against 8, byte for byte | analytic, differential, metamorphic | `src/core/form.zig`, `src/tests/espice.zig` ".wcd" tests |
| Browser build differs from native | the native espice at the same lane width, within 1e-9 | differential | `tools/playground/compare.js` (`pages.yml`) |
| A target or OS stops building | the compiler for every release target | cross compile | `cross.yml`; the gate on Linux and macOS |
| GPU differs from CPU | the CPU result of the same deck | differential | `zig build test -- --backend auto --jobs 1` (the placement users get) and the cpu-vs-cuda parity sweep, every deck under `--backend cpu` and `--backend cuda` (local; no GPU runner) |
| HIP backend miscompiles | kernel symbols present after an LLVM AMDGPU compile | compile probe | `build.zig`, in `test` |
| Abstraction costs run time | hand-written twin's assembly | codegen probe | `tests/codegen.zig` + `tools/asm_probe.py` (in `test`) |
| Release ships a broken artifact | smoke decks from a clean directory, a container with no `/nix` | smoke | `tools/release_smoke.sh`, `release.yml` |
| Docs example rots | the example compiled and run; every docs deck runs to exit 0 | executed docs | `docs/embed/host.c` in `test`; `tools/doc_decks.sh` in the gate |

## Gates

| Tier | Where | Contents |
|---|---|---|
| Edit loop | local, seconds | `zig build check --watch -fincremental`; `zig build test -Dtest-filter=… -- --filter …` |
| Merge gate | `test.yml`, `cross.yml`, `nix.yml` on every PR, push to `main` and merge queue | on Linux and macOS: `zig build test` in ReleaseSafe (every suite, fuzz-corpus replay, the corpus with its name list, metamorphic rewrites, codegen and HIP compile probes, the C API example, bench-adapter tests), every docs deck, release-matrix unit tests; every release target compiled; `nix flake check` and smoke |
| Nightly | `nightly.yml`, 06:17 UTC | corpus with KCL certificates, the perturbed corpus (LOOSE list in the summary), `zig build test --fuzz=20M` (every fuzz target), `tools/determinism.sh` (1 thread against 8), `tools/adversarial.py`, `zig build bench` against ngspice, VACASK and Xyce |
| Docs deploy | `pages.yml` on `main` | the playground's espice.wasm against native espice over the corpus |
| Release | `release.yml` on `v*` | the merge gate via `workflow_call`, every target at every ISA level with `zig build test` run where the runner can, bundle smoke outside Nix, checksums; `bench.yml` tests the chart scripts on a fixture (`tools/test_bench.py`), attaches the charts and appends the run to `history.tsv` on the `bench-history` release |
| Local only | a machine with a card | `zig build test -- --backend cuda --jobs 1` before any change to a GPU path lands; `tools/gpu_phases.py` refreshes `docs/performance/gpu-phases.tsv`, the input of the charts' GPU extrapolation |

A flaky test is fixed or quarantined the same day, never retried silently. A fuzz or determinism
failure becomes a checked-in input (`src/frontend/tests/fuzz_corpus/`, or a deck in the conformance suite).

## Exit criteria for a release

Each line is a yes or a number a script reads; none is typed from memory.

- `zig build test` passes in ReleaseSafe: the corpus at 100 percent with only `KNOWN GAP` XFAILs, `VERDICTS.tsv` unchanged or moved XFAIL → PASS only.
- The last nightly on the release commit is green: zero certificate misses, zero decks differ between 1 and 8 threads, no fuzz crash in 20M iterations per run.
- `zig build test -- --backend auto --jobs 1` passes on CUDA hardware for the release commit. `auto` runs some decks on the CPU (its price says the GPU loses them), so explicit `--backend cuda` correctness, every eligible device on the GPU, is the cpu-vs-cuda parity sweep over the whole corpus on the same commit. A backend that has never passed the corpus on a card is listed below as untested, and the README says so.
- Zero open crash bugs.

## Not yet tested

- **Debug builds**: the self-hosted backend diverges from LLVM (#25); the gate runs ReleaseSafe only.
- **GPU in CI**: no GPU runner; the GPU corpus runs locally, and HIP is checked by compilation only.
- **Merge gate budget**: a cold 4-core runner takes over an hour, past the 15-minute target.
- **The browser build**: wasm32 does not compile on this branch (the performance round's `u64`/`usize` sites in `src/solver/subtree.zig`, `src/analysis/executor.zig`, `src/analysis/gpu/devices.zig`), so the playground and its differential do not run; `pages.yml` deploys without them.
- **The SpiceRack route**: ESPice never runs a translator itself. The corpus's `tokenizer` decks and the two dialect doc examples run through SpiceRack's `sprack`, which `nix develop .#ci` puts on PATH: the flake builds it from Scouren/SPRack's `main` at the commit `flake.lock` pins, and `sprack-update.yml` moves that pin to the newest commit daily through a gated pull request. `sprack translate` writes one netlist, so a routed deck's `.include` reads the original, untranslated file.
- **Tolerance ratchet**: the LOOSE list is reported, not gated; it becomes a name list like `VERDICTS.tsv` once triaged.
- **Coverage**: no line or branch tool for Zig; kcov over the test binary is the cheap first step.
- **Mutation testing**: no tool; the substitute is a script flipping one comparison at a time.
- **Fuzz bookkeeping**: CPU-hours and corpus growth per target are not recorded, and nightly finds are not saved automatically.
