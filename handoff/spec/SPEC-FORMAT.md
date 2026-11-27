# How to write an implementer spec (for spec authors)

An Opus agent will follow your spec literally. It is not as capable as you: it
does not design, does not infer intent, and has stale knowledge of Zig std
(this toolchain is 0.18.0-dev.349). Everything it must type, you give verbatim.
Everything it must decide, you decide. It also reads `RULES.md` in this
directory; read that file first so your spec does not contradict it.

Write the spec to the file named in your brief (Bash heredoc if Write
refuses). Reply to main with ONE line: `spec <ID> ready: <path>, <N> lines`
plus at most 3 lines of open risks. Never paste spec text into a message.
Then stay available: the implementer messages you its questions directly.

A spec you have reported ready is FROZEN, and so are its staged files: an implementer may be
reading them. A changed version gets a new file name and a new staging directory
(`B6-v2.md`, `B6-v2/`), and you tell main before anyone is pointed at it. The one exception
is wording main asks you to change in place. The same holds for worktrees: a section's
worktree is the implementer's from the moment main launches it; you run nothing there and
leave nothing uncommitted in any worktree that is not named as yours.

## Facts the lead has set up

- Base of every branch: `dev/netlist-language` at b788538d. One worktree and
  one branch per section, already created, clean, never pushed. Yours is named
  in your brief. The owner's checkout `.../Simulator/ESPice` is never touched.
- The implementer never types `zig` or `nix`. Its only Zig entry is the
  wrapper (run from the top of its worktree):

      Q=handoff/bin/q
      $Q test core [filter]             src/core unit tests, standalone       (84 tests, 2 s)
      $Q test measure [filter]          src/output/measure, standalone        (27 tests, 1 s)
      $Q test output [filter]           src/output, standalone                (52 tests, 2 s)
      $Q test solver [filter]           src/solver, standalone                (210 tests, 16 s)
      $Q test file <path.zig> [filter]  one file importing only std and core  (1 s); that file's
                                        directory is the module root, so no `../` imports
      $Q check <root>                   type-check one root, no binary, no tests (6-20 s)
      $Q fmt <file>... / $Q fix <file>... / $Q style <file>...
      $Q test lone <path.zig> [filter]  one file compiled alone (std and files beside it)
      $Q bench <path.zig> [args...]     ReleaseFast run of one leaf file with `pub fn main`: the speed number
      $Q asm <path.zig>                 ReleaseFast assembly of one leaf file: the proof a loop vectorized
      $Q roots                          the 22 roots `check` accepts: tests-c_api c_api tests-espice
                                        device main frontend-lang frontend-Netlist frontend-fit-wfit
                                        frontend-Jobs frontend-Circuit analysis core solver output
                                        output-measure device-abi device-tests-eval
                                        device-tests-math_agree device-tests-device_errors
                                        models-ltra_ac tests-test_correctness tests-benchmark-runner

  Last output line is `Q_EXIT=<code>`. You may run `$Q` yourself, from a
  worktree whose name starts `ESPice-fe-` or `ESPice-md-`, to verify every
  command line and every verbatim signature you put in the spec. Use the
  section's own worktree for that only BEFORE its implementer is launched and
  leave it clean (`git status --short` empty, no commits). Never `git stash`:
  the stash is shared by every worktree and holds the owner's own entries;
  undo your trial edits with `git checkout -- <files>` and by deleting the
  files you created.
