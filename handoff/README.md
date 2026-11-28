# Hand-off: ESPice's new frontend (read all of this before any command)

**Resuming? Read `TODO.md` at the repository root after this file: the state, the next steps in
order, the method, and how to rebuild the toolchain in a container that cannot fetch GitHub tarballs.**

This directory is a hand-off between two sessions. It is not part of the product:
delete `handoff/` in the commit that makes the swap (section E15), or before PR #267 merges.

## 1. The goal

`espice` reads ONE input language: the ESPice language of `docs/using/language.md`, with no
`.espice 1` header. Every other dialect (ngspice cards, HSPICE, Spectre) is converted outside
ESPice by `sprack`. The frontend ends at about 6,400 production lines; today it is 24,963
(old frontend 20,922 + new reader 3,794 + elaborator so far 247).

The work left, in order:

1. Elaborator sections E2 to E14, written beside the old path, which keeps shipping.
2. The swap (E15): `espice` runs on reader + elaborator, and the old directories are deleted.
3. The owner merges PR #267 (`dev/netlist-language` into `dev/performance`); the release goes out
   through PR #265 (`dev/performance` into `main`). The GPU gate is the owner's, later.

The plan is `spec/E-elaborator-plan.md` (344 lines): part 1 input to output, part 2 what the old
code does that the new path must still do (every old file with its fate), part 4 the sections,
part 5 the deletion order, part 6 risks.

## 2. Where things stand

| Piece | State |
|---|---|
| New reader `src/frontend/esp/` (3,794 lines, vector lexer) | done; 99 tests (`q test file src/frontend/esp/tests.zig`) |
| Contract types `src/core/{design,plan,report,diag,variants}.zig`, `expr.zig`, `expr_lanes.zig`, `intern.zig` | done |
| Device catalog `src/device/catalog/`, `select.zig` | done; called only by its tests |
| P2 language twins `tests/lang/examples/` (25 decks) | done, commit 1ba9945e |
| E1 root and declare `src/frontend/elab/` (247 lines) | done, commits ce49e53d, ab6a80fd, d5dfe307; 19 tests |
| E2 globals and functions | spec and staged files ready (`spec/E2-globals-functions.md`, `spec/E2/`); NOT implemented |
| E3 templates | spec and staged files ready (`spec/E3-templates.md`, `spec/E3/`); NOT implemented |
| E4 expand | NO spec. `spec/E4-brief.md` is what its spec must settle; `spec/E4-draft/` is an unfinished, never compiled draft |
| P4 `device.build(Design)`, E5 to E14, E15 | not started; scope in the plan, part 4 |

Nothing shipped calls the reader, the catalog or the elaborator yet.

**What is proven at the tip, and what is not.** Passed on the last machine (Debug): `core` 161,
`solver` 231, `output` 57, `output-measure` 31, `tests-c_api` 23, `c_api` 5, the reader 99, the
elaborator 19, and the type-check of `frontend-elab_tests`. NOT run since commit d6fbf2bc (114
commits back): `tests-espice`, `analysis`, `device` and its test roots, `main`, the `frontend-*`
roots of the old path, and the corpus. That machine could not hold the build (a Debug
`tests-espice` needs over 7.5 GB in one compiler process). The project's merge gate, ReleaseSafe
`zig build test`, has never run on these commits. GPU-only code is compiled by no run so far.
`release/release-notes.md` ("Still to prove before a release") lists every such gap.

