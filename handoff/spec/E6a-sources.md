# Spec E6a: sources and waves

Read `RULES.md` in this directory first, then all of this file. Zig is 0.18.0-dev.349.

**Every number below was printed by a run** of the staged files (author's phase 2, base d02133e = E5 landed,
2026-11-28, 4 cores, 15 GB); one line was respelled to compile and two findings changed the staged files (section 15).

- Section: **E6a** of `E-elaborator-plan.md` part 4, the first half of "E6 sources, waves, behavioural" (split, plan
  correction 1). Base: `dev/netlist-language` with **E5** landed (spec `E5-publish.md`, staged `E5/`; the E5 facts this
  spec rests on are listed in section 13, to recheck when E5 lands).
- Worktree `.`, the branch your launch prompt names. Spec author: the session that hands you this file.
- `$SPEC` = this directory. `$SPEC/E6a/step1`, `step2` hold the byte-exact files of each step at their paths in the
  tree, and a `.diff` beside each step for every file they replace (to read, not to apply).
- Files owned. Created: `src/frontend/elab/sources.zig`, `src/frontend/elab/sources_test.zig` (step 1). Replaced by a
  staged version: `src/frontend/elab/{template,expand,root,publish,testing,root_test,expand_test,template_test,
  publish_test}.zig`, `src/frontend/elab_tests.zig`, `src/device/build.zig`, `docs/using/language.md` (the sin
  cell, 2.7) (step 1);
  `src/frontend/tests/elab_agree.zig`, `src/tests/lang_deck.zig` (step 2). Nothing else: not `src/core` (no contract
  column, no diagnostic code), not `src/frontend/esp`, not `Jobs.zig`, `Problem.zig`, `build.zig`, no other doc.
- **What `espice` runs by default does not change**: only `Options.language`, tests and `prepdump --lang` take the new
  path (E5).

## The first questions, answered

1. **Scope.** A `vsource` or `isource` statement in full but for `port`, `z0`, `hblin_*` and a current source's
   `distof*` (plan correction 3): `dc`, the six waves with their `.tran` defaults, a pwl's
   points as list writes and its tail past 64 points, `ac`/`acphase` and a voltage source's distortion tones into the
   plan's AC rows, the AC drive; and a plain `.tran` (stop, step) taken from E9 as E5 took `.op`.
2. **Data.** A source's settings take a fixed layout of `template.Key` rows (section 3); what is no device write (the
   plan values, a pwl's points) rides the same key run as `sources.aux_base + k` keys, which the expansion keeps beside
   each instance (`Expanded.aux`), so every value is evaluated per instance on E4's lane path.
3. **The oracles, named before the code.** The language guide and the source models by hand (sources_test.zig); the
   legacy path, a differential over every field both paths share (elab_agree.zig, on the docs twin `sources`, a deck of
   every wave and setting, the corpus deck `pwl_long`), except where the old pass contradicts the guide: there the
   guide and the model's equations are the oracle, by hand (owner's ruling, README decision 9, section 2.6); the run of the twin `sources` against its legacy twin, every
   point bit for bit (lang_deck.zig); the `W == 1` instantiation, bit for bit.
