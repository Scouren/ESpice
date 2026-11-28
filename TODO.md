# TODO: what is left, and exactly how to do it

Written 2026-11-28 when the session paused. Branch `dev/netlist-language`, PR #267 into
`dev/performance`. Read `handoff/README.md` first (goal, rules, decisions 1-10); this file is the plan
from here. Delete it at the swap (E15), with `handoff/`.

## 1. State

| Section | State | Where |
|---|---|---|
| Gate fix (the four `.espice 1` page tests) | done, pushed | 6f96be7 |
| E2 globals, E3 templates | done, pushed | b90f951..1044987 |
| E4 expand | done, pushed | spec aa13048, code e0adf5e, 22634fd |
| P4 `device.build` | done, pushed | spec 7ea2c50, code e89a8ef..1fda8b3 |
| E5 publish | done, pushed | spec 8a24d62, code 1cbe195..ecfa731 |
| E6a sources and waves | done, pushed | spec 3d90ddc, code de13644, f710dc9 |
| E6b-1 references and filters | done, pushed | spec 8296557, code a826ab6, 427ae8f, fix 62b72c6 |
| **E6c ports** | **spec measured, review NOT done** | `handoff/spec/E6c-ports.md`, `handoff/spec/E6c/` |
| E6b-2 behavioural tapes | not started | scope: `handoff/spec/E6b1-references.md` section 12 |
| E7 to E14 | not started | plan part 4 |
| E4b conditional bodies, shrink pass | not started | `handoff/spec/E4-brief.md`; `handoff/README.md` section 8 |
| E15 swap | blocked (SPRack), needs the owner's go-ahead | plan part 5 |

Measured at 62b72c6 (light, by the lead): core 162, elab 83, esp 99, lang 263, catalog 68; heavy (by the
implementer): device 45/45, frontend-Jobs 133/133, tests-espice 261 pass, 6 GPU-only skips (267).
`loc src/frontend` production 26602, `src/frontend/elab` 2042. CI: the last fully finished gate is
d02133e (both release-safe jobs green, every step incl. allocation-failure/KCL and docs decks; all
four cross builds green; nix flake check green). The run on 62b72c6 had not reported when this was
written: read it first (`pull_request_read get_check_runs`), and fix any red before new work.

## 2. Next steps, in order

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

## 3. The method each section followed (keep it)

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

## 4. This container's toolchain (it is lost with the container)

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