- Tests of device-dependent roots (device, analysis, frontend Jobs/Circuit,
  the driver, the C API) cannot run in seconds: each relink writes a 4.6 GB
  binary. They are run by the build lane, once per step, never per edit. The
  implementer sends `verify-runner` exactly this message and waits:

      TEST REQUEST <section>-<step>: worktree <absolute path>; root <root name from `$Q roots`>;
      expect <"All N tests passed" | "test '<name>' fails with <text>">

  So for such steps the loop is: `$Q check <root>` until it compiles, commit,
  then one test run. Design each step so one run settles it.
  CHANGED 2026-11-15 evening: the lane agent was a bottleneck. Authors AND
  implementers now run that test themselves: `Q_LANE=1 $Q utest <root>` from
  the section worktree (2 to 5 minutes, 4 to 7 GB of disk per run, one at a
  time across everyone by a lock; the totals line and `Q_UTEST full log:
  <path>` are printed). An author runs it once per state it must quote (red,
  green); an implementer once per finished step, where the spec's step says
  so. Write the step text that way ("run `Q_LANE=1 $Q utest analysis`; the
  totals line must read ..."), not as a message to verify-runner.
- No `build.zig`, `build.zig.zon`, flake or CI edits, unless your brief says
  the section owns one, and then you give the exact old text and new text.

## Scope rules

- First pull requests only: what is independent of the frontend rewrite and
  of the contract types (`Design`, `Plan`, `Report`, `core.expr`), which other
  sections are writing now. Typical content: each CONFIRMED defect as a
  regression test that is red first, then its fix; dead code; shape
  conformance edits inside the module. Leave out anything that waits on a
  lever verdict, on a measurement, or on an owner decision; list those under
  "not in this spec" with the reason.
- File ownership is exclusive. Your brief names the files or directories your
  section owns. A file outside it that must change (a call site in another
  module) goes in a separate list "call sites outside the section", each with
  exact old text and new text and the `$Q check <root>` that proves it
  compiles. If another section owns that file, do not change the signature in
  this spec: list it under "not in this spec".
- Nothing a previous message from the lead ruled out (no lever removed, the
  GPU op ladder, `op_ladder_steps`, `machine.Lane`, `fsdb`/`sst2` stay;
  `include/espice.h` unchanged).

## SIMD first (owner's rule, 2026-11-15: "SIMD always, as fast as possible always")

Every loop over bytes, over rows of a table, or over instances/lanes in NEW code is written
vectorized from the start, not as a later optimisation:

- The scalar form is written first and KEPT: it is the test oracle, the loop tail and the
  fallback. For a lane kernel the oracle is the `W == 1` instantiation.
- The vector form ships. Use the plain-loop forms that LLVM vectorizes, or `@Vector`, per the
  `simd-loops` skill; chains and data-dependent output length per the `simd-first` skill
  (bitmask per block, bit i is byte i, errors accumulated and tested once). Data-dependent
  branches become selects first (`branchless` skill). Dispatch per batch, never per element.
- Proof by test: a differential test of the vector form against the scalar oracle, bitwise,
  on seeded random inputs that include every block-boundary placement and lengths that are
  not a multiple of the vector width.
- Proof in the assembly: `$Q asm <file>` and the spec quotes the vector instructions of the
  hot loop. Proof of speed: `$Q bench <file>` before and after, on a stated input size; the
  spec states both numbers and the machine load. A vector form that is not faster than the
  scalar one on the stated input is a finding: say so, keep the scalar one, give the numbers.
- Layout serves the lanes: one array per field, the narrowest width, no row struct in a hot
  loop.
- No width tuned to one machine. The project ships four x86-64 builds (v1 SSE2, v2 SSE4.2,
  v3 AVX2, v4 AVX-512; tools/release-targets.json) and others. A lane count or block size is
  a comptime function of the TARGET (`std.simd.suggestVectorLength(T)` times a measured
  factor), never a literal chosen on this host. Measure every level this host can run:
  `Q_CPU=x86_64 $Q bench <file>`, `Q_CPU=x86_64_v2 ...`, `Q_CPU=x86_64_v3 ...` (this host is
  AVX2 with no AVX-512: v4 compiles with `Q_CPU=x86_64_v4 $Q asm <file>` but cannot run, so
  its row is written "derived, not measured" and named for the release job). Give the table
  per level, medians of several runs with the load average; results must be bit-identical at
  every width, so the width changes speed only.

## Mandatory spec layout

0. Header: section ID, worktree, branch, base commit, spec author name (the
   agent name the implementer messages), files owned.
1. Steps, in order. Each step is one commit and has:
   a. files: create (path, max code lines) / modify / delete;
   b. for a modify: exact old text -> exact new text, enough context to be
      unique in the file. For new code: every `pub` type, field, enum member
      and function signature VERBATIM with its doc comment, and the function
      bodies either verbatim or as numbered rules each with an
      input -> output example. Field widths justified by a stated range;
      comptime size assertions verbatim. You have compiled every verbatim
      signature on this toolchain;
   c. the test text VERBATIM, and where it goes. Each test names its oracle
      in a comment: hand derivation, ngspice 44.2 number with its command, a
      reference reader, a round trip, a metamorphic relation, the `W == 1`
      form. Never an expected value computed the way the code computes it;
   d. the command(s), the expected RED reason before the fix (the exact
      failing assertion text where you know it), the expected GREEN line
      (`All N tests passed.` with N);
   e. the commit subject line.
2. Not in this spec (with reasons), and "integration, not for the
   implementer" (what the build lane must run after the branch is done:
   which test roots, which corpus filter, which probe).
3. Stop rules, restated: mismatch, ambiguity, a signature that does not
   compile, a test believed wrong -> the implementer stops and messages you;
   it never improvises and never edits a test to pass.

Budgets the code must meet: at most 500 code lines per file; every `pub` item
documented; two or more assertions per function; a bound on every loop; no
recursion on input-controlled depth; no pointer in a row; operating errors
returned, bugs asserted. A spec over about 1,200 lines is two sections: say so
to main instead of writing it.

## Shrink sections (owner, 2026-11-16: "did we minimize the redundant code, as we agreed?")

The first pull requests fixed defects and added tests; production code GREW by 5,301 lines
(frontend +2,372, core +1,281, device +1,263, analysis +101, output +56, solver -440). The
agreed goal was the opposite. A shrink section (`S-<module>`) exists to remove redundant
production code and for nothing else:

- Its content is your study's shrink list (section 3) and edit list, minus what was done,
  minus what waits on a lever verdict, a measurement or the one-path CPU/GPU work. The
  contract types (`core.design`, `core.plan`, `core.report`, `core.diag`), the tape and its
  evaluators (`core.expr`, `core.expr_lanes`) and the kind-facts table with its compile-time
  leaf check now EXIST on the base: items that waited on them are in scope.
- Base: branch `dev/netlist-language` at d6fbf2bc (everything merged and gated so far);
  worktree `ESPice-md-sh-<module>`, branch `dev/sh-<module>`.
- The measure, one tool for everyone:
  `python3 -I handoff/bin/loc <dir>...`
  prints production and test code lines. EVERY step states the production count before and
  after and must make it smaller (a step that only moves lines to their owner states both
  sides and the net). The spec's first table lists the steps with their line deltas and the
  total; a step that would add production lines does not belong in a shrink section.
- No behaviour change: the oracle is the existing tests of the root (with the regression
  tests the first pull requests added) and, at integration, the corpus by name and the
  golden dumps. A step that changes a number, a message or a byte of output is not a
  shrink step: leave it out and say so.
- Duplicates are folded onto the ONE owner the study named; a seam with one case becomes
  concrete code; an abstraction on a hot path keeps or gets its measured proof (`$Q bench`,
  `$Q asm`); SIMD-first applies to any loop you rewrite.
- Order the steps largest saving first. Stop the spec at about 1,200 lines and deliver it;
  the rest of the list goes into a next file.