4. **SIMD.** The lane axis exists: the instances of one template. Section 5.
5. **Twins.** `sources` runs end to end here. `controlled` waits for E6b (its `B1` is a `bsource`; less F1, H1 and B1
   it is E5's). `diode_rectifier` waits for E7 (`.model` diode), E9 and E10 (`.meas`).

## 0. Hard facts

1. Only the wrapper runs Zig, one command at a time, from the top of the worktree:

   ```sh
   Q=handoff/bin/q
   SPEC=handoff/spec
   $Q test file src/frontend/elab_tests.zig   # light; green ends `All N tests passed.` then `Q_EXIT=0`
   $Q check <root>                            # device, frontend-Jobs, tests-espice, main
   $Q utest <root>                            # heavy: device, frontend-Jobs, tests-espice; ONCE, after the commit
   $Q fmt <files> ; $Q style <files>          # clean prints only `Q_EXIT=0`
   python3 -I handoff/bin/loc <paths>
   ```

   Before each `q check` or `q utest`: `free -g` at least 10 GB available, `df -h /home/user` at least 15 GB.
   Never `q corpus`, `zig build test`, `zig` or `nix`.
2. Costs measured: `q test file src/frontend/elab_tests.zig` about 1 s; `q check device` 96 s, `frontend-Jobs` 42 s,
   `tests-espice` 45 s, `main` 4 s; `q utest frontend-Jobs` 178 s (first, compile 1 min, 5 GB peak) then 71 to 81 s;
   `q utest tests-espice` 317 to 386 s; `q utest device` 86 s. Each heavy run with a new test binary adds 2 to 6 GB to
   the shared cache.
3. One commit per step, the subject and body given, then the attribution lines your session is told to end commits with.

## 1. Plan corrections

| # | The plan says | Fact | This spec |
|---|---|---|---|
| 0b | (not said) | Lead, after review (2026-11-28): a negative pulse time or sffm `fm` is refused, not kept | 2.6 cases 2, 3 |
| 0 | (not said) | Owner's ruling (README section 6, decision 9): the guide defines the language; where the old pass contradicts it, the guide wins, the rewrite is the translator's, and the legacy differential is no oracle for that case | section 2.6: each case, its hand test, its translator line |
| 1 | E6 "sources, waves, behavioural", ceiling 220 | Projected about 900 production lines (author's breakdown, before any code): A sources and waves about 160; B pwl lists and tail about 80 (+40 for the tail); C plan rows about 90; D `bsource` to `Design.tapes` about 420 (elaborator 120, the device's lowering of `core.expr` into the bsource opcodes about 300: legacy `bsrc_tape.zig` + `net_tape.zig` = 505); E the forms `laplace pole table delay` about 130; F the gate and glue about 20. The lead split it (decision of 2026-11-27): **E6a = A+B+C+F**, target about 350, stop line 500; **E6b = D+E** | this spec is E6a; measured **+421**: `src/frontend/elab` 1355 → 1762 (`sources.zig` 161, `template.zig` 342 → 412, `expand.zig` 371 → 481, `root.zig` 82 → 105, `publish.zig` 137 → 180), `device/build.zig` 144 → 158 |
| 2 | "`bsource` -> `Design.tapes`"; forms as `ListWrite` rows | not in E6a | **E6b inherits** (section 12): D and E above; the corpus counts (1,110 `.sp` files: a B card in 56, laplace 1, pole 2, delay 1, table 2, ddt 0, a B reading `i()` 0); blocker 1: `i(name)` in a tape has no meaning in `Design` (`core.expr` `i`: "a is the instance", no numbering), plan risk 3; blocker 2: cccs/ccvs `probe=` (also risk 3). README decision 2 lets the first section that needs a contract column add it. A `bsource` stays `unread` here (E5's gate), never dropped |
| 3 | E6 writes `port`, `z0`, `hblin_*` (`Plan.sources.bindings`); the lead first put them in E6a | the old pass gives a port source its `z0` as a resistor (pos, `<name>#res`) and the source (`#res`, n-) (net_card.zig:107-120), numbering pos, n-, then `#res` (`deviceNodes` first). `device.build` numbers a node where a pin first meets it, batch by batch in letter order (P4 2.1): the source's pins give `#res` its row before pos, which only the resistor (bucket `r`, after `v`) meets. The bound dumps would differ by a permutation of rows: against D5 | **moved to E6b** (lead, 2026-11-28): `port`, `z0`, `hblin_h`, `hblin_s` stay `unread` in E6a (refused, never dropped; root_test's `port=1` case) |
| 4 | (not said) | the old pass reads no `distof*` of an I card (its I table has none: net_card.zig:159-176; `bindings` holds `v_distof1/2` only) | a current source's `distof*` stays `unread`; no destination |
| 5 | waves "as number writes with the `.tran` step and stop defaults" | the defaults need the `.tran` statement, which E9 reads; E5 read no `.tran` | E6a reads a plain `.tran` (no `start= maxstep= uic sweep=`): its step and stop, and one query with the deck's tolerances and method and the ceiling min(step, stop/50) (`tranJob`, `applyDeckOptions`). An `.option` giving `xmu delmax tran_ceiling runlvl accurate fast` becomes `unread` (a transient reads them; no stage does yet) |
| 6 | "`ac` is the device's `acmag`" (E3 section 9) | the old pass never writes `acmag` for the positional `AC mag phase` (its AC goes to the plan's AC rows: net_cards.zig `sourceAc`); the models do not read `acmag` | `ac`, `acphase`, `distof*` are plan values, not device writes: a write would differ from the legacy twin's bound fields (D5) |
| 7 | E5: "a source with no `wave=` parks `pulse_td`"; `dc` a `typed` row | the old pass parks every wave but a pulse and, with no `dc`, writes the wave's value at t = 0 (net_waves.zig `dcFromWaveform`) | kept for no wave (E5's two writes); a source with a wave takes the layout of 2.1; `dc` 0 when not given (2.6, case 1) |
| 8 | pwl points as `ListWrite` | `pwl_times`, `pwl_values` are two arrays (models/vsource.va:100-101), and a pwl past 64 points continues in more sources (net_waves.zig `pwlTail`; corpus `tran/pwl_long.sp` passes today) | two list writes per source; the tail kept (lead's decision 3): its sources follow the source in its batch |

## 2. The rules

### 2.1 A source with a wave (`sources.zig`; the old pass: net_sources.zig `bindSource`)

Writes, in order: `dc` (its value, or 0 when not given), `waveform` (pulse 1, sin 2, exp 3, pwl 4, sffm 5, am 6:
vsource.va header), the wave's fields in the call's argument order (an argument with no device field is
`unknown_parameter` when given), then `pulse_td` = 1e30 for every wave but a pulse.

| Wave | Fields (a field left out takes the value after `:`) |
|---|---|
| `pulse(v1, v2, td=, tr=, tf=, pw=, per=, phase=)` | `pulse_v1 pulse_v2 pulse_td:0 pulse_tr:0 pulse_tf:0 pulse_pw:0 pulse_per:0 pulse_phase:0` |
| `sin(vo, va, freq=, td=, theta=, phase=)` | `sin_vo sin_va sin_freq:0 sin_td:0 sin_theta:0 sin_phase:0` |
| `exp(v1, v2, td1=, tau1=, td2=, tau2=)` | `exp_v1 exp_v2 exp_td1:0 exp_tau1:0 exp_td2:0 exp_tau2:0` (the old pass zeroed the model's 1e-9) |
| `pwl(points=, r=, td=)` | `pwl_len` = min(points, 64), `pwl_td:0`, `pwl_repeat:-1` |
| `sffm(vo, va, fm=, mdi=, fc=, td=, phasem=, phasec=)` on a vsource | `sffm_vo sffm_va sffm_fm:0 sffm_mdi:90 sffm_fc:0 sffm_td:0 sffm_phasem:0 sffm_phasec:0` |
| the same on an isource (isource.va:108-121) | `sffm_vo sffm_va sffm_fm:0 sffm_mdi:90 sffm_fc:0`; `td` no field (refused); `phasem` → `sffm_td:0`; `phasec` → `sffm_phasem:0` |
| `am(va, vo, fm=, fc=, td=, phasec=, phasem=, off=)` | `am_va am_vo am_mf:0 am_fc:0 am_td:0 am_phasec:0 am_phases:0 am_off:0` |

Then per expanded instance (`sources.finish`, after its values are evaluated), with the first `.tran`'s step and stop
(1e-9 and 1e30 without one, net_builder.zig `tran_step`, `tran_stop`), the guide's defaults, "left out or 0" meaning
the statement does not give it (`Shape.given`) or it evaluates to 0: a pulse's `tr`, `tf` so are the step, `pw`, `per`
the stop; a sin's `freq` 1/stop; an exp's `td1`, `tau1`, `tau2` the step and `td2` `td1` + step; an sffm's `fm` left out
5/stop, `fc` left out or 0 500/stop. `dc` is untouched: 0 when not given. A pulse's `tr tf pw per` or an sffm's `fm`
below 0 is `out_of_range` at the statement, once, `arg` the argument's name (2.6 cases 2, 3).

A source with no wave writes what E5 wrote: `dc` when given, then `pulse_td` = 1e30.

A source's `rest` takes `m` on an `isource` only (its multiplier, E3's rule); any other key, and any on a `vsource`,
is `unknown_parameter` (the old pass: net_waves.zig `refuseUnknownKey`; language.md "Sources" lists the keys).

### 2.7 The guide's sin cell (step 1, lead's decision 3)

docs/using/language.md "Waveforms", sin: "`vo` until `td`, then" becomes "until `td` its value there, `vo` +
`va`·sin(`phase`) (so it is continuous), then"; the rest of the cell is kept. The waves text gains one sentence
(2.6 cases 2, 3): "A wave's time or frequency is never negative; given as 0, it takes its default." `$Q test file src/frontend/esp/tests.zig`
(reads the page): `All 99 tests passed.`; `$Q test file src/frontend/lang.zig` (reads lang_page.md): `All 263 tests
passed.`, unchanged.

### 2.6 Where the old pass contradicts the guide (the guide wins: README decision 9)

| # | Case | Old pass | Guide, and E6a | Hand test (sources_test) | Translator |
|---|---|---|---|---|---|
| 1 | a source with a wave and no `dc` | `dc` = the wave's t = 0 value (`dcFromWaveform`) | "`dc`: the operating-point value; 0 when not given": 0. A transient's own operating point evaluates the wave at t = 0 either way (vsource.va:220-226); only `.op .dc .ac` biases differ | "each wave ...": V2, V3 dc 0 | 15 |
| 2 | a pulse's `tr tf pw per` below 0 | the step or the stop (`<= 0`) | refused: `out_of_range` (6001) at the statement, `arg` the argument's name (guide: "A wave's time or frequency is never negative; given as 0, it takes its default"). Kept, vsource.va:52 `P_PW = max(pw,0) + max(-pw,0)·1e30` would read a negative `pw` as a pulse that never falls: a wrong wave with no message | `tr=-1`, `per=-1`: one row each, `arg` "tr", "per" | 16 |
| 3 | an sffm `fm` below 0, -1 included | 5/stop for -1 (its "left out") | refused: `out_of_range`, `arg` "fm" (vsource.va:314 divides `fc` by `fm`) | `fm=-1`: one row, `arg` "fm" | 16 |
| 4 | an isource sffm's `td phasem phasec` | positional into `sffm_td sffm_phasem sffm_phasec`, read by isource.va as the modulation phase, the carrier phase, nothing; no delay | `phasem` → `sffm_td`, `phasec` → `sffm_phasem`; `td=` refused, `unknown_parameter` (5003): isource.va has no sffm delay, a gap until the model has one | I1 phasem=90 phasec=30; the refusal test | 17 |

elab_agree uses the legacy differential only where the two agree: its legacy decks spell `DC 0` on every card with a
wave whose t = 0 value is not 0 (and on VS of the `sources` twin), and none uses cases 2 or 3; its `waves` deck's I1
uses case 4's phases, where both paths write the same fields (`phasem` → `sffm_td`, `phasec` → `sffm_phasem`), and gives
no `td`. The guide's sin cell disagreed with the model; 2.7 changes the guide.

### 2.2 Plan values (keys `sources.aux_base + k`, kept per instance in `Expanded.aux`)

`0 ac`, `1 acphase`, `2, 3` distof1 (magnitude, phase; a single value has phase 0), `4, 5` distof2, then a pwl's points:
`6 + 2i` time, `7 + 2i` value. One not given is NaN. A NaN that is given is `not_a_number` (E4's rule).

### 2.3 A pwl (expansion, `Expander.lists`)

Two list writes per source, `pwl_times` then `pwl_values`, its first 64 points. A pwl of n > 64 points makes
S = ceil((n-1)/63) - 1 more instances right after it in its batch, under its name: segment g starts on point 63g and
holds min(64, n - 63g) points, each value less the value of its first point, and writes `waveform` 4, `pwl_len`, the
source's `pwl_td` and, a current source's, its multiplier. A voltage source's segments are in series: the source
(p, j1), segment g (jg, jg+1), the last (jS, n-), each joint a new node named "" owned as the source; a current
source's are in parallel on its own pins (net_waves.zig `pwlTail`, net_card.zig:120-134). An `r=` that is no time of
the table, or not before its last, or with a tail, is `out_of_range` at the statement, once (net_sources.zig:158-170,
net_waves.zig:202-205).

### 2.4 Published (publish.zig; the old pass net_card.zig:100-178)

Per source instance with plan values (a tail's sources have none: cards alone): its AC row from `ac` at `acphase`
(unit (cos, sin) of phase·π/180; with no `ac`: 0, unit 1), a current source's times its multiplier; a voltage
source's `v_distof1/2` its tones ({0, 0} when not given) and its `v_neg` its chain's end. `ac_drive` (2n): each AC row's
phasor subtracted at its + row and added at its - row, ground skipped (net_publish.zig `acExcitation`).
`output_node` is the last design node with a name.

### 2.5 `.tran` (template.zig, root.zig)

Each `.tran` statement's step and stop are evaluated in the global scope (a refusal is its row; a time of 0 or less
`out_of_range`) into `Templates.tran`. Each plain `.tran` is one query `Tran{ .tol = deck tol, .t_stop = stop,
.dt_init = step, .method = deck method when given }` with `dt_max = requestedCeiling(.deck)`, in statement order with
the `.op` queries.

## 3. Data shapes

Six questions. **What:** per source statement a fixed run of keys (`Shape` says which); per expanded source instance
its writes, its plan values, its list rows and its tail's instances. **How much:** a source's prefix is at most 11
writes; plan values 6 + 2·points per instance; tail instances S per instance; each counted from the templates in `size`
with E4's saturating `rows_max` check (a fourth total: plan values + tail instances). **Written:** once: keys by
`template.compile`, writes and plan values by `values`, `finish` in place on an instance's prefix, lists and the tail's
writes by `lists`. **Read:** by `device.build` (writes, lists), by `publish` (plan values). **Together:** one
instance's writes, plan values and list rows. **Lifetime:** the arena's.

| Table | Row | Columns, widths |
|---|---|---|
| `Templates.tran` | one `.tran` statement | `[2]f64` step, stop |
| `Expander.shapes` | an instance statement | `?sources.Shape` (wave `?u3`, `current`, `repeat` bool, `given` u8 a bit per wave argument, `points` u32) |
| `Cols.aux`, `Cols.aux_first` | a batch's instance | `f64` plan values (NaN = not given); `u32` start (n + 1 entries) |
| `Expanded.aux`, `aux_first`; `Elaborated.aux`, `aux_first` | per design batch | the columns above |
| `Design.list_writes`, `list_values` | a list | E6a writes instance rows only, by batch then instance |

Capacities: plan values and tail instances under `rows_max` each (`design_too_large`); a source's `aux_base + k` key
below `template.multiplier`; a pwl's points under 2^31 (asserted in `auxWidth`); the binder refuses a list past its
array (`out_of_range`, P4 2.2).

## 4. Public surface (verbatim in the staged files, with every doc comment)

```zig
// elab/sources.zig (step 1)
pub const aux_base: u32 = 1 << 16;
pub const aux_fixed: u32 = 6;
pub const pwl_cap: u32 = 64;
pub const tran_default: [2]f64 = .{ 1e-9, 1e30 };
pub const Wave = std.meta.Tag(calls.Wave);
pub const Field = struct { []const u8, f64 };
pub const Shape = struct { wave: ?Wave, current: bool, given: u8 = 0, points: u32 = 0, repeat: bool = false, pub fn prefix, auxWidth, segWrites };
pub fn fieldsOf(comptime w: Wave, comptime current: bool) []const Field
pub fn shapeOf(deck: *const Deck, stmt: u32) ?Shape
pub fn reads(comptime p: Primitive, comptime key: []const u8) bool
pub fn finish(s: Shape, tran: [2]f64, v: []f64) void
pub fn segments(points: u32) u32
pub fn segment(g: u32, points: u32) [2]u32
pub fn repeats(pts: []const f64, r: f64, segs: u32) bool
// elab/template.zig: Templates gains
tran: std.ArrayList([2]f64) = .empty,
// elab/expand.zig: Expanded gains
aux: []const []const f64 = &.{}, aux_first: []const []const u32 = &.{},
// elab/root.zig: Elaborated gains the same two fields
// elab/testing.zig
pub const sources = ...; // `fakes` with models/vsource.va's 45 parameters + mfactor on rows 4 and 5
```

| Function | Assertions (two or more) | Loop bound |
|---|---|---|
| `Compiler.source`, `fixed`, `aux` (template.zig) | a source; a device row; a key; a slot below `multiplier` | the wave's fields; `rest`; two tones; the points |
| `Shape.prefix`, `auxWidth`, `segWrites` | 3 to 8 fields; points range; a pwl past 64 | none |
| `shapeOf` | a statement; points only with a pwl | none |
| `finish`, `unset`, `written` | prefix length; points only with a pwl; no pwl; 3 to 8 fields | `written`: the fields |
| `segments`, `segment` | cap ≥ 2; no overflow; g within; start within | none |
| `repeats` | whole pairs, ≥ 1 | the points |
| `Expander.unnamed` | capacity; not ground | none |
| `Expander.lists` | no rows yet | batches × instances × segments × points |
| `publish` (`acOf`, `tone`) | width; `acphase` only with `ac` | as E5 |
| `device.build` (list rows) | instance rows only; sorted; every row of a batch consumed | list rows |

## 5. SIMD

**Lane axis:** the expanded instances of one template, E4's: every source setting (a wave's field, `dc`, a plan value, a
pwl point) is a `template.Key` evaluated by `Expander.eval` over all instances of its template in one
`core.expr_lanes.evalRows(W, ...)`. No new kernel. `finish` is a handful of selects on one instance's prefix after
evaluation, once per instance at elaboration: scalar, by design (no loop worth a lane; its cost is not measurable
against the evaluation). **Scalar oracle:** `expand(1, ...)`; the differential test "a source's values may read a
subcircuit's parameter: each instance takes its own, at every lane width" runs `expand.width` and 32 over 2W + 3
instances, writes, parameters and plan values bit for bit.

## 6. Tests and their oracles

`sources_test.zig` (step 1, 6 tests):

| Test | Oracle |
|---|---|
| "each wave writes its fields in the model's order, one left out its default, the .tran step and stop where the guide says" | language.md "Sources", "Waveforms", vsource.va, isource.va by hand, step 0.25 and stop 0.5 (every default exact); cases 1-4 of 2.6 by the guide; the query by hand |
| "with no .tran the defaults read step 1e-9 and stop 1e30, as the old pass" | net_builder.zig defaults; 1/1e30 rounds to 9.999999999999999e-31 |
| "ac, acphase and the distortion tones are no device write: they are each instance's plan values" | language.md "Sources" by hand |
| "a pwl is its two lists and its length; past 64 points its tail is sources of 63-point steps, in series or in parallel" | `pwlTail` by hand: 151 points, segments 63..126 and 126..150 |
| "a source's key the guide does not list, a current sffm's td, an r= off the table or with a tail, and a .tran time of 0 are refused" | language.md "Sources", isource.va:108-112, `refuseUnknownKey`, net_sources.zig:158-170, `tranJob` |
| "a source's values may read a subcircuit's parameter: each instance takes its own, at every lane width" | by hand (instances 1, 2) and `W == 1`, bitwise |

`publish_test.zig` (step 1, +1): "sources' AC rows and the drive they add up to, a voltage source's tones, and a pwl's
tail, bound" (the old pass by hand on hand-bound rows; cos of the double nearest π/2 = 6.123233995736766e-17).
Changed E5 tests (each change a fact of this spec): `root_test` "the first statement no stage reads yet ..." (a plain
`.tran`, `ac`, `distof1` read; `.tran ... uic`, `.option xmu`, `port=`, an isource's `distof1` not; the twins' first
unread is now `.ac freq`, `.tf out`); `expand_test` rc_lowpass (its V1's pulse layout over `testing.sources`);
`template_test` opamp (VIN's `ac=1` is the key 65536).

`elab_agree.zig` (step 2, root `frontend-Jobs`, +3): the legacy path, every field: "the docs twin sources prepares as
its legacy twin ..." (docs/examples/sources.sp and tests/lang/examples/sources.esp byte for byte but VS's `DC 0`, case 1 of 2.6); "every wave and its
.tran defaults, an AC drive with tones and a pwl's r and td prepare as their legacy twin"; "a pwl
past 64 points prepares as its legacy twin ..." (corpus `tran/pwl_long.sp` re-spelled). The NotElaborated example
becomes `.tran ... uic`.

`lang_deck.zig` (step 2, root `tests-espice`, +2): "the docs twin sources runs through the elaborator as its legacy
twin: a transient of four waves" (`expectTwins`, every point by `==`; the legacy file as it is: a transient starts
from the wave, so case 1 does not reach it; 2 queries, the transient and its operating point: `Problem.query_count`
counts prerequisites, Problem.zig:557, a rule in code older than this work); "a sin before its td holds its value
there, vo + va sin(phase), from the operating point on" (2.7, by hand; relative tolerance 1e-12, the solve's round-off
on a node a voltage source drives).

**Shared fields, so the circular parts are visible.** Both paths' circuits are compared by `expectSameCircuit` (every
field the bound golden prints, per instance every scalar field of the table, Model rows, given bits); the decks by
`expectSame(core.Deck)`. Both paths share and therefore do not test: the source models (vsource.va, isource.va), the
number parser's algorithm (`mantissa * pow10(e)`, both readers), the binder's field casts, the analysis. The
`expectTwins` run shares the analysis and the output. The wave defaults and the value at t = 0 are compared to the old
pass's code (a differential) and to the hand values of sources_test (independent). The old pass is no oracle for
the cases of 2.6. The run of the twin `sources` uses the legacy file as it is: a transient starts from the wave, so
case 1 does not reach it.

## 7. Steps

### Step 0: gates

`git status --short` empty; `git log --oneline -1`: `d02133e handoff: the owner's ruling, the guide over legacy
quirks, ...`; `$Q test file src/frontend/elab_tests.zig`: `All 63 tests passed.`; `loc src/frontend/elab`: production
1355, test 2019; `loc src/device/build.zig`: 144.

### Step 1: sources and waves in the elaborator, lists in `device.build`

1. `cp $SPEC/E6a/step1/src/frontend/elab/{sources_test,root_test,expand_test,template_test,publish_test,testing}.zig
   src/frontend/elab/`; `cp $SPEC/E6a/step1/src/frontend/elab_tests.zig src/frontend/`; `cp
   $SPEC/E6a/step1/docs/using/language.md docs/using/` (2.7; then `$Q test file src/frontend/esp/tests.zig`: `All 99
   tests passed.`, `$Q test file src/frontend/lang.zig`: `All 263 tests passed.`).
2. RED: the command does not compile: `src/frontend/elab/sources.zig:1:1: error: unable to load "sources.zig":
   FileNotFound`, `src/frontend/elab/sources_test.zig:24:25: note: file imported here`.
3. `cp $SPEC/E6a/step1/src/frontend/elab/{sources,template,expand,root,publish}.zig src/frontend/elab/`;
   `cp $SPEC/E6a/step1/src/device/build.zig src/device/`. GREEN: `All 70 tests passed.` Then `$Q check
   device`, `$Q check frontend-Jobs`, `$Q check tests-espice`, `$Q check main`: `Q_EXIT=0` each (printed).
4. Probes (copy each file before its edit; restore from the copy; at the end `git diff --stat` shows only the step's
   files). Each was run once by the author; the "Printed" column is the command's totals line. "panic" is an
   assertion or `unreachable` the bug reaches before a check: a bug that hits an assertion.

   | # | File | Edit | Fails |
   |---|---|---|---|
   | 1 | sources.zig | the pulse's `if (unset(s, 3, f[3])) f[3] = step;` (the line before `if (unset(s, 4, f[4])) f[4] = step;`) → `if (s.given & (1 << 3) == 0) f[3] = step;` | "each wave ...", "... every lane width": `68 passed; 0 skipped; 2 failed.` |
   | 2 | sources.zig | `if (f[k] < 0) return name;` → `if (f[k] < -1) return name;` | "a source's key ... refused" (`tr=-1`): 69 passed; 0 skipped; 1 failed. |
   | 3 | sources.zig | `if (unset(s, 4, f[4])) f[4] = f[2] + step;` → `if (unset(s, 4, f[4])) f[4] = step;` | "each wave ...": 69 passed; 0 skipped; 1 failed. |
   | 4 | sources.zig | `if (s.given & (1 << 2) == 0) f[2] = 5.0 / stop;` → `if (true) f[2] = 5.0 / stop;` | "each wave ..." (V9, I1): 69 passed; 0 skipped; 1 failed. |
   | 5 | sources.zig | `.{ "sffm_td", 0 }, .{ "sffm_phasem", 0 } };` → `.{ "sffm_phasem", 0 }, .{ "sffm_td", 0 } };` | "each wave ..." (I1): 69 passed; 0 skipped; 1 failed. |
   | 6 | sources.zig | `return segs == 0 and on and r < pts[pts.len - 2];` → `return segs == segs and on and r < pts[pts.len - 2];` | "a source's key ... refused": 69 passed; 0 skipped; 1 failed. |
   | 7 | sources.zig | `return (points - 1 + pwl_cap - 2) / (pwl_cap - 1) - 1;` → `return (points - 1 + pwl_cap - 2) / pwl_cap - 1;` | publish's: panic (reached unreachable code) in it, the first test the run meets that sees it; the run stops there |
   | 8 | template.zig | `if (w != .pulse) try c.fixed(devices, dev, stmt, "pulse_td", 0, 1e30);` → `if (false) try c.fixed(devices, dev, stmt, "pulse_td", 0, 1e30);` | "each wave ...": panic in "each wave ..." and "with no .tran ..." |
   | 9 | template.zig | `if (p == .isource and std.mem.eql(u8, text, "m"))` → `if (std.mem.eql(u8, text, "m"))` | "a source's key ... refused": 69 passed; 0 skipped; 1 failed. |
   | 10 | template.zig | `if (!(both[0] > 0 and both[1] > 0)) try c.report(.out_of_range, s, 0);` → `if (false) try c.report(.out_of_range, s, 0);` | "a source's key ... refused": 69 passed; 0 skipped; 1 failed. |
   | 20 | template.zig | `else if (bits != 0) try c.report(.unknown_parameter, stmt, 0);` → `else if (false) try c.report(.unknown_parameter, stmt, 0);` | "a source's key ... refused" (a current sffm's td): 69 passed; 0 skipped; 1 failed. |
   | 11 | expand.zig | `c.pins[(r - 1) * pins + 1] = joint;` → `c.pins[(r - 1) * pins] = joint;` | "a pwl is ...": 68 passed; 0 skipped; 2 failed. ("a pwl is ...", publish's) |
   | 12 | expand.zig | `if (g == 0) pts[2 * i + 1] else pts[2 * i + 1] - pts[2 * start + 1]` → `pts[2 * i + 1]` | "a pwl is ...": 69 passed; 0 skipped; 1 failed. |
   | 13 | expand.zig | `for (made, out) \|k, o\| col.aux[col.aux_first[k] + v.key - sources.aux_base] = o;` → `... = 0 * o;` | "ac, acphase ...", "... every lane width", publish's: 66 passed; 0 skipped; 4 failed. ("ac, acphase ...", "a pwl is ...", "... every lane width", publish's) |
   | 14 | root.zig | `break :blk t.start == null and t.maxstep == null and !t.uic and t.sweep == null;` → `break :blk t.uic or !t.uic;` | root_test's unread test: 69 passed; 0 skipped; 1 failed. |
   | 15 | root.zig | `q.dt_max = q.requestedCeiling(.deck);` → `q.dt_max = q.dt_init;` | "each wave ...": 69 passed; 0 skipped; 1 failed. |
   | 16 | publish.zig | `const rad = phase * (std.math.pi / 180.0);` → `const rad = phase;` | publish's: 69 passed; 0 skipped; 1 failed. |
   | 17 | publish.zig | `drive[a.neg] += a.re;` → `drive[a.neg] -= a.re;` | publish's: 69 passed; 0 skipped; 1 failed. |
   | 18 | publish.zig | `if (src and plan.len == 0) continue;` → `if (false) continue;` | publish's: panic in publish's test |
   | 19 | publish.zig | `while (last > 0 and deck.names.str(d.node_names[last]).len == 0) last -= 1;` → `while (false) last -= 1;` | publish's: 69 passed; 0 skipped; 1 failed. |
   | 21 | publish.zig | `d.deviceCount() - tails` → `d.deviceCount()` | publish's: `69 passed; 0 skipped; 1 failed.` (`expected 4, found 5`; section 15) |
   | 22 | sources.zig | `pub const tran_default: [2]f64 = .{ 1e-9, 1e30 };` → `.{ 1e-9, 1e29 };` | "with no .tran ...": 69 passed; 0 skipped; 1 failed. |
   | 23 | template.zig | `"dc", bitsIn(s.dc) orelse 0, 0);` → `"dc", bitsIn(s.dc) orelse 0, 1);` | case 1: "each wave ...", "with no .tran ...", "a pwl is ...", "... every lane width": 66 passed; 0 skipped; 4 failed. |
   | 24 | sources.zig | `.sffm => if (f[2] < 0) return "fm",` → `.sffm => if (f[2] < -1) return "fm",` | "a source's key ... refused" (`fm=-1`): 69 passed; 0 skipped; 1 failed. |
   | 25 | expand.zig | `@backingInt(try x.deck.names.intern(x.arena, arg))` → `@backingInt(try x.deck.names.intern(x.arena, if (arg.len > 0) "tr" else arg))` | "a source's key ... refused" (the `arg` of `per=-1`): panic (null unwrapped: no name "per") |
   | 26 | template.zig | `@floatFromInt(@backingInt(std.meta.activeTag(w)) + 1)` → `... + 2)` | expand_test's rc_lowpass dump (`3:1`) and four of sources_test: 65 passed; 0 skipped; 5 failed. |
   | 27 | template.zig | `.{ .key = sources.aux_base + slot, .number = v.number, .tape = v.tape }` → `.{ .key = sources.aux_base + slot + 1, ...` | template_test's opamp dump (`65536:1`), then publish's: panic (the run stops) |
   | 28 | sources.zig | `.{ "sin_theta", 0 }, .{ "sin_phase", 0 } },` → `.{ "sin_phase", 0 }, .{ "sin_theta", 0 } },` | "each wave ...", "with no .tran ...": 68 passed; 0 skipped; 2 failed (and lang_deck's sin test, step 2) |

5. `$Q fmt`, `$Q style` on the thirteen Zig files: `Q_EXIT=0` (the staged `testing.zig` is the `$Q fix` layout). `loc
   src/frontend/elab`: production 1355 → 1762, test 2019 → 2323; `src/device/build.zig` 144 → 158.
6. Commit (the fourteen files: eleven under `src/frontend/elab/`, `src/frontend/elab_tests.zig`,
   `src/device/build.zig`, `docs/using/language.md`):

   ```text
   elab: sources: every wave with its .tran defaults, a pwl's lists and tail, the AC rows and a plain .tran

   sources.zig: a source statement's layout (dc, waveform, the wave's fields in the old
   reader's argument order, pulse_td parked for every wave but a pulse) and its plan values
   (ac, acphase, a voltage source's tones, a pwl's points) as keys past every device
   ordinal; finish applies the guide's .tran defaults (a value left out or 0) to each
   expanded instance. Where the old pass contradicts the guide, the guide wins (owner):
   dc is 0 when not given, a negative pulse time or sffm fm is out_of_range (the model's
   sentinels would make it a wrong wave), a current sffm's phasem and phasec take
   isource.va's slots and its td is refused (the model has no delay). template.zig compiles the
   layout (a source's other keys refused but an isource's m) and each .tran's step and stop.
   expand.zig keeps each instance's plan values, writes a pwl's two list rows and its tail's
   sources (63-point segments, in series through unnamed joints for a voltage source, in
   parallel for a current one). root.zig reads a plain .tran (one query, the ceiling
   min(step, stop/50)) and a source's wave, ac, acphase, distof; port, z0, hblin, an
   isource's distof and a transient's unread options stay unread. publish.zig: the AC rows
   from ac at acphase, the drive they add up to, the tones, a tail's sources as cards alone,
   the output node the last named one. device.build hands an instance its list writes.
   Oracles: language.md "Sources", "Waveforms", models/vsource.va and isource.va by hand;
   the old pass's rules where the guide is silent, by hand (pwlTail, sourceAc,
   acExcitation); the W == 1 instantiation, bitwise. Red: sources.zig missing; twenty-eight
   probes. The guide's sin cell: until td the wave's value there, vo + va sin(phase), as
   vsource.va holds it (lead). Green: $Q test file src/frontend/elab_tests.zig, All 70 tests passed; q check
   device, frontend-Jobs, tests-espice, main. loc: src/frontend/elab 1355 -> 1762, device/build.zig 144 -> 158.
   ```

### Step 2: the legacy path and the run as oracles

1. `cp $SPEC/E6a/step2/src/frontend/tests/elab_agree.zig src/frontend/tests/`; `cp
   $SPEC/E6a/step2/src/tests/lang_deck.zig src/tests/`.
2. No RED by compile (test files only). The RED is by behaviour, the probes of 4.
3. `$Q check frontend-Jobs`, `$Q check tests-espice`: `Q_EXIT=0`. `$Q fmt`, `$Q style` on the two files.
4. Commit, then GREEN: `$Q utest frontend-Jobs`: `run test 131 pass (131 total)`; `$Q utest tests-espice`: `run test
   260 pass, 6 skip (266 total)`; `$Q utest device`: `run test 45 pass (45 total)` (no device test reads a list; this
   run proves step 1's build.zig changes nothing else). `loc`: `elab_agree.zig` test 150 → 222, `lang_deck.zig` test
   130 → 152.
5. Probes, one combined run per heavy root (author's, phase 2), restored after:

   | Root | Edits | Fails |
   |---|---|---|
   | frontend-Jobs | device/build.zig `.lists = lists,` → `.lists = &.{},`; publish.zig `.distof = .{ tone(plan[2..4]), tone(plan[4..6]) }` → `.distof = .{ tone(plan[4..6]), tone(plan[2..4]) }` | the three new `elab_agree` tests: `run test 128 pass, 3 fail (131 total)` |
   | tests-espice | expand.zig `for (start..start + len) \|i\| try x.list_values.append(x.arena, pts[2 * i]);` → `... pts[2 * i] * 2);`; models/vsource.va ``out = sin_vo + sin_va * sin(sin_phase * `M_PI / 180.0);`` → `out = sin_vo;` | "the docs twin sources runs ..." and "a sin before its td ...": `run test 258 pass, 6 skip, 2 fail (266 total)` |

6. Commit:

   ```text
   tests: the language path's sources against the legacy path, field by field and point by point

   elab_agree.zig: the docs twin sources (both texts byte for byte), a deck of every wave
   with what it leaves to the .tran defaults, an AC drive with a phase and both tones, a
   pwl's r and td, a current sffm with m and both phases (a legacy card with a wave and a
   t = 0 value not 0 spells DC 0, the language's dc when not given); and the corpus deck
   tran/pwl_long.sp re-spelled (151 points, the tail in series and in parallel): each
   prepares as its legacy twin in every circuit and deck field. lang_deck.zig: the twin
   sources runs as docs/examples/sources.sp, every point by ==; a sin before its td holds
   vo + va sin(phase) (the corrected guide). The NotElaborated examples take .tran ... uic,
   which no stage reads yet.
   Oracle: the legacy path (differential) and its run. Probes: build.zig without lists and
   swapped tones fail the three; doubled pwl times fail the run.
   Green: q utest frontend-Jobs 131 pass (131 total); q utest tests-espice 260 pass, 6 skip
   (266 total); q utest device 45 pass (45 total).
   ```

## 8. What E6a must NOT do

- `bsource`, `laplace`, `pole`, `table`, `delay`: **E6b**. `port`, `z0`, `hblin_*`, an isource's `distof*`: correction
  3, 4. Every other analysis and option of a transient: **E9**, **E8**. `.model`: **E7**. `.meas`: **E10**. Live values:
  **E11**. No contract column, no diagnostic code, no change to `espice`'s default.

## 9. Integration, not for the implementer

- Hash oracle (E5 section 9's route): add `docs/examples/sources.sp` / `tests/lang/examples/sources.esp` to the
  `golden.sh pairs` lists; `IDENTICAL` three times **[measure if the executable can be built]**.
- **Facts only a run settles:** that `Descriptor.resolve("pwl_times")` names the array's first element (descriptor.zig
  `spanOf`'s doc says so); that a list write gives the bytes the old pass's field writes give (elab_agree); that the
  old pass counts a tail's sources as cards under the source's name (elab_agree pwl_long); that Zig's `@cos`/`@sin`
  give the correctly rounded values the hand oracles use; that `intern("")` is a valid name.
- A refusal of a list write reports `Refusal.write` = first + the list's index (binder `Fail.index` does not say it was a
  list); `prepareLanguage` does not read `write`, so no row is wrong; noted for whoever reads it next.

## For the translator (SPRack)

12. ngspice's eighth PULSE argument is a pulse count (NP: net_sources.zig `pulseTrain`), which the language has not: a
    count that ends the train before the stop becomes an explicit `pwl`; else drop it. The language's `phase=` has no
    ngspice argument.
13. ngspice's `AM(VO VMO VMA FM FC TD PHASEM PHASEC)` becomes `am(va=VMA, vo=VMO/VMA, fm=FM, fc=FC, td=TD,
    phasec=PHASEC - 360·FC·TD, phasem=PHASEM - 360·FM·TD, off=VO)` (net_sources.zig `amArgs`); FM and FC left out are
    5/stop and 500/stop there, 0 in the language: write them.
14. A V card's `portnum`/`z0`/`hblin_*` are not read yet (correction 3).
15. A V or I card with a waveform and no DC value: ngspice biases `.op`, `.dc`, `.ac` at the waveform's t = 0 value
    (net_waves.zig `dcFromWaveform`); the language's `dc` is 0 when not given: write `dc=<that value>`.
16. The old pass replaced a PULSE TR, TF, PW or PER of 0 or less by the step or the stop, and took an SFFM FM of -1 for
    left out (5/stop); the language refuses a negative one: write the argument as omitted (or 0) for the default.
17. isource SFFM td: legacy phase quirk → rewrite for ESPice's delay meaning. ngspice's 6th and 7th arguments of an I
    card's SFFM are the modulation and carrier phases (isrcload.c reads them one slot early) and its TD is never
    applied: write them as `phasem=` and `phasec=`; a delay has no equivalent yet (E6a refuses `td=` there).

## 10. Decisions taken here

0. README decision 9 applied (2.6): four cases, each with its hand test and translator line; `unknown_parameter`
   (5003) for a current sffm's `td=`.
1. Plan values ride the key run (`aux_base + k`), not a new table in `template.zig`: one evaluation path.
2. A source's `rest` takes only an isource's `m` (the old pass refused the rest).
3. `out_of_range` (6001) for an `r=` off its table and a `.tran` time ≤ 0: no new code.
4. A pwl tail's joints are design nodes named "" (the old pass's unlabelled rows); `output_node` skips them.
5. `.option xmu delmax tran_ceiling runlvl accurate fast` unread (a plain `.tran` would ignore them).

## 11. Owner and lead questions (recorded, not decided)

- **Decided (lead): `port`/`z0`/`hblin_*` go to E6b** (section 12).
- **Settled by README decision 9: an isource's `sffm(... td=)`** (2.6, case 4). Gap left: isource.va applies no sffm
  delay; `td=` there is refused until the model gains one (a device change, not E6a's).
- **Decided (lead, under the owner's delegation): a sin before its `td`.** The guide's sentence was the defect ("`vo`
  until `td`" makes the wave jump at `td` when `phase` is not 0); the model's value there, `vo + va·sin(phase)`
  (vsource.va:240-246), is kept. Step 1 corrects the guide's cell; lang_deck's "a sin before its td holds its value
  there ..." is its hand oracle (1.5 for vo 0.5, va 1, phase 90 deg, at every point before td = 1 ms, the operating
  point included). No translator line: ngspice and ESPice agree.
- **A voltage pwl tail whose n- is not ground (lead: support it if it is the same path).** It is: the chain ends at the
  statement's own n- whatever it is; sources_test's 151-point `V1 (a b)` proves the design by hand (pins (a j1)
  (j1 j2) (j2 b)). Not compared with the legacy path: `device.build` numbers n- where the last segment meets it, the
  old pass before the joints, so the bound rows are a permutation of the legacy's (no corpus deck has one).

- **Recorded (review, 2026-11-28).** (a) The guide is silent on `r=` having to be one of the table's times and before
  its last, and on `r=` with more than 64 points: E6a refuses both as the old pass did (`out_of_range`, a refusal, not
  a wrong number); guide sentences owed. (b) 2.7 changes the guide to match the model (lead's decision under the
  owner's delegation). (c) A deck that read through E5 with `.option xmu`, `delmax`, `tran_ceiling`, `runlvl`,
  `accurate` or `fast` now comes back NotElaborated on the language path (unread): the intended refusal until a
  stage reads them.

## 12. E6b inherits

The breakdown D and E of correction 1; `port`, `z0`, `hblin_h`, `hblin_s` (correction 3: the port's z0 resistor and its
internal node `<name>#res` permute the bound rows against the legacy path, so elab_agree cannot compare them as they
stand; E6b's differential must compare modulo a node permutation; 39 corpus decks give `portnum`, 4 `hblin_`); the
corpus counts; blocker 1 (`i(name)` in a tape: `core.expr` `i` has no
numbering in `Design`; risk 3) and blocker 2 (cccs/ccvs `probe=`; risk 3); per-instance device choice for `bsource`
(`bsource`, `bsource_i`, `bsource_d`, `bsource_di`, `vcvs_/vccs_` × `laplace pole delay`: select.zig:50-53, 111-117),
which breaks E3's one device per primitive; node reads compiled inside `Compiler.instance` (E3 section 9);
`device.build` asserts `tapes` empty; the `controlled` twin.

## 13. E5 facts relied on (E5's staged files; recheck when E5 lands)

| # | Fact | Where (E5/) |
|---|---|---|
| 1 | `template.typed` `.vsource, .isource => dc` (removed here) | step1/.../template.zig:525 |
| 2 | the no-wave `pulse_td` park in `Compiler.instance` (moved into `source`) | template.zig:356-361 |
| 3 | `Compiler.key`, `value`, `report`, `bitsIn` as used | template.zig:394-402, 440-453, 456-460, 537-542 |
| 4 | `Elaborated` fields; `elaborate` makes one `.op` query per `.op` | root.zig:31-50, 82-87 |
| 5 | `reads`: `.option` read; optional settings but `dc` unread | root.zig:108-131 |
| 6 | `Expanded.stmts`; `Cols`; `writes[j] = n_keys + ...`; the multiplier append at `first + n_keys` | expand.zig:57-64, 67, 177, 403-407 |
| 7 | publish's V/I lists, AC rows all zero, distof zero, `output_node` the last node | step2/.../publish.zig:85-86, 121-135 |
| 8 | `testing.fakes` rows 4 vsource, 5 isource | step1/.../testing.zig:59-68 |
| 9 | `prepareLanguage` passes `&el` to `publish` | step3/.../Jobs.zig:273 |
| 10 | `elab_agree.agree`; the `.tran` NotElaborated example | step3/.../elab_agree.zig:148-165, 196 |
| 11 | `lang_deck.expectTwins`; the `.tran` refusal | step4/.../lang_deck.zig:102-122, 172 |
| 12 | root_test unread cases and twin loop | root_test.zig:208-215, 233 |
| 13 | expand_test rc_lowpass dump; template_test opamp dump | expand_test.zig:162; template_test.zig:278 |

## 15. Phase 2 record (what the runs settled, and what changed)

- E5 landed byte for byte as read: every file of section 13 is identical to the copy this spec was built on (`cmp`),
  and `src/device/build.zig` is unchanged since 1fda8b3. All thirteen facts hold.
- One respelling to compile: `sources.zig` `segWrites`: `3 + @intFromBool(s.current)` → `3 + @as(u32,
  @intFromBool(s.current))` (u1 overflow). `zig fmt` realigned `testing.zig`'s key table. Every other line compiled
  as written; every hand value of sources_test and publish_test passed on the first run (cos of the double nearest
  π/2 is 6.123233995736766e-17 in Zig too).
- **Found by the legacy differential** (`q utest frontend-Jobs`, first run: `run test 130 pass, 1 fail (131 total)`,
  "a pwl past 64 points ...": `expected 4, found 8` in `core.Deck.n_devices`): the old path's device count is the
  deck's statements (`Netlist.deviceCount`, Jobs.zig:477), not the bound devices: a tail's sources are none. Fixed in
  `publish.zig` (+2: `tails`), with its oracle added light first: publish_test's `n_devices == 4` went RED on the
  unfixed code (`69 passed; 0 skipped; 1 failed.`, `expected 4, found 5`) and GREEN after (`All 70 tests passed.`);
  probe 21. Second run: `run test 131 pass (131 total)`. Everything else of the circuit and the deck (rows, cards with
  a tail's sources under the source's name, list-written pwl fields, every wave field, the AC rows, tones, drive,
  queries) equalled the legacy path on all three new decks.
- **A wrong hand count** (`q utest tests-espice`, first run: `run test 258 pass, 6 skip, 1 fail (265 total)`,
  lang_deck.zig:112 `expected 1, found 2`, the legacy run's query count): `Problem.query_count` counts prerequisites
  (Problem.zig:557), so one `.tran` is 2 queries (the transient and its operating point). The staged test now says 2,
  with that citation (legitimate, lead: derived from a cited rule older than this work, not from the output).
- **Review round (2026-11-28).** Cases 2 and 3 of 2.6 became refusals (`sources.finish` returns the argument's name,
  `expand.zig` reports it once: +11 production lines; sources_test's V9/V10 replaced by three refusal rows with
  their `arg`), the guide's waves sentence, probes 22 to 28, text fixes. Light: `All 70 tests passed.`, esp `All 99
  tests passed.`, lang `All 263 tests passed.`; `q check` device, frontend-Jobs, tests-espice, main `Q_EXIT=0`;
  heavy reruns: frontend-Jobs `run test 131 pass (131 total)`, tests-espice `run test 260 pass, 6 skip (266
  total)`; tests-espice combined probe (pwl times doubled, sin's phase and theta swapped in `sources.fieldsOf`):
  `run test 258 pass, 6 skip, 2 fail (266 total)`, the `sources` twin test and the sin test. Not rerun: the
  frontend-Jobs combined probe (its two edits, in build.zig and publish.zig, are untouched by this round; its run
  above stands) and device (unchanged): free disk 12.9 GB after the tests-espice probe, below the floor.
- The first phase-2 pass stopped at the disk floor (14 GB); after the lead's cache collection (37 GB free) the rest ran:
  tests-espice 260 pass, 6 skip (266 total, with the sin test of 2.7); device 45 of 45; both combined probes red as
  listed. One elab_agree name said "its value at t = 0", stale after case 1 of 2.6: renamed ("every wave and its .tran
  defaults, an AC drive ..."), then frontend-Jobs rerun: 131 of 131.

## 14. Stop rules

A mismatch with this spec (a total, a RED message, a probe that does not fail, a `loc` count), a test that fails, a
compile error, anything unclear: stop, report the file, the line, the command and its output, and wait. Never edit a
test or an assertion to pass, never skip a test, never run a heavy root twice for one step.