**Your first job is therefore the gate.** PR #267 runs `test.yml`, `cross.yml` and `nix.yml` on
every push to this branch. Read the result of the run on the hand-off commit
(`gh pr checks 267`, then the failing job's log). A red check is a regression from the 223
commits since b788538d: find the commit (`git bisect` over first-parent merges, each section is
one `--no-ff` merge), fix it red then green, and only then go on to E2.
`goldens-baseline-b788538d/` holds the old path's recorded hashes of 1,097 corpus decks
(`REPORT.txt` says how they were made; `spec/G-goldens.md` how they are compared): a hash that
differs at the tip must be explained by a named commit.

## 3. How to run things

`handoff/bin/q` is the wrapper every spec calls `$Q` (set `Q=handoff/bin/q`, `SPEC=handoff/spec`,
run from the repository root). It was ported from the last machine's queueing wrapper and only
syntax-checked: if a line of it is wrong, fix the wrapper, not the spec.

- `handoff/bin/q zig` must show the pinned Zig, `0.18.0-dev.349+d924f83bf` (the flake's `ci`
  shell provides it: `nix develop .#ci`). Another Zig version will not compile the tree. If you
  cannot get that Zig, stop and tell the owner; do not port the code.
- Light (seconds, a few hundred MB, no dependencies beyond Zig): `q test file <f>`,
  `q test core|measure|output|solver`, `q bench`, `q asm`, `q fmt`, `q style`. Every elaborator
  test so far runs as `q test file src/frontend/elab_tests.zig`.
- Heavy (`q check <root>`, `q utest <root>`, `q corpus`): they compile 88 VerA-generated device
  objects and fetch `OpenFAT/VerA` and `OmarSiwy/Gompute` (`build.zig.zon`) and the submodule
  `tests/conformance`. Use them when a step names them. Where you cannot run them, CI on the PR
  is the heavy gate: push, then read the checks.
- `handoff/bin/loc <dir>` prints production and test code lines: the number a step states.
- Flags everywhere: `-Doptimize=Debug -Dgpu=false -Dcuda-arch=none -Dhip-arch=none` (the wrapper
  passes them; `Q_OPT=ReleaseSafe` changes the mode).

The specs were written for implementers on a shared 15 GB machine. Ignore what they say about
waiting for memory, queued or detached runs, `waitcheck`, `Q_LANE`, lane rationing and agent
names (`main`, `spec-e1`, `impl-e1`: those sessions are gone). Where a spec says "stop and message
the author", you are the author: decide by the rule "least code, no behaviour change beyond the
step's stated one, proven by a named test", and write the decision in the commit body.
Do not copy the `Claude-Session:` trailer printed in the specs; end commits the way your own
session is told to.

## 4. The method (the owner's, binding)

- `AGENTS.md` and `TESTING.md` at the repository root bind every change. Read them first.
- Data-oriented, SIMD first, least code: answer the six data questions before code; SoA tables,
  narrow widths, typed `u32` handles; a lane axis wherever one exists, with the `W == 1`
  instantiation as the scalar oracle, a bitwise differential test over block boundaries, the
  vector registers shown in `q asm`, and `q bench` at `x86_64`, `x86_64_v2`, `x86_64_v3`. Not
  faster at a level means that level keeps the scalar path. `spec/SPEC-FORMAT.md` has the form.
- Spec first, then implement. A section's spec is literal: exact files, signatures with doc
  comments, assertions, loop bounds, capacities and the diagnostic at each, every test with its
  oracle, numbered steps with one commit each and the exact proof lines. The owner's way is a
  strong model as spec author and an Opus agent as implementer under `spec/RULES.md`; alone, you
  are both, and the spec is still written first. E1 to E3 are the examples to copy.
- Proof per step. Bug fix: the oracle named in the commit, the new test shown RED on the unfixed
  code and GREEN on the fixed code. Shrink or move: `loc` before and after in the commit body and
  it goes down; the list of test names unchanged. An expected value is never produced by the
  code under test: the guide's example, a recorded measurement, or a hand derivation.
- One commit per step, never squashed, so any step can be reverted alone. Sections join with
  `--no-ff` merges if you branch; otherwise commit straight on `dev/netlist-language`.
- Every `pub` item has a doc comment; every file stays at or under 500 code lines; `q fmt` and
  `q style` are clean on every changed file.
- Never skip or disable a test, loosen a tolerance, edit `tests/VERDICTS.tsv` by hand, or weaken
  a NaN gate, an allocation-failure path, an `errdefer`, a trust-boundary check or an assertion.
- A user-visible change gets its `CHANGELOGS.md` line (the file's own style: what is true, what
  it was before, the oracle, numbers only if measured) and its `docs/using/diagnostics.md` row.

## 5. Limits the owner set

- Push to `dev/netlist-language` only. Never to `dev/performance` or `main`, never a force-push,
  never merge a pull request.
- GitHub is read-only beyond that push: no comment, no edit, no new issue or pull request,
  unless the owner asks. Draft text for the owner instead.
- Nothing is committed to the `tests/conformance` submodule or its repository
  (`OpenFAT/VAMS-Conformance-Suite`). Reading it is fine.
- SPRack is another repository: do not change it. Record what it must do (section 7).
- No project content goes to any service other than the repository's own GitHub.

## 6. Decisions already taken (do not reopen without the owner)

1. Legacy decks reach ESPice only through an external translator; ESPice keeps no legacy reader.
2. E5 writes today's `frontend.Prepared` through an adapter: nothing outside `src/core` reads
   `Design`, `Plan` or `Report` before the swap. A hole in the contract types gets its column in
   the section that first needs it.
3. The corpus (921 ngspice-syntax decks) is translated at test time by the `sprack` pinned in
   `flake.lock`, cached per deck; no generated deck is committed. The owner was told and did not
   object; it is not an explicit yes.
4. The re-spelled example decks live in `tests/lang/examples/`; `docs/examples/` stays as it is
   until the swap, because the shipped program still reads it through the old `.espice 1` front.
5. E1: a second `.subckt`, `.model` or `.func` of one name is `duplicate_name`; an include loop is
   refused where it closes (32 levels); a NaN condition is `not_a_number` and false.
6. E2: a name stands for its last kept top-level definition for every reader; a `.func` body
   reads its formals and the globals only; a condition that reads a name any `.if` arm defines is
   refused (`conditional_name`, 5017), never silently bound.
7. E3: scope is own, then global; a nested `.subckt` definition is refused; an `.if` chain inside
   a `.subckt` body is refused for now and comes back as guarded rows chosen per instance (the
   follow-up "E4b" of `spec/E4-brief.md`); `m=` on a subcircuit instance is a built-in multiplier
   whose product goes into each child's `mfactor`, as ngspice and the old reader do.
8. Line ceilings of the plan are estimates: E1 came to 247 for 180, E2 to 187 for 120, E3 to 353
   for 220, each accepted. A shrink pass over `src/frontend/elab/` runs before the swap.

9. The owner, 2026-11-28: ESPice is a new language. Where the old reader or ngspice has a quirk
   that contradicts `docs/using/language.md`, the guide wins: the quirk is the translator's (SPRack)
   to rewrite, and the legacy differential is no oracle for that case (a hand derivation from the
   guide and the device model's equations is). Decided under it, by the lead:
   - `m=` on a subcircuit instance is m identical copies in parallel: currents scale by m,
     voltages do not. Every device with a multiplier takes the product; a voltage-defined element
     (V, E, H, a `v=` B) does not (parallel copies of an ideal source are that source). This is the
     old reader's set, so E4 stands; whether an inductor's `mfactor` binds as L/m is checked at
     integration (E4 spec, section 9).
   - Monte Carlo and mismatch with `m=` (E12): a global (process) draw is one draw shared by the
     copies; a local (mismatch) draw's sigma scales by 1/sqrt(m), the spread of m averaged copies.
   - An isource's `sffm(... td=)` is a delay, as the guide says, not ngspice's modulation phase
     (isrcload.c); without a delay field in `isource.va`, E6a refuses `td=` there.
10. E6 is split (lead, at E6's spec): E6a sources, waves, `pwl`, the AC and distortion rows and a plain
   `.tran` (about 410 lines measured). E6b splits again: E6b-1 instance references (risk 3: a
   `DeviceId` type and a `Batch.refs` column; `probe=` of F and H, `inductors=` of K, `i()`), the
   `laplace pole delay` filters and `port z0 hblin_*` (about 350); E6b-2 the behavioural tape and
   `table` (about 490). A negative wave time or frequency is refused (`out_of_range`): the model's
   sentinels would make it a wrong waveform with no message.

Corpus facts behind 5 to 7 (`tools/corpus_counts.py`, the 1,097 `.sp` files of the corpus): `.if` inside a `.subckt` 0,
nested `.subckt` 0, `.param` inside a top-level `.if` 0, `m=` on an X line 4.

## 7. Open, for the owner (record, do not decide)

- **The swap is blocked on SPRack.** Its `espice` target writes the old dialect with the
  `.espice 1` header (`SPRack/grammars/espice.spgrammar:4-6`). Until it writes the final language
  no corpus deck reaches the new reader. The requirements are collected in
  `spec/E3-templates.md`, heading "For the translator (SPRack)"; add to that list as you go.
- `m=` and the isource `sffm td`: decided, section 6 decision 9.
- PR titles are stale ("(.espice 1)" on #267, "ngspice-only reader" on #265). Draft new titles
  and bodies; `release/release-notes.md` is the draft so far. It claims no speed-up: no commit
  measured the shipped executable end to end.
- `docs/using/dialects.md` and a changelog line for "espice no longer reads ngspice cards".
- From the last gate: three commits not classed as visible or internal (2c49c28e, 9c3fbf0d,
  d17356a3); `espice --emir=f --backend cuda` now fails with `EmirNeedsCpu` (did it run on the
  CPU before?); the lane stop test `almostEqualUlps(t, t_stop, 100)` (5a9bb9c7); the deferred
  frame steps; `par_eval.zig` at 506 code lines; VerA's Debug-only `su_ok` field.
- The owner has uncommitted work on `dev/performance` on their own machine that overlaps files
  this branch changes. It is theirs to reconcile; do not touch `dev/performance`.

## 8. Owed before the swap

- E4b conditional bodies; the `select_agree` test's oracle is the OLD frontend's selector and
  needs another oracle before the old frontend is deleted; the guide sentences listed under
  "Guide sentences owed" in the E2 and E3 specs go into `docs/using/language.md`; the 86
  error-status corpus decks need a map from old error names to the new diagnostics; the `rows`
  golden dumps legacy cards and is no oracle for the new path (plan, part 6).
- For E12: a draw's site key must name its defining global (E2 spec, heading "For E12").

## 9. What is in this directory

| Path | What |
|---|---|
| `bin/q`, `bin/loc`, `bin/check_style.py`, `bin/build_options.zig` | the wrapper and what it calls |
| `spec/E-elaborator-plan.md` | the plan |
| `spec/RULES.md`, `spec/SPEC-FORMAT.md` | implementer rules; the form of a spec |
| `spec/E1-root-declare.md` | E1's spec (implemented; the example of the form) |
| `spec/E2-globals-functions.md`, `spec/E2/` | E2: spec and byte-exact staged files |
| `spec/E3-templates.md`, `spec/E3/` | E3: spec and staged files |
| `spec/E4-brief.md`, `spec/E4-draft/` | what E4's spec must settle; an unfinished draft |
| `spec/A2-contract.md`, `A3-lanes.md`, `D-catalog.md`, `G-goldens.md` | specs the plan cites: contract types, lane evaluator, device catalog, goldens |
| `study/canonical-rows.md`, `study/lang-front.md` | the two studies the plan cites |
| `release/` | release notes draft, the commit table of b788538d..2c357ec6, the changelog lines and diagnostics rows already committed |
| `goldens-baseline-b788538d/` | recorded hashes of the old path over the corpus |
| `tools/corpus_counts.py` | the script behind the corpus counts above |

Paths in these files were rewritten from the last machine's to repository-relative ones. A path
that names another worktree (`../ESPice-fe-*`, `../ESPice-md-*`) names something that no longer
exists; its commits are all in this branch.
