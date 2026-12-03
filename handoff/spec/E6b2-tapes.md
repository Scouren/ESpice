# Spec E6b-2: behavioural tapes (`bsource v=` / `i=` expressions, `table`, `i()` probes, the `controlled` twin)

Read `RULES.md` in this directory first, then all of this file. Zig is 0.18.0-dev.349.

**Status: PHASE 1, design only, revision 2.** The independent review (`E6b2-review.md`, 24f52eb) and the lead's
answers are applied (section 15 maps each finding to its change). Nothing here is compiled or run: the author ran no
Zig. Every **[measure]** is phase 2's (section 14). No staged files: the surface is verbatim in section 4 and the
algorithms in section 2; phase 2 writes the staged files at `$SPEC/E6b2a/step1..2` (E6b-2a's phase 2 put them at
`handoff/spec/E6b2/step1..2`, the lead's path; section 14) and `$SPEC/E6b2b/step3..4` once it
can compile them.

- **Section.** E6b-2 of `E-elaborator-plan.md` part 4, as E6b-1's section 12 and TODO.md Part A item 3 hand it over.
- **Split (lead: accepted).** ≈ 650 production lines (section 7, totals), so two sections; each is under 600, so no
  further split:
  - **E6b-2a, the device side (≈ 380), steps 1-2:** a new lowering `src/device/bsource_tape.zig` from `core.expr` to
    the bsource opcodes with control pins and pieces, and `device.build` reading `Design.tapes`. Oracles: bsource.va's
    opcode table through a scalar interpreter in the test, and the legacy path on hand-written Designs (build_agree).
    No elaborator change.
  - **E6b-2b, the elaborator (≈ 270), steps 3-4:** a `bsource` expression becomes a `Design.tapes` row, `v()` and
    `i()` resolve per instance, the device among four, `table`, Jobs and publish, the `controlled` twin end to end.
  - The cut is between steps 2 and 3: E6b-2b reads only E6b-2a's public surface (section 4).
- **Base.** `dev/netlist-language` at 81c4e0f with **E6c landed** (not landed at 81c4e0f: its staged files are in
  `$SPEC/E6c/step1..3`). This design was made on 81c4e0f with E6c's staged files laid over it. The implementer's
  step 0 rechecks every fact in section 12 against the landed tree.
- **Files owned.**
  - Step 1: create `src/device/bsource_tape.zig`, `src/device/bsource_tape_test.zig`.
  - Step 2: replace `src/device/build.zig`, `src/device/select.zig` (`pins_hidden` on four rows, nothing else),
    `src/device/root.zig` (one export), `src/core/design.zig` (one doc comment), `src/frontend/Jobs.zig` (the
    `places` buffer passed to `build`, nothing else), `src/device/tests/build.zig`,
    `src/frontend/tests/build_agree.zig`.
  - Step 3: replace `src/frontend/elab/{globals,filters,template,expand,numbers,refs,root,testing,root_test}.zig`,
    `src/frontend/elab_tests.zig`; create `src/frontend/elab/tapes.zig`, `src/frontend/elab/tapes_test.zig`.
  - Step 4: replace `src/frontend/elab/publish.zig`, `publish_test.zig`, `src/frontend/Jobs.zig` (`ids` from `places`,
    `probed`, the piece-only batches), `src/frontend/tests/elab_agree.zig`, `src/tests/lang_deck.zig`,
    `docs/using/language.md`, `docs/using/diagnostics.md`, `CHANGELOGS.md`.
  - Nothing else: no `models/*.va`, no legacy `Netlist/` or `Circuit/` file (the legacy `bsrc_tape.zig` and
    `net_tape.zig` do NOT move and are not edited), no diagnostic code, no `build.zig` of the build system, no CI.
- **What `espice` runs by default does not change.** Only `Options.language`, the tests and `prepdump --lang` take
  the language path.

## The first questions, answered

1. **Scope.** A `bsource` whose `v=`/`i=` is an expression or a `table` form (a `laplace`, `pole`, `delay` form is
   E6b-1's filter): its tape in `Design.tapes`; `v()` rows as `NodeId`s and `i()` rows as `DeviceId`s resolved in the
   instance's own scope; the device among `bsource`, `bsource_d`, `bsource_di`, `bsource_i`; the lowering to
   `models/bsource.va`'s opcodes with control pins and pieces; `table` and `pwl`; `pins_hidden = 8` on the four rows;
   P4's `tapes.len == 0` assert dropped; the `controlled` twin end to end. Not here: `hertz` (refused), `mod`, `idiv`,
   `int` (refused), a distribution whose arguments read the circuit (refused), a dotted `v()` name no scope holds
   (refused), the legacy reader's E/G `TABLE` (the translator writes the `table` form), any analysis.
2. **Data.** One `Tape` row per behavioural instance (an existing table); its ops are `core.expr` rows, a `v` row's
   `a`/`b` `NodeId`s, an `i` row's `a` a `DeviceId`. No new column on `Design`. One new out column of `device.build`,
   `places: []u32` per device (its ordinal in its frozen prototype).
3. **The oracles, named before the code.**
   - `models/bsource.va` lines 16-25 and 117-262 (the opcode table and the interpreter), transcribed independently
     into a ~60-line scalar interpreter in the test: a differential against `core.expr.eval` over every lowerable code
     (D1) and a metamorphic check of `cut` (M1).
   - The legacy algorithm of `src/frontend/Circuit/bsrc_tape.zig` (`fits`, `cut`, `tapeOf`, `table`) by hand: T tests.
   - The legacy path, every bound field and every deck field, on hand-written Designs (build_agree, step 2) and on
     language decks (elab_agree, step 4).
   - docs/using/language.md "Behavioural sources", "Subcircuits" and "Names", by hand: tapes_test.
   - An operating point by hand: lang_deck's `controlled`.
4. **SIMD.** No new lane axis. Holes are evaluated by `numbers.eval` over slots with lanes (`W == 1` its scalar
   oracle), as every key.
5. **Twins.** `tests/lang/examples/controlled.esp` elaborates in full; its OP matches docs/examples/controlled.sp's.

## 0. Hard facts

1. Only the wrapper runs Zig, one command at a time, from the top of the worktree, in the foreground (tool timeout
   600000 ms). `Q=handoff/bin/q`.
   - Light: `$Q test core`, `$Q test file src/device/bsource_tape_test.zig`, `$Q test file src/frontend/elab_tests.zig`,
     `$Q fmt`, `$Q style`.
   - Heavy: `$Q check device|frontend-Jobs|tests-espice|main|tools-prepdump`, `$Q utest device|frontend-Jobs|tests-espice`.
     One only with `free -g` showing 10 GB and `df -h /home/user` 15 GB available; each heavy root at most once per
     step, plus one combined probe run per heavy root.
   - Never `q corpus`, `zig build test`, `zig` or `nix`.
2. Costs, E6c's measured (its section 14): `check device` 43 s, `frontend-Jobs` 38-85 s, `tests-espice` 42 s;
   `utest device` 169 s, `frontend-Jobs` 68-152 s, `tests-espice` 278-289 s.
3. One commit per step: the subject and body given here, then the attribution lines your session ends commits with.
4. Base counts, E6c's finals: elab_tests 89, core 162, esp 99, `utest device` 45, `utest frontend-Jobs` 145,
   `utest tests-espice` 286 pass, 6 skip (292) (measured on the landed E6c; the 135 and 262 written here first were
   counts before E6c merged with main; section 14). **[measure]** on the landed E6c.
5. `bsource_tape_test.zig` imports `bsource_tape.zig` beside it, `std` and `core`, so `$Q test file` runs it
   (SPEC-FORMAT.md: the file's directory is the module root, no `../`). `bsource_tape.zig` imports std and core only.
   **[measure]** step 0, with a trial file.

## 1. Plan corrections

1. **`table` is opcode 37, not pwlx.** The guide's `table` (smoothed over a tenth, ends held) is bsource.va's 37 with
   width 0.1, as the legacy E/G TABLE gives (`TABLE(x, 0.1, pairs)`). The language's `pwl(x, x0, y0, ...)` (end
   segments extended) is 38, pwlx, width 0.
2. **`pins_hidden = 8` on all four rows**: `bsource_d`, `_di`, `_i` have the same ports p, n, c0..c7 (bsource.va
   lines 69-79).
3. **The three letterless rows get bucket `b` from build.zig, not select.zig.** descriptor.zig:303 refuses two rows
   with one letter at comptime. E6c's `filter_letters` (staged build.zig:86) becomes `bucket_letters` with
   `bsource_d`, `bsource_di`, `bsource_i` → `'b'`.
4. **`Links.inner` is the branch row,** found by the unknown name `flowZ28pZ2cnZ29`: "the first internal unknown" is
   the sense branch for `ccvs` and d0 for `bsource_d`. Every `i()` target kind, and the inductor a mutual inductance
   couples, has it.
5. **The device-owned lowering** is one file, `src/device/bsource_tape.zig` (≈ 290), with std and core only.
6. **Pieces get card "", no tag, and are never counted in n_devices,** as legacy.

## 2. The rules

### 2.1 Lowering (`bsource_tape.zig` `lower`): one forward pass with look-back

Input: one tape's `core.expr` rows and constants, holes already constants, every `v` row's `a`/`b` a probe key (`u32`,
a matrix row from build; `b = core.expr.none` single-ended), and no `i` row (build turned each into a `v` of the
target's branch row). The pass visits each row once, in order, and appends to `Prog`. A row may look back at the
emitted program: drop a trailing `num` (a `powi` exponent), read trailing constants (`table`/`pwl` points), or copy an
emitted operand's slice (the pow guard, `table`'s halves), whose start is `start(prog, end)`, the bsource-op twin of
`core.expr.subtreeStart` (with `arity`). Bound: one iteration per input row (`for (ops)`); each look-back is bounded by
the program length.

| core.expr | bsource ops |
|---|---|
| `num` | `num` a = new const |
| `v` a, b = none | `v` a = key (`tapeOf` assigns the control) |
| `v` a, b | `vd` a, b = keys |
| `time`, `temper` | 35, 36 |
| `neg not add sub mul div lt le gt ge eq ne land lor select sqrt exp ln log10 abs floor ceil sin cos tan atan tanh sinh cosh asin acos asinh acosh atanh sgn nint min max` | 3 4 5 6 7 8 12 14 13 15 16 17 18 19 20 21 25 26 27 22 33 34 28 29 30 31 32 44 42 45 46 47 48 49 41 39 23 24 |
| `ddt` | 40, a = its slot, numbered in written order |
| `sqr` | `powi` a = 2 |
| `pow_real` x, e; e one `num` row, an integer 0..255 | drop the `num`; `powi` a = e (multiplies: the real power; legacy's `abs` first is ngspice's \|x\|^k) |
| ... e an even integer outside 0..255 | drop the `num`; `powc` a = const e (\|x\|^e = x^e) |
| ... e an odd integer outside 0..255 | keep `num e`; `pwr` (43): sign(x)·\|x\|^e = x^e |
| ... e not an integer, x provably ≥ 0 | drop the `num`; `powc` a = const e |
| ... e not an integer, x not provably ≥ 0 | the **guard**: drop the `num`; `num 0`, `lt`, `num -1`, `sqrt`, x′ (a copy of x's slice), `powc` a = const e, `sel` |
| `pow_real` x, e; e not one `num` | x provably ≥ 0 → `pow` (11, \|x\|^e = x^e); else `NotExpressible` (lead decision 3) |
| `pow_abs` | `pow` 11 |
| `pow_sgn` (`pwr`) | `pwr` 43 |
| `u` x | x, `sgn`, `num 1`, `add`, `num 0.5`, `mul` (0, 0.5, 1 below, at, above 0; lead decision 1) |
| `uramp` x | x, `num 0`, `max` |
| `u2` x | x, `num 0`, `max`, `num 1`, `min` |
| `eq0 ne0 gt0 lt0 ge0 le0` x | x, `num 0`, and 16 17 13 12 15 14 (operand order (x, 0): `gt` is `b < a`, bsource.va:147-150, so `gt0` = 0 < x) |
| `table` x, w, pairs | x, `pwl` (37) a = block, b = n; block = [w, x0, y0, ...]; past `cap.pairs` points, the split |
| `pwl` x, pairs | x, `pwlx` (38) a = block, b = n; block = [0, x0, y0, ...] |
| `mod`, `idiv`, `int` | `NotExpressible` (lead decision 6) |
| `limit`, `agauss`, `gauss`, `aunif`, `unif` | `NotExpressible` (a distribution that is no hole reads the circuit; a pure one is a hole, at its nominal) |
| `hertz`, `i`, `param`, `slot`, `global`, `live`, `result`, `column`, `scale`, `soa_count`, `op`, `ucall` | asserted absent: the elaborator refuses `hertz`, build removes `i`, and no Design `elaborate` or a hand test makes holds the others |

**Provably ≥ 0:** x's last row is `abs`, `sqrt` or `exp`, or x is a single `num` ≥ 0 (holes are constants by then).

**The guard, derived.** bsource.va's `sel` (lines 129-132) pops (c, a, b) and takes a when c ≠ 0; its slope is the
taken branch's. The emitted x stays first as `lt`'s operand. x < 0: `lt` is 1, `sel` takes `sqrt(-1)` = NaN;
`core.expr` gives `std.math.pow(x, e)` = NaN for a negative base and a fractional exponent (the guide: "not defined in
a behavioural source"); NaN fails the point at the solver's finiteness check. x ≥ 0: `lt` is 0, `sel` takes
`powc` = |x|^e = x^e. At x = 0: 0^e, 0 for e > 0 and inf for e < 0, as `std.math.pow`. The copy repeats x's probes
(free: keys are distinct) and its `ddt`s (each takes a new slot).

**Table points.** A point that is not a single `num` row (one reading `temper`) → `NotExpressible` (build:
`not_expressible`); equal or descending x's → `NotAscending` (build: `out_of_range`).

**The table split** (legacy `table`, bsrc_tape.zig:451-462), past 15 points: k = n/2 − 1, mid = (x_k + x_{k+1})/2,
emitted as x, `num mid`, `lt`, x′, left, x″, right, `sel` (`x < mid ? left : right`), left = points 0..k+1,
right = points k..n−1, each split again past 15: an explicit work list, depth ≤ 32 (asserted; n < 2^32).

**The program cap.** When `Prog` passes `cap.prog_ops` (1024) rows, `lower` returns `NotExpressible` (build:
`not_expressible`): input, not a bug (a long table over a large x copies x into every half).

### 2.2 Pieces (`fits`, `cut`, `tapeOf`; the legacy algorithm)

A range fits when ops ≤ 64, consts ≤ 32, distinct probe keys ≤ 8, stack depth ≤ 16, ddt slots ≤ 4. `cut` returns the
largest proper, non-leaf subtree (start k > 0 or end < len, as legacy's `i + 1 < len`) that fits by itself, by
ops + consts, ties to the earliest. Build's cut loop runs `for (0 .. prog.ins.items.len + 1)`, asserted to end by a
fit; each cut shortens the main by ≥ 1 (≥ 2 rows become 1). Per cut, build gives the subtree a new node, binds it as a
piece (a `bsource`, or `bsource_d` when it holds a `ddt`) whose output is that node, and replaces the subtree with a
`v` of the node's row (`Prog.replace`). `tapeOf(prog, start, end)` assigns control ports c0..c7 to the distinct keys in
first-read order (the `vd` row's a before its b), renumbers ddt slots from 0, copies and renumbers only the consts the
range's rows name (as legacy), and writes `probes[c]` = the key of control c. Its operands are `u8`: a port ≤ 7, a
const index ≤ 31, an exponent ≤ 255, a point count ≤ 15 (asserted).

### 2.3 Binding (`device.build`)

- Tapes are sorted by (batch, instance), one per instance of a behavioural batch, `param = .none` (asserted).
- A behavioural batch's prototype hides 8 pins; `pins_per` is 2. Unused controls are tied to ground (row 0).
- `bucket_letters` gives `bsource_d`, `bsource_di`, `bsource_i` the letter `'b'`, so `bucket()` and `stageRank()`
  stage them with `bsource`, as legacy commits every B card as `'b'` (reader_behavioural.zig:166).
- **Two passes.** An instance whose tape reads an `i` row numbers its pins at bucket `b`, as every one, but is staged
  in a second pass after the deferred letters (`fhwk`), because its target's branch row exists only then. Legacy
  defers the same instances (net_card.zig:187, net_branches.zig:110-131).
- Per instance, in order: the rows of its `v` keys in tape order (each `NodeId` to its row); each `i` row's target's
  branch row (`Links.inner`; `no_row` → Refusal `not_expressible`); `lower`; the cut loop (each piece: `addNode` for
  its output, the piece's internal rows, card "", no tag); the main last.
- Writes of a tape instance: its own card writes; the number write `n_ops`; the four arrays as `binder.Card.lists`
  (binder.zig:98, "the leading elements of an array parameter"): `op_code`, `op_a`, `op_b` with n_ops elements,
  `consts` with n_consts, made in build's scratch. Writes to distinct fields commute: the Model bytes do not depend on
  their order.
- **Capacities tied to the model:** a comptime or start-of-build assertion that the bsource descriptor's `op_code`,
  `op_a`, `op_b` lists hold `cap.ops` (64) elements, `consts` `cap.consts` (32), and `n_ops` ranges 0..64 (legacy's
  `Tape.store` asserts the same, bsrc_tape.zig:51).
- A lowering error is a `Refusal{ .code = not_expressible | out_of_range, .write = no_write }`. Allocation failure
  returns `error.OutOfMemory`, as today.
- `places[id]` = the device's ordinal within its frozen prototype, pieces included.

### 2.4 Elaboration (`elab/tapes.zig`, E6b-2b)

- **Device row first.** `tapes.compile` picks the device row (`filters.filter_models[4 + 2·ddt + current]`) before the
  statement's settings are compiled, so `tc1=`, `m=` resolve on the chosen variant's table, as E6b-1 does for filters.
  In `template.instance()` the chosen row replaces `dev` before `c.key`.
- **Expand** the `v=`/`i=` value with `globals.Scope.behavioural` (expands and always keeps the rows; no nominal), or
  the `table(x, points=[...])` form: x, `num 0.1`, the points, `table` with b = 2 + 2n; a single point is its y alone
  (legacy reader_behavioural.zig:107-122).
- **Split** into a skeleton and holes. A hole is a maximal subtree that reads neither the circuit nor `temper` and is
  not a lone `num`. Two passes over the rows (bounded by the span): start/pure/parent, then emit. A hole becomes
  `Key{ key = sources.aux_base + h, number = NaN, tape = the subtree in kept }`, so `numbers.eval` gives its value per
  instance (a distribution at its nominal). In the skeleton a hole is a `param h` row. A distribution that is no hole
  (its arguments read the circuit) → `not_expressible`.
- **Controls.** Every distinct `v` net is resolved by `netOf` in the instance's scope and appended to the statement's
  pins after its two shown ones; the skeleton's `v` rows hold the control index. The `port_count` check compares the
  shown pins before the controls are added (template.zig:355). More than `maxInt(u16) − 2` controls → `out_of_range`
  (`Inst.n_pins` is `u16`). A dotted name (`v(x1.out)`) that the scope does not already hold → `unknown_node` (5016):
  `netOf` would make a new local named `x1.out` beside the expansion's `x1.out` (lead decision 5, review finding 21).
- **Per instance (the walk):** copy `num` rows, reserve one const per hole, a `v` row's index → the `NodeId` of
  `x.ports[at + pins + index]`, an `i` row keeps its name (refs.zig resolves it). `Tape.batch` is the device row,
  remapped to the design batch at the end, then the tapes are sorted. `fill` writes the hole consts from `aux` once the
  values are known.
- **`i(name)`** → the `DeviceId` of path + name, as `probe=`. The target must be a `vsource`, `inductor`, `vcvs`,
  `ccvs`, `vcvs_laplace`, `vcvs_delay`, `bsource` or `bsource_d`; else `wrong_kind`; none → `undefined_name`.
- **Refusals:** `hertz` → `not_expressible`; `m=` on a `v=` output → `unknown_parameter` (legacy).
- **Live values.** No `live` row exists before E11; a swept parameter inside a hole will then reach `numbers.eval`'s
  `!live` assert. E11 owns that (decision 14).

### 2.5 The guide (step 4's docs edit; each with its CHANGELOGS.md line and diagnostics.md row)

1. `u(0)` is 0.5, as `core.expr` and ngspice (lead decision 1); the guide's "0 at 0" is wrong.
2. `hertz` is not read in a behavioural source (`not_expressible`); removed from the list of reads.
3. `m=` applies to `i=` only; on `v=` it is `unknown_parameter`.
4. `**`/`pow` with a non-constant exponent needs a base ≥ 0 (`abs`, `sqrt`, `exp`, or a constant ≥ 0).
5. A dotted name in `v()` is refused unless the scope holds it.

## 3. Data shapes (the six questions)

| Table | Writer / reader | Rows, bound | Widths | Lifetime |
|---|---|---|---|---|
| `Design.tapes` (`Tape{batch u32, instance u32, param ParamId, ops Span}`, 20 B) | `tapes.zig` / `device.build` | one per behavioural instance | unchanged | the Design |
| `Design.ops` / `consts` | as above | a tape's expanded rows; no cap (pieces cut later) | `Op` 12 B (expr.zig:386), f64 | the Design |
| `Prog` (`std.ArrayList(Ins)`, `Ins{code: Code, a: u32, b: u32}` 12 B asserted; `consts` f64) | `lower` writes; `cut`, `replace` edit; `tapeOf` reads | ≤ `cap.prog_ops` = 1024 per source (else `NotExpressible`) | 12 B per row | build's scratch, one instance |
| `Tape` (`[64]u8` code, a, b; `[32]f64` consts; `[8]u32` probes; four `u8` counts) | `tapeOf` / build | one per piece or main | 1-byte operands (2.2) | stack |
| `places` | `build` | one per `DeviceId` | `u32` | caller's buffer |
| `Templates.behave` (`Behave`, 16 B asserted) | `tapes.compile` / `tapes.emit` | one per expression statement | section 4 | the elaboration |

1. *What varies?* The expression per statement; its hole values and control nets per instance.
2. *How many?* Tapes ≤ instances; controls ≤ 8 per piece, ≤ `maxInt(u16) − 2` per source.
3. *Hot?* No: build runs once. The hot path is the model's own opcode loop, unchanged.
4. *Widths:* opcodes `u8` (50 < 256); `Ins.a`/`.b` `u32` (keys before `tapeOf`); `Tape` operands `u8`, as legacy;
   the keys live in `probes`.
5. *Handles:* `NodeId`, `DeviceId` (`.none` sentinel) in the Design; rows `u32` in build.
6. *Existence:* a behavioural instance is a `Tape` row; no flag.

AoS for `Prog`: the walk reads all three fields of a row together. `comptime assert(@sizeOf(Ins) == 12)`.

## 4. Public surface (verbatim; phase 2 adds the doc comments as written in section 2)

```zig
// src/device/bsource_tape.zig  (std and core only)
pub const cap = struct {
    pub const ops: u32 = 64;
    pub const consts: u32 = 32;
    pub const probes: u32 = 8;
    pub const depth: u32 = 16;
    pub const ddt: u32 = 4;
    pub const pairs: u32 = 15;
    pub const prog_ops: u32 = 1024;
};
/// bsource.va's opcodes, by its numbers (lines 16-25).
pub const Code = enum(u8) { num, v, vd, neg, not, add, sub, mul, div, powi, powc, pow, lt, gt, le, ge, eq, ne,
    @"and", @"or", sel, sqrt, abs, min, max, exp, ln, log10, sin, cos, tan, atan, tanh, floor, ceil, time, temper,
    pwl, pwlx, nint, ddt, sgn, cosh, pwr, sinh, asin, acos, asinh, acosh, atanh };
pub const Ins = struct { code: Code, a: u32, b: u32 };
pub const Prog = struct {
    ins: std.ArrayList(Ins) = .empty,
    consts: std.ArrayList(f64) = .empty,
    /// Rows `start..end`, one subtree, become one `v` of `key`; the
    /// subtree's consts stay (unused) so later const indices hold.
    pub fn replace(p: *Prog, gpa: Allocator, start: u32, end: u32, key: u32) Allocator.Error!void;
};
pub const Tape = struct {
    code: [cap.ops]u8, a: [cap.ops]u8, b: [cap.ops]u8, consts: [cap.consts]f64,
    probes: [cap.probes]u32, n_ops: u8, n_consts: u8, n_probes: u8, n_ddt: u8,
};
pub const Error = error{ NotExpressible, NotAscending } || Allocator.Error;
pub const Range = struct { start: u32, end: u32, ddt: bool };
pub fn lower(gpa: Allocator, ops: []const core.expr.Op, consts: []const f64) Error!Prog;
pub fn fits(p: *const Prog, start: u32, end: u32) bool;
pub fn cut(p: *const Prog) ?Range;
pub fn tapeOf(p: *const Prog, start: u32, end: u32) Tape;
pub fn arity(code: Code) u2;

// src/device/build.zig: one new parameter after `ids`, the rest unchanged
//   places: []u32,   // asserted places.len == the design's device count; every entry written
// Every caller adds it: Jobs.zig:249, build_agree.zig:206, device/tests/build.zig.

// src/frontend/elab/globals.zig, in `Scope`
/// The rows of value `bits` under parameter slots `slots`, expanded and
/// kept in `s.kept` whatever they read (no nominal); null when refused,
/// with the row in `s.out.diags`.
pub fn behavioural(s: *Scope, bits: u32, slots: []const u32) Allocator.Error!?core.expr.Span;

// src/frontend/elab/tapes.zig
/// What a behavioural statement compiles to, once per statement.
pub const Behave = struct {
    /// The skeleton's rows in `Scope.kept`: holes are `param h`, `v` rows control indices.
    skeleton: core.expr.Span,
    /// Holes: aux keys `sources.aux_base + 0 .. n_holes`.
    n_holes: u16,
    /// Distinct `v` nets, appended after the two shown pins.
    n_controls: u16,
    /// Row of `filters.filter_models`: 4 + 2*ddt + current.
    row: u8,
};
comptime { assert(@sizeOf(Behave) == 16); }
/// The device row, the skeleton, the holes and the control pins of `s`'s
/// expression; null when refused. Runs before the settings' keys resolve.
pub fn compile(c: *template.Compiler, devices: anytype, stmt: u32, s: prims.Bsource) Allocator.Error!?Behave;
/// One instance's tape into the design: its rows, its `NodeId`s from `ports`, `i` names kept.
pub fn emit(e: *expand.Expander, inst: u32, b: Behave, ports: []const core.design.NodeId) Allocator.Error!void;
/// The hole consts of every tape, from the instances' plan values `aux`.
pub fn fill(design: *core.design.Design, aux: []const f64, behave: []const Behave) void;
```

No `Form` type: `compile` takes the deck's `prims.Bsource` (`v`/`i`: `Either(calls.Form, Behav)`; `.a` a `table` form,
`.b` an expression), as `filters.filterOf` does. `devices: anytype` follows `template.zig`'s `instance()` parameter;
**[measure]** E6c's landed name and type for it.

## 5. SIMD

No new lane axis. Holes go through `numbers.eval` (lanes over instances, `W == 1` the oracle, E6a's probe). The
lowering and the cut are build-time walks, not kernels.

## 6. Tests and their oracles

### Step 1: `src/device/bsource_tape_test.zig` (new, light, `$Q test file`)

Oracles: bsource.va's header and interpreter (lines 16-25, 117-262), expectations as integer literals copied from
there (never `@intFromEnum(Code.x)`); legacy `bsrc_tape.zig`'s algorithm by hand; and `interp`, a ~60-line scalar
interpreter in the test file, transcribed from bsource.va lines 117-262, independent of `lower`, that evaluates a
`Tape` given eight control values, `time` and `temper`. Inputs are `core.expr` rows with probe keys 10, 11, ...; a key
becomes control c(first-read order).

| # | Test | Input | Expected, derived | Probe → RED |
|---|---|---|---|---|
| T1 | every 1:1 code | `[v10, <unary>]`; `[v10, v11, <binary>]`; `[v10, v11, v12, select]` | last op_code = 2.1's number (e.g. tan 30, atan 31, select 20; bsource.va:16-25), all 38 codes | swap `tan` and `atan` |
| T2 | real power | `v10**3`; `v10**-3`; `v10**-2`; `v10**257`; `v10**256`; `v10**2.5`; `abs(v10)**2.5`; `2**v10`; `abs(v10)**v11`; `v10**v11`; `(-2)**v10`; `sqr(v10)`; `pwr(v10, 3)` | `[1, 9]` a `[0, 3]`, consts `[]`; `[1, 0, 43]` consts `[-3]`; `[1, 10]` a `[0, 0]` consts `[-2]`; `[1, 0, 43]`; `[1, 10]`; `[1, 0, 12, 0, 21, 1, 10, 20]` a `[0, 0, 0, 1, 0, 0, 2, 0]` consts `[0, -1, 2.5]`; `[1, 22, 10]` consts `[2.5]`; `[0, 1, 11]` consts `[2]`; `[1, 22, 1, 11]` a `[0, 0, 1, 0]`; `NotExpressible`; `NotExpressible`; `[1, 9]` a `[0, 2]`; `[1, 0, 43]` consts `[3]`. By hand (bsource.va:176, :157): `v10**-3` at x = −2 is −(2^−3) = −0.125 = (−2)^−3, where powc would give +0.125; `v10**-2` at −2 is \|−2\|^−2 = 0.25 = (−2)^−2; the guard at −2 takes sqrt(−1) = NaN = `std.math.pow(-2, 2.5)`, at 4 gives 4^2.5 = 32 | `abs` before `powi` (legacy); −3 to `powc`; no guard |
| T3 | u, uramp, u2, gt0 | `u(v10)` etc. | `u`: `[1, 41, 0, 5, 0, 7]` consts `[1, 0.5]`; at −2: sgn −1, +1 = 0, ×0.5 = 0; at 0: (0+1)·0.5 = 0.5; at 3: (1+1)·0.5 = 1. `uramp` `[1, 0, 24]` `[0]`; `u2` `[1, 0, 24, 0, 23]` `[0, 1]`; `gt0` `[1, 0, 13]` | `num 1` as `num 0` in `u` |
| T4 | table | `table(v10, 0.1, 0,0, 1,1, 2,4)` | op_code `[1, 37]`, op_a `[0, 0]`, op_b `[0, 3]`, consts `[0.1, 0, 0, 1, 1, 2, 4]` | width written 0 |
| T5 | pwl, points | `pwl(v10, 0,0, 1,1)`; `pwl(v10, 1,0, 0,1)`; `pwl(v10, 0,0, temper,1)` | `[1, 38]` op_b `[0, 2]` consts `[0, 0, 0, 1, 1]`; `NotAscending`; `NotExpressible` | drop the ascending check; a non-constant point as `NotAscending` |
| T6 | nine controls: one piece | `v10+...+v18` left-assoc, 17 rows | 9 probes > 8; `cut` = [0, 15) (the inner sum, 8 `v` + 7 `add`, 8 probes: the largest proper subtree that fits); `replace` key 100 → main `[1 (v100), 1 (v18), 5]`; the piece's `tapeOf`: probes `[10..17]`, n_ops 15 | `fits` ignores probes |
| T7 | sixteen pairs | `table(v10, 0.1, i,i for i in 0..15)` | k = 7, mid 7.5; program `[1, 0, 12, 1, 37, 1, 37, 20]`, consts 1 + 19 + 19 = 39 > 32. `cut` candidates: [0,3) size 4, [3,5) 2 + 19 = 21, [5,7) 21; tie to the earliest: **[3, 5)** (the left table). Main after `replace` (key 100): `[1, 0, 12, 1, 1, 37, 20]`, consts `[7.5, 0.1, 7,7, …, 15,15]` (20), probes `[10, 100]`; piece `[1, 37]` b = 9, consts `[0.1, 0,0, …, 8,8]` (19) | split at k = n/2; tie to the latest |
| T8 | ddt slots | `ddt(v10) + ddt(v11)` | `[1, 40, 1, 40, 5]`, op_a `[0, 0, 1, 1, 0]`, n_ddt 2 | every slot 0 |
| T9 | refusals | `mod`, `idiv`, `int`, `limit(v10, 1)`, `agauss(v10, 0.1, 3)` | `NotExpressible` each | map `int` to `floor` |
| T10 | vd | `v(10, 11)` | `[2]`, a 0, b 1, n_probes 2 | `b` dropped |
| T11 | program cap | a 200-point `table` over x = a sum of 100 distinct-key `v` rows | `NotExpressible` | assert in place of the error (ABRT) |
| D1 | differential (finding 6) | every lowerable code; operands from {−2.5, −2, −1, −0.5, −0, 0, 0.5, 1, 2, 3} and 50 draws in [−4, 4] (`std.Random.DefaultPrng.init(0x6b2)`); `pow_real` exponents {−3, −2, −1, 0, 1, 2, 3, 2.5, −0.5, 255, 256, 257, v11} | `interp(tapeOf(lower(ops)))` equals `core.expr.eval(.ieee, ops, …)` under the nominal env: both NaN, or equal infinities, or \|a − b\| ≤ 1e-12·max(\|a\|, \|b\|). Not bitwise: bsource.va computes `tan` as sin/cos (:205), `log10` as ln·0.434… (:183), `powi` by e − 1 multiplications (:169-175, ≤ 254 roundings ≈ 2.8e-14 relative). Excluded where bsource.va follows ngspice on purpose: `div` by 0, `ln`/`log10` at 0; `pwl`, `table`, `ddt` (`eval` gives NaN; T4, T5, T7, T8 cover them). `limit` and the distributions expect `NotExpressible` | finding 1 unfixed (`limit` as the old clamp): the refusal case; finding 2 unfixed (−3 → `powc`): red at x = −2, e = −3 (0.125 vs −0.125) |
| M1 | metamorphic `cut` | T6, T7, a 40-leaf sum of 12 distinct keys | `interp` of the uncut program (an uncapped twin over `Prog`) equals the main's value with each piece's key bound to the piece's value (pieces in cut order), bitwise: same ops, same order | `replace` keeps the subtree's first row |
| O1 | allocation failure | `std.testing.checkAllAllocationFailures` over `lower` then the cut loop with `replace`, on T6's and T7's inputs | no leak, no crash, `error.OutOfMemory` each time | drop `errdefer p.deinit(gpa)` in `lower` (leak) |

### Step 2: `src/device/tests/build.zig` (heavy, `utest device`): two tests added

- `places`: a Design with one behavioural batch `[B1 (9 controls: one piece), B2]`. By hand from 2.3 (pieces bind
  before their main, instances in order): B1's piece 0, B1's main 1, B2 2, so `places = [1, 2]` for B1, B2 by
  DeviceId. Probe: pieces bound after the main (`places [0, 2]`).
- A refusal (`mod` in a tape → `not_expressible`, no write), and the OOM test extended over a tape instance. Probe:
  swallow the lowering error (the refusal list is empty).

### Step 2: `src/frontend/tests/build_agree.zig` (heavy, `frontend-Jobs`): three pairs added

Oracle: the legacy path, every bound field, the Model bytes of each tape instance and every deck field. Each pair is a
hand-written Design next to a legacy deck. Nodes `[0 a b c d e]`.

- **A, the four devices, in catalog batch order** (`bsource` 13, `bsource_d` 14, `bsource_di` 15, `bsource_i` 16;
  select.zig): `B1 c 0 V={v(a)*2}`, `B2 d 0 V={ddt(v(a))*0.5}`, `B3 0 d I={ddt(v(b))*0.25}`,
  `B4 e 0 I={v(a,b)*0.5}`, sources and loads around them.
- **B, pieces and a split table:** a 9-node sum (one piece) and an E with a 16-pair `TABLE` (legacy
  `TABLE((x),0.1,pairs)`, 37 width 0.1; the Design writes `table`).
- **C, a late `i()`:** `B1 o 0 V={i(H1)*2+i(Vs)}` (staged after H1's bucket) and a plain B2.
- Mutation probes, one combined run: `op_b` not written (B4's `vd` reads c0 − c0: A differs); no second pass (C refused
  `not_expressible`: H1's row is not yet there); `Links.inner` = `nodes[d.num_ports]` (the E6c line: `i(H1)` reads H1's
  sense branch, so B1's control row differs from legacy's in C; in `controlled` that is 1 mA against H1's −0.5 mA,
  finding 8).

### Step 3: `src/frontend/elab/tapes_test.zig` (new, light, `elab_tests.zig`)

Oracle: docs/using/language.md "Behavioural sources", "Subcircuits" and "Names", by hand, over `testing.fakes` with
rows 15..18 `bsource`, `bsource_d`, `bsource_di`, `bsource_i` (the catalog's order). Each row's keys are `tc1`, `tc2`,
`dtemp`, `temp`, `reciproctc`, `n_ops`, `op_code` + 63 "", `op_a` + 63 "", `op_b` + 63 "", `consts` + 31 "",
`mfactor`, built at comptime; row 15 (`bsource`) leaves out `tc2`, so a key resolved on the wrong row shows (E4).
Decks put each block statement on its own line.

| # | Test | Deck | Expected, derived | Probe |
|---|---|---|---|---|
| E1 | a subcircuit parameter is a hole, per instance | `.subckt s (o in) k=2` / `B1 (o 0) bsource v=k*v(in)+time`; `X1 (a b) s k=3`; `X2 (c d) s` | tapes 2; ops `[num, v, mul, time, add]` each; consts 3 (X1) and 2 (X2, the default); `v.a` = NodeId of `b`, of `d` | hole const not filled (NaN) |
| E2 | table form | `v=table(v(i), points=[(0, 0), (1, 2)])` | `[v, num 0.1, num 0, num 0, num 1, num 2, table b=6]` (2 + 2·2) | b = 2n |
| E3 | one point | `points=[(0, 5)]` | `[num 5]` | drop the one-point rule (`table` b = 4, refused by `argsOk`) |
| E4 | device and keys | `v=v(i)`; `v=ddt(v(i))`; `i=ddt(v(i))`; `i=v(i)`; `i=ddt(v(i)) tc2=1m` | batches `bsource`, `bsource_d`, `bsource_di`, `bsource_i` (row 4 + 2·ddt + current); the last accepted, its write ordinal 1 on `bsource_di` | ddt and current swapped; keys resolved before the row (`tc2` `unknown_parameter` on row 15) |
| E5 | refusals | `v=hertz*v(i)`; `v=v(i) m=2`; `v=i(R1)`; `v=i(Vx)` (none); `v=agauss(v(i), 0.1, 3)`; top-level `v=v(x1.out)` | `not_expressible`, `unknown_parameter`, `wrong_kind`, `undefined_name`, `not_expressible`, `unknown_node`; one row each | `i()` of a resistor accepted; no dotted check |
| E6 | distribution folds, temper stays | `v=v(i)*agauss(1, 0.1, 3) + temper*2` | `[v, num 1, mul, temper, num 2, mul, add]` (the hole at its nominal 1; `temper*2` no hole: `temper` excluded, `2` a lone num) | `temper` made pure |
| E7 | `i()` in a subcircuit | `.subckt t (o)` / `V1 (o 0) vsource dc=1` / `B1 (p 0) bsource v=i(V1)`; `X1 (a) t` | the `i` row's a = DeviceId of `X1.V1` | resolve in the top scope |

`root_test.zig`: the `reads` case for `.bsource` turns true. Probe: `.bsource => false`.

### Step 4: `src/frontend/tests/elab_agree.zig` (heavy): four pairs; `src/tests/lang_deck.zig`: one test

- elab_agree, oracle the legacy path (every bound field, every deck field): the `controlled` twin
  (docs/examples/controlled.sp vs tests/lang/examples/controlled.esp); the four variants plus `table`, `pwl` and a
  subcircuit parameter; pieces; a late `i()`. The decks avoid `**`, `u`, `uramp` and suffixes (decision 9); every
  number is exactly representable. These pairs exercise step 4's Jobs changes (`ids` from `places`, `probed`, the
  piece-only batches).
- lang_deck, `controlled` OP by hand. V1: v(in) = 2. E1: v(e) = 3·2 = 6. G1 (0 g in 0) 1 mS pushes 2 mA into g:
  v(g) = 2. Vsense is 0 V: v(sense) = 2, i(Vsense) = 2/2k = 1 mA into its + terminal. F1 gain 2: 2 mA into f,
  v(f) = 2. H1: v(h) = 500 Ω·1 mA = 0.5. B1: v(b) = 2·2/4 = 1 (div's 1e-32 leaves 4.0 in f64). Tolerance 1e-9
  relative: the only nonlinear unknown is v(b) with v(in) fixed, so the second Newton iterate is exact. Probe: `div`
  lowered as `mul` (v(b) = 16).
- publish_test: one test, the card order of a late `i()` instance (its card and probes after every batch). Probe: no
  second pass.

## 7. Steps

### Step 0: gates

The landed E6c matches section 12 (each fact at its line; the files byte-identical to E6c's staged ones or the
differences listed). The light base counts of hard fact 4. `$Q test file` on a trial file in `src/device` that
imports core, then deleted. STOP on any mismatch.

### Step 1 (E6b-2a): the lowering, its own file

`src/device/bsource_tape.zig` (section 4; rules 2.1, 2.2) and `bsource_tape_test.zig` (T1-T11, D1, M1, O1). Light only.
Commit: `device: bsource_tape lowers core.expr to the bsource opcodes, with pieces (E6b-2a)`.

### Step 2 (E6b-2a): build reads Design.tapes

- `select.zig`: `pins_hidden = 8` on rows 52-55, nothing else.
- `build.zig`: `filter_letters` → `bucket_letters` plus the three rows; drop `assert(design.tapes.len == 0)`; the tape
  asserts of 2.3; `hidden` is 8 for a behavioural batch (line 222); `Links.inner` by the flow unknown's name (line 317)
  and its doc comment; `stage(pass)`; the per-instance binding of 2.3; the cap assertion; `places`.
- `device/root.zig`: export `bsource_tape`. `core/design.zig`: `Tape.param` doc: `.none` for a behavioural output.
- `Jobs.zig`: a `places` buffer passed to `build`, nothing else.
- Tests: device/tests/build.zig two; build_agree three pairs.
Commit: `device: build binds behavioural tapes, the four bsource devices, pieces and late i() (E6b-2a)`.

### Step 3 (E6b-2b): the elaborator writes Design.tapes

`globals.behavioural` (+14); `filters.filter_models` rows 4..7 `bsource`, `bsource_i`, `bsource_d`, `bsource_di`
(indexed 4 + 2·ddt + current, resolved by name) (+4); `template.zig` (`Compiler`, `netOf`, `report` pub;
`instance()` calls `tapes.compile` before keys and checks `port_count` on the shown pins: +8); `tapes.zig` (≈ 165);
`expand.zig` (the pins copy clamps to `@min(n_pins, pins_per)`; a non-source instance's aux width is its hole count,
in `size` and `walk`; the behave column; tapes/ops/consts into the Design: +12); `numbers.zig` (+5); `refs.zig` (`i`
rows → DeviceId, the kinds of 2.4: +22); `root.zig` (`.bsource` reads: +1); `testing.zig` (rows 15..18);
`tapes_test`, `root_test`.
Commit: `elab: bsource expressions become Design.tapes, v() and i() per instance (E6b-2b)`.

### Step 4 (E6b-2b): end to end

`publish.zig`: skip `.none` ids; the rows assert counts the tape instances' rows; a second pass emits the late
instances' cards and probes after every batch, as legacy (+25). `Jobs.zig`: `ids` from `places` and `original_ids`;
`probed` gains `bsource`, `bsource_d`; `prepareLanguage` skips a circuit batch with no design batch (pieces only)
(+12). elab_agree pairs, lang_deck `controlled`, publish_test. The guide rows of 2.5 with their `CHANGELOGS.md` lines
and `docs/using/diagnostics.md` rows.
Commit: `elab: the controlled twin end to end; late i() cards after every batch (E6b-2b)`.

### Totals (projected production lines; tests not counted)

| File | Lines | Part |
|---|---|---|
| `src/device/bsource_tape.zig` (new; one forward pass, the pow guard, a split work list) | ≈ 290 | 2a |
| `src/device/build.zig` (301 → ≈ 388; measured 306 → 333 → 468, lead decision, section 14) | +87, measured +162 | 2a |
| `select.zig`, `device/root.zig`, `design.zig`, `Jobs.zig` (the buffer) | +4 | 2a |
| **E6b-2a** | **≈ 381** | |
| `elab/tapes.zig` (new) | ≈ 165 | 2b |
| `globals` +14, `filters` +4, `template` +8, `expand` +12, `numbers` +5, `refs` +22, `root` +1 | +66 | 2b |
| `publish.zig` +25, `Jobs.zig` +12 | +37 | 2b |
| **E6b-2b** | **≈ 268** | |
| **Total** | **≈ 649: split in two; each part under 600, no further split** | |

`template.zig` sits at 491 of 500 code lines (E6c staged): +8 makes 499. If phase 2 measures it over, the
`instance()` change shrinks to one call, `tapes.instance(c, devices, stmt, &dev, &n_pins)`, and the rest moves into
`tapes.zig`; no new template file.

## 8. What E6b-2 must NOT do

- Move, edit or import the legacy `bsrc_tape.zig` or `net_tape.zig`; the lowering is new and the legacy is its oracle.
- Change `models/bsource.va` or its opcode numbers.
- Assert on any input a deck or a hand Design can reach: refuse it.
- Retry a tape that does not fit with a different cut, or loosen a tolerance to pass a pair.
- Read `hertz`, or lower `mod`, `idiv`, `int` or a circuit-reading distribution silently.
- Change what `espice` runs by default.

## 9. Integration, and facts only a run settles

- The Model bytes of every tape instance equal legacy's (build_agree `expectSameRows`).
- `flowZ28pZ2cnZ29` on every `i()` target kind (the review read it in another worktree's generated models);
  **[measure]** on this tree; STOP if a kind lacks it.
- Readers of `pins_shown`/`pins_per` (review, "Confirmed"): none assumes 0 hidden for `b`; re-grep after step 2.
- Whether the language lexes a dot inside a net name: if it does not, the dotted check of 2.4 is "a dotted name"
  **[measure]**.

## 10. Decisions taken here

1. `table` → 37 with its width; `pwl` → 38.
2. `u` → (sgn(x) + 1)·0.5: 0.5 at 0 (lead).
3. `hertz` in a bsource is refused, `not_expressible` (lead).
4. `pow_real`: an integer 0..255 → `powi`; an even integer outside → `powc`; an odd integer outside → `pwr`; a
   fraction → `powc` behind the NaN guard unless x is provably ≥ 0; a non-constant exponent → `pow` only on a provably
   ≥ 0 base (`abs`, `sqrt`, `exp`, a `num` ≥ 0), else refused (lead, review findings 2 and 9).
5. `m=` on a `v=` output is refused, as legacy.
6. `mod`, `idiv`, `int`: refused (lead).
7. A distribution: pure → a hole at its nominal; reading the circuit → refused. (Revision 1's decision 7, `limit` as
   a clamp, is withdrawn: `limit(nom, abs)` is a distribution.)
8. Pieces are instances with card "", no tag, never counted in n_devices, as legacy.
9. Agreement decks avoid `**`, `u`, `uramp` (legacy's text macros and \|x\|^y give other bytes).
10. A `_d` main whose every `ddt` moved into pieces keeps `bsource_d` (legacy makes it plain). Rare; recorded.
11. Batches come in catalog row order `bsource`, `bsource_d`, `bsource_di`, `bsource_i` (select.zig alphabetical);
    legacy's card order differs when variants interleave. The differential decks keep batch order.
12. Ordering between late B's across batches: the new path accepts some decks legacy refuses (a B reading another
    late B's branch). Recorded, not tested against legacy.
13. `v()` of an unconnected plain name creates a node (lead decision 5); a dotted name the scope does not hold is
    `unknown_node`.
14. Live values in holes: E11 owns `numbers.eval`'s `!live` assert when a swept parameter reaches a bsource hole.
15. `i()` of `vcvs_pole`, a vbic `xf2`, `txl` or CPL: `wrong_kind` here, where legacy's probe list has them. The
    language makes no `vcvs_pole` (pole runs on `vcvs_laplace`); the others are out of scope. Recorded.

## 11. Lead answers, and the translator

Revision 1's questions are answered: (1) `u(0)` = 0.5, fix the guide; (2) `hertz` refused; (3) the pow rule as
decision 4; (4) the split accepted; (5) create the node, refuse a dotted name; (6) `int`, `mod`, `idiv` refused. No
open questions remain.

### For the translator (SPRack)

- ngspice `x**y`, `x^y`, `pow(x, y)` in a B source → `abs(x)**y`.
- E/G `TABLE` → the `table(x, points=[...])` form.
- B `u(x)`, `uramp(x)` → the language's functions (same values; other bytes).
- A dotted `v(x1.out)` → a net the subcircuit brings out through a port.

## 12. Facts relied on (81c4e0f plus E6c's staged files; recheck when E6c lands)

- `core.expr`: `Code` as in 2.1; `Op` 12 B (expr.zig:386); `limit` binary, `draws` (:139-140, :305); `pwl` odd
  argc ≥ 5, `table` even argc ≥ 6 (:430-431); `apply` (:561-629): `u` 0.5 at 0, `u2`, `pow_real` = `std.math.pow`
  (:578), `log10` `@log10` (:593), `tan` `@tan` (:599), `nint` half-even; `eval` gives NaN for `pwl`, `table`, `ddt`.
- `core.design.Tape{batch u32, instance u32, param ParamId, ops Span}` (20 B); `DeviceId` `enum(u32)` with `.none`.
- `models/bsource.va`: lines 16-25 the opcodes; 69-79 the modules and ports p, n, c0..c7; 82-83 d0..d3; 91-96
  `n_ops from [0:64]` and the arrays; 117-262 the interpreter (`sel` 129-132, `pow` 146, `pwr` 157, `powi` 169-175,
  `powc` 176, `log10` 183, `tan` 205).
- `src/device/build.zig` (E6c landed, 777f205): :86 `filter_letters`; :135 the `tapes.len == 0` assert; :222 `hidden`;
  :224 the pins assert; :325 `inner` (staged :317); :447-457 `bucket()` (staged :439-449; `bucketFirst` :439-443).
- `src/device/select.zig` :52-55 the four bsource rows, only `bsource` with a letter; descriptor.zig:303 refuses two
  rows with one letter. `binder.Card.lists` (binder.zig:98).
- `template.zig` (E6c staged): :113 `n_pins: u16`; :346-355 the pin count and its `port_count` check; :395-406
  `netOf`; :413-421 `c.key`.
- Legacy: `bsrc_tape.zig` (520 lines; the cited lines hold) :51 `store`'s asserts, :106-157 `Code`, :348 `op_b`, :410-462 `table`;
  `net_tape.zig` :65-72 the cut loop; `net_card.zig` :187; `net_branches.zig` :110-131; `reader_behavioural.zig`
  :107-122, :166.
- `globals.Scope.value` refuses circuit reads; `numbers.eval` asserts `!live`; keys ≥ `sources.aux_base` go to `aux`.
- Jobs `prepareLanguage` asserts `circuit.batches.len == design.batches.len`; `probed` finds the branch by name.
- `publish` asserts `b.rows.len == db.count() * n_u`.
- `device.build` callers: Jobs.zig:249, build_agree.zig:206, device/tests/build.zig (87, 137, 169, 192, 222, OOM).
- Lines (E6c staged): template 491, expand 393, numbers 189, publish 220, refs 122, filters 75, root 111,
  sources 164, globals 191, build.zig 301 (landed: numbers 190, build.zig 306; the rest as staged).

## 13. Stop rules

STOP and message the spec author when: a fact of section 12 moved and its line no longer means the same; a heavy pair
differs from legacy in a Model byte; D1 fails on a code outside its exclusion list (the transcription or the lowering is
wrong; neither is loosened); a file passes 500 code lines; a probe stays GREEN; a step's projection is exceeded by
more than 20%.

## 14. Phase 2 record

Phase 2 must measure, and record here:

- Every staged file compiles (`$Q check device`, `frontend-Jobs`, `tests-espice`, `main`, `tools-prepdump`).
- RED then GREEN counts per test file; each mutation probe of section 6 run once and RED.
- `handoff/bin/loc` per file, against section 7's totals; `template.zig`'s count.
- The readers of `pins_shown`; the dot in net names (section 9).
- The heavy runs: `utest device`, `frontend-Jobs`, `tests-espice` totals lines.
- The Model bytes of every tape instance equal legacy's in build_agree pairs A-C.
- `flowZ28pZ2cnZ29` on every `i()` target kind.
- The hashes of E6c's landed files that this spec builds on.

### Measured (E6b-2a phase 2, 2026-12-03, on 724f9ca = 777f205 + this spec)

Toolchain `zigq` (0.18.0-dev.349), `-Doptimize=Debug -Dgpu=false -Dcuda-arch=none -Dhip-arch=none`, through
`handoff/bin/q`. Full logs: `/home/user/e6b2a-logs/` (outside the tree). Staged files: `handoff/spec/E6b2/step1`
(`bsource_tape.zig`, `bsource_tape_test.zig`, `device/root.zig`) and `handoff/spec/E6b2/step2` (`build.zig`,
`select.zig`, `core/design.zig`, `Jobs.zig`, `device/tests/build.zig`, `frontend/tests/build_agree.zig`).

**Verdict: STOP before step 2** (section 13, "a step's projection is exceeded by more than 20%"): `build.zig` measures
306 → 462 production lines, +156 against the projected +87 (+79%); step 2 as a whole +158 against +91. Step 1 is within
its projection (336 against ≈ 290, +16%) and every other rule holds. The excess is `bindTape` (≈ 50 lines): a
behavioural instance binds through the binder like `stage`'s instances but with its own Card (n_ops as a number
write, four `Card.lists`), its own nodes (out rows, probes, collapse) and the piece/main split; `stage` has the same
skeleton but its sensor, port and coupling branches. Options for the author: raise the projection (the code is what
2.3 describes, no speculative part), or factor the bind/collapse/proto_add tail of `stage` and `bindTape` into one
helper (estimated −25, still ≈ +130).

**Lead decision after the STOP (2026-12-03): factor first, then raise the projection to the measured size.** The
helper is the factored second instance (AGENTS.md: "factor at the second real instance"): `Slot` (one instance's
scratch: Model, Instance, rows, aliases) and `add` (bind, refusal, collapse, internal rows, card count, proto_add)
landed alone as a behaviour-preserving commit, 5a9ff14: build.zig 306 → 333; its oracle the unchanged runs, device 59,
frontend-Jobs 145, tests-espice 286 pass 6 skip, light 681 (cached: no light root reads build.zig). Step 2 re-staged on
it: build.zig 333 → 468 (+135; from the E6c base 306, +162 for both). The helper did not shrink the total: it moved
`stage`'s tail into `add` (+27 for `Slot` and `add`'s contracts), and `bindTape` lost its own copy (−15). The residual
excess over +87 is `bindTape`'s own Card (the `n_ops` number write, the three `u8` arrays widened to f64 for four
`Card.lists`) and nodes (out rows, probes), with `stageTape`'s keying of `v` and `i` rows: what 2.3 describes, no
speculative part. **New projection, the measured size: refactor +27, step 2 +135 in build.zig, +2 elsewhere.**
Re-staged step 2, measured again: `zigq build check` 0 (149 steps); utest device 61; frontend-Jobs 148; tests-espice
286 pass, 6 skip; light 681; fmt and style clean. Probes rerun, each RED: pieces after the main (60/61, places `[0, 2]`),
lowering error swallowed (ABRT, `places` assert), `op_b` unwritten (146/148, A and B), no late pass (147/148, C
refused), `Links.inner` = E6c's line (147/148, C).

Step 0 (gates):
- Section 12 rechecked on the landed tree; moved lines fixed in place: build.zig `inner` :325, `bucket()` :447-457
  (`bucketFirst` :439-443); the other cited lines hold (expr.zig :139-140, :305, :386, :430-431, :561, :578, :593,
  :599; select.zig :52-55; descriptor.zig :303; binder.zig :98; template :113, :346-355, :395-406, :413-421; net_tape
  :65-72; net_card :187; net_branches :110-131; bsrc_tape :51, :106-157, :348, :410-462, though the file is 520
  lines, not 390). Callers of `device.build`: Jobs.zig:249, build_agree.zig:206, device/tests/build.zig 87, 137,
  169, 192, 222, OOM: as written.
- Lines of the landed files: build.zig 306, numbers 190; template 491, expand 393, publish 220, refs 122, filters 75,
  root 111, sources 164, globals 191 as staged.
- Landed E6c files byte-identical to E6c's staged step2/step3 except `Jobs.zig` (the merge's lines). Blobs at
  777f205: build.zig 52f9a9131790, select.zig db0ddc8ff76e, Jobs.zig 806840906e07, template.zig 6989bd99777c,
  expand.zig 7656298bf133, publish.zig 089405a1a1a2, refs.zig 5faa6e95bef6.
- `q test file` on a trial file in `src/device` importing core: exit 0, 1 test.
- Light base (`-Dtest-roots=core,elab,esp,lang,catalog`): exit 0; lang 263, esp 99, elab 89, core 162, catalog 68
  (681). Heavy bases (E6c record, c653dea): device 45, frontend-Jobs 145, tests-espice 286 pass, 6 skip (292); hard
  fact 4's 135 and 262 were pre-merge counts (corrected there).

Step 1 (`q test file src/device/bsource_tape_test.zig`, 14 tests: T1-T11, D1, M1, O1):
- RED (`lower` refuses everything): exit 1, 2 passed, 12 failed (T9, T11 pass: they expect the refusal).
- GREEN: exit 0, all 14 passed. `zig fmt --check` 0, `check_style.py` 0.
- Probes, each run once on the final file, every one RED (failed tests; logs `probes/*-final.log`):
  | Probe | Red |
  |---|---|
  | `tan` and `atan` swapped (T1) | T1, D1 (12/2) |
  | `abs` before `powi` (T2) | T2, D1 |
  | −3 to `powc` (T2, D1) | T2, D1 (D1 at x = −2, e = −3: 0.125 vs −0.125) |
  | no guard (T2) | T2, D1 |
  | `num 1` as `num 0` in `u` (T3) | T3, D1 |
  | width written 0 (T4) | T4, T7 |
  | ascending check dropped (T5) | T5 |
  | a non-constant point as `NotAscending` (T5) | T5 |
  | `fits` ignores probes (T6) | T6, ABRT (`cut` finds no candidate: its `best` assert) |
  | split at k = m/2 (T7) | T7 |
  | tie to the latest (T7) | T7 |
  | every slot 0 (T8) | T8 |
  | `int` to `floor` (T9) | T9 |
  | `vd`'s `b` dropped (T10) | first run D1 only: T10 stayed green (the dropped b reads key 0, a second distinct key, so c1 again). T10 now also checks the probe keys `[10, 11]`; rerun: T10, D1 (12/2) |
  | assert for the program cap (T11) | T11, ABRT |
  | `limit` lowered as `max` (finding 1) | T9, D1 |
  | `replace` keeps the subtree's first row (M1) | T6, ABRT (`measure`'s stack assert) before M1 runs |
  | no `errdefer` in `lower` (O1) | O1, and the refusal tests leak (T2, T5, T9, T11, D1) |
- Lines (`handoff/bin/loc`): bsource_tape.zig 336 production (projected ≈ 290, +16%), bsource_tape_test.zig 532 test.

Step 2:
- `q check device` 0, `q check frontend-Jobs` 0, `zigq build check` (every root, 149 steps) 0.
- `utest device`: exit 0, 61 passed (45 + 14 of bsource_tape_test + 2 new).
- `utest frontend-Jobs`: exit 0, 148 passed (145 + pairs A, B, C).
- `utest tests-espice`: exit 0, 286 pass, 6 skip (292): unchanged.
- Light roots: exit 0, 681 (unchanged; catalog sees `pins_hidden = 8` and stays green).
- The Model bytes of every tape instance equal legacy's in pairs A-C (`expectSameRows` over every scalar field of
  the catalog table, the given bits and every parameter's bits, pieces included): green; PJ1 shows the check reaches
  the tape arrays (`bsource_i[0].op_b[0]: legacy and build differ`).
- Probes, each run once, RED:
  | Probe | Run | Result |
  |---|---|---|
  | PD1 pieces bound after the main | utest device | 60/61: places `[0, 2]` against `[1, 2]` |
  | PD2 lowering error swallowed | utest device | 60/61, ABRT: `build`'s `places` assert (B2 never placed) before the test's refusal check |
  | PJ1 `op_b` not written | utest frontend-Jobs | 146/148: A (`bsource_i[0].op_b[0]`) and B (`bsource[2].op_b[1]`) |
  | PJ2 no second pass (late tapes staged early) | utest frontend-Jobs | 147/148: C `error.Refused` |
  | PJ3 `Links.inner` = E6c's `nodes[d.num_ports]` | utest frontend-Jobs | 147/148: C's rows differ at index 9 |
  Run as three probes, not one combined run: with PJ2 applied C is refused and PJ3 cannot show. PJ3 written without
  E6c's `n_u > num_ports` guard crashes 17 tests (index out of bounds on a resistor), so the probe is E6c's line.
- Lines: build.zig 306 → 462 (+156; projected +87), root.zig 19 → 20, Jobs.zig 360 → 361, select.zig and design.zig
  0 (a field value, a doc line); device/tests/build.zig test 130 → 249, build_agree.zig 217 → 344.
- `pins_shown` / `pins_per` readers, re-grepped: binder.zig:201, :404 (the Card's pin count, via `build`);
  template.zig:355 and expand.zig:485 (the elaborator, no bsource statement until E6b-2b, then 2 shown is what 2.4
  wants); `Descriptor.pins` (tests only); build.zig. None assumes 0 hidden for `b`.
- The dot in net names (section 9): the lexer's word characters include `.` (lexer.zig:198), so `v(x1.out)` reads
  one name; 2.4's dotted check is "a name with a dot".
- `flowZ28pZ2cnZ29` per `i()` target kind, from the generated models in `.zig-cache/o/*/<model>.zig`: vsource
  unknown 2, inductor 2, vcvs 4, ccvs 5 (its sense `flowZ28cpZ2ccnZ29` is 4, the first internal, which is why E6c's
  `nodes[num_ports]` reads the wrong row), vcvs_laplace 4, vcvs_delay 4, bsource 10, bsource_d 14 (after d0..d3);
  bsource_i and bsource_di have none (current outputs; `i()` of them is refused by 2.4).

Corrections to the spec, each derived:
1. Staged path `handoff/spec/E6b2/step1..2` (lead), not `$SPEC/E6b2a/`.
2. Section 12 line moves (above) and hard fact 4's heavy counts.
3. `Range.ddt` dropped: a piece's device follows from `tapeOf`'s `n_ddt`, so the range need not carry it; `ddt` slots
   are numbered in `tapeOf` (written order within the range), the program's `ddt` rows carry no slot. Legacy numbers
   per tape as well (bsrc_tape.zig `tapeOf`), so the bytes agree.
4. The cap check in `lower` runs after each non-`num` row and at the end: a table's points arrive as a run of `num`
   rows that `points` then folds, so checking on a `num` would refuse tables the fold makes small.
5. No `n_ops` range assertion against the descriptor: the parameter table carries no range for `n_ops`; `tapeOf`
   asserts `n_ops ≤ cap.ops` and the comptime block asserts the array spans (64, 64, 64, 32) and `num_ports == 10`,
   `pins_shown == 2` for the four variants.
6. D1 excludes `pow_abs`/`pow_real` at x = −0 with a negative odd integer exponent: bsource.va's `|x|` keeps the sign of
   −0 (`abs` at :146 and :178 is `x < 0 ? −x : x`, so −0 stays −0), and (−0)^−1 = −inf, where `std.math.pow(|−0|, −1)`
   = +inf. A deliberate bsource behaviour, as the other exclusions; recorded in the test's comment. No other D1 case
   failed; the subnormal underflow concern for `powi` did not occur with seed 0x6b2.
7. `bsource_tape_test.zig` is imported in `device/root.zig`'s test block: without it no gate runs the light file but
   `q test file`; `utest device` then counts 45 + 14 + 2 = 61. Staged in step 1 with the export.
8. `powerKind`: ±inf lowers to `powc`. `@mod(inf, 2)` is NaN, so the parity rule cannot class it; and |x|^e =
   `std.math.pow(x, e)` for e = ±inf at every x (IEEE pow: |x| > 1 gives inf/0, |x| < 1 gives 0/inf, |x| = 1 gives 1,
   whatever the sign of x), so `powc` is exact.
9. build_agree's decks: the spec's nodes `[0 a b c d e]` hold for A; B needs `0 n1..n9 o t`, C `0 a o2 o p` (bucket
   order v, h, b). B's E card is `E1 t 0 TABLE {v(n1)} = (0,0) … (15,15)`, written into the Design as `table` with
   width 0.1 on a `bsource` row.
10. A test-only finding: the self-hosted backend (`-fno-llvm`) of 0.18.0-dev.349 crashed (SEGV) compiling a
    `comptime` block that built the 16-pair table as an anonymous struct of arrays, and again on a probe that left a
    local unused (instead of reporting the error). The staged test builds the table at run time.

### Measured (E6b-2b phase 2, 2026-12-03, on 6f64f5b = E6b-2a landed)

Same toolchain, flags and log directory as E6b-2a. Staged files: `handoff/spec/E6b2/step3` (`elab/tapes.zig`,
`tapes_test.zig`, `globals`, `filters`, `template`, `expand`, `refs`, `root`, `testing`, `root_test`, `refs_test`,
`elab_tests.zig`) and `handoff/spec/E6b2/step4` (`elab/publish.zig`, `publish_test.zig`, `Jobs.zig`,
`tests/elab_agree.zig`, `tests/lang_deck.zig`, `docs/using/language.md`, `docs/using/diagnostics.md`,
`CHANGELOGS.md`). **Verdict: no STOP.** Every probe RED, every gate green, each step within its projection.

Step 0 (gates): the E6b-2a commits are the base; the light base 681 and the heavy bases (frontend-Jobs 148,
tests-espice 286 pass, 6 skip) are E6b-2a's last measured runs. `template.zig` 491, `expand` 393, `refs` 122,
`filters` 75, `root` 111, `globals` 191, `numbers` 190, `publish` 220, `Jobs` 361 at the base, as section 7 says.

Step 3 (`q test file src/frontend/elab_tests.zig`, `-Dtest-roots=elab`):
- GREEN: elab 95/95 (89 + E1-E7 in six tests + the root_test case; refs_test's case changed, not added).
- `zigq build check` 0 (149/149); light 687 (lang 263, esp 99, elab 95, core 162, catalog 68); frontend-Jobs 148;
  tests-espice 286 pass, 6 skip; `zig fmt --check` and `check_style.py` 0 on every touched file.
- Probes, each run once, RED (logs `probes/S3-*.log`):
  | Probe | Result |
  |---|---|
  | E1 hole consts not filled (NaN) | 93/95: E1, E6 |
  | E2 table b = 2n | ABRT in refs_test (`argsOk` refuses, the refs test's `unreachable`) |
  | E3 one-point rule dropped | 94/95: E2, E3 |
  | E4 ddt and current swapped | 94/95: E4 |
  | E4 keys resolved before the row | 94/95: E4 |
  | E5 `i()` of a resistor accepted | 94/95: E5 |
  | E5 no dotted check | 94/95: E5 |
  | E6 `temper` pure | 94/95: E6 |
  | E7 `i()` resolved in the top scope | 94/95: E7 |
  | root `.bsource => false` | 89/95: root_test's case, the four refs_test filter tests (their bsource decks go unread), E1 |
- Lines (`handoff/bin/loc`): tapes.zig 196 (≈ 165, +19%), globals +15 (+14), filters +3 (+4), template +8 (+8: 499),
  expand +11 (+12), numbers 0 (+5), refs +21 (+22), root −1 (+1). Step 3: +253 against +231 (+9.5%).

Step 4:
- `zigq build check` 0 (149/149); light 688 (elab 96: + publish_test); frontend-Jobs 152 (148 + the four pairs,
  each equal to legacy over every bound field and deck field); tests-espice 287 pass, 6 skip (+ lang_deck
  `controlled`: v(in) 2, v(e) 6, v(g) 2, v(sense) 2, i(vsense) 1 mA, v(f) 2, v(h) 0.5, v(b) 1 at 1e-9 relative).
- Probes, RED (logs `probes/S4-*.log`):
  | Probe | Run | Result |
  |---|---|---|
  | publish: no second pass | elab | 95/96: publish_test's late card order |
  | `div` lowered as `mul` | tests-espice | 286/287: lang_deck `controlled`, v(b) = 16 against 1 |
  | `probed` without `bsource`, `bsource_d` | frontend-Jobs | 148/152: all four pairs |
  | `ids` ignore `places` (pieces not skipped) | frontend-Jobs | 151/152, ABRT: the pieces pair, index out of bounds |
- Lines: publish.zig 220 → 231 (+11; projected +25), Jobs.zig 361 → 381 (+20; projected +12). Step 4: +31 against
  +37. E6b-2b: +284 against ≈ 268 (+6%). Tests: tapes_test 153, elab_agree 376 → 544, publish_test 282 → 312,
  lang_deck 203 → 239, testing.zig 73 → 83, root_test 178 → 179, refs_test 196 → 195.

Corrections to the spec, each derived:
1. Staged path `handoff/spec/E6b2/step3..4` (as E6b-2a), not `$SPEC/E6b2b/`.
2. Section 4's `emit` and `fill` signatures: `emit(x: *expand.Expander, m: u32, k: u32, b: Behave, controls: []const
   NodeId)` (batch and instance are the walk's, the controls the instance's ports after its shown pins) and `fill(x:
   *expand.Expander, batches: []const Batch) void` (the aux values and the batch remap live on the Expander; the design
   is built after it).
3. The behave link is a `TInst.behave` column (`rows.none` for a non-behavioural instance) into `Templates.behave`, not
   a lookup by statement: the walk reads it per instance with no search.
4. `refs_test.zig` edited, outside step 3's list: its "a table or an expression is not read yet" case now expects
   them read (`unread == none`); `elab_tests.zig` imports `tapes_test.zig`. Without both the gate cannot pass.
5. `testing.zig` row 15 `bsource` carries its `name`, rows 16-18 a `name` with primitive "": `kindOf` reads the name
   when there is one, so the fakes resolve the rows by name as the catalog does.
6. `template.zig` lands at 499 with destructuring assignments (`dev, n_pins = …`); the fallback of section 7 (one call
   into tapes.zig) was not needed.
7. The dot in names: the word characters are at lexer.zig:351 (section 14's E6b-2a record says :198).
8. `numbers.zig` needed no change: the hole keys use `sources.aux_base + h`, which `numbers.eval` already evaluates
   per instance.
9. A bug E6 caught on the first green attempt: `Behave.skeleton.len` was the whole value's length, not the skeleton's
   (ABRT on the temper deck). Fixed before GREEN.
10. diagnostics.md: the E5003 and E5016 rows of 2.5 cannot land. The page's language section must list exactly
    lang/diag.zig's catalogue (src/frontend/tests/lang.zig:203, an oracle), which has no 5xxx codes, and the page has
    no elaboration section. language.md cites both codes; E4003's row gains the behavioural refusals.
11. `Jobs.zig` +20 against +12: `idsOf` (inverting `places` through `original_ids`, the pieces as `rows.none`) is a
    function of its own with its contracts; within step 4's total.
12. A test-time fact: `pgrep -f 'bin/zig'` matches the waiting shell's own command line; the wait scripts use
    `pgrep -x zig|maker|configurer`.

## 15. Review findings applied (E6b2-review.md, 24f52eb)

| # | Change |
|---|---|
| 1 | The `limit` clamp row and decision 7 deleted; distributions: hole if pure, refused if circuit-reading; the lowering is one forward pass with look-back (2.1). |
| 2 | Constant exponents by parity, plus a sign-correct guard for fractions (2.1, T2, decision 4); the guard derived in 2.1. |
| 3 | `bucket_letters` in build.zig; select.zig changes `pins_hidden` only (plan correction 3, step 2). |
| 4 | Probe now `op_b` not written; "in that order" dropped: writes commute (2.3). |
| 5 | Circuit-reading distributions and the program cap are refused, not asserted; O1 allocation-failure test (2.1, 2.4, T9, T11, O1). |
| 6 | `interp`, D1 (differential) and M1 (metamorphic); findings 1 and 2 are D1's probes. Tolerance argued (below). |
| 7 | Catalog batch order: pair A's sentence, decision 11, fake rows 15..18. |
| 8 | Pair C probe on `Links.inner` (`nodes[d.num_ports]`). |
| 9 | A `num` ≥ 0 base accepted; T2 `2**v10`. |
| 10 | Section 4 verbatim: `Behave` defined, `Form` dropped (`compile` takes `prims.Bsource`), `behavioural`'s parameters. |
| 11 | T7 written out: cut [3, 5), the main, its consts and probes. |
| 12 | No recursion; the split a work list, depth ≤ 32; the cut loop bounded by `len + 1`. |
| 13 | Non-constant point → `NotExpressible`; descending → `NotAscending` (T5). |
| 14 | Device row chosen before keys; E4's `tc2` case. |
| 15 | The guide's five rows (2.5) with CHANGELOGS and diagnostics rows; step 4 owns those files. |
| 16 | Op 12 B; `Prog` AoS, 12 B asserted; `Tape` operands `u8`. |
| 17 | Cap assertion against the descriptor; the write mechanism named (number write + `Card.lists`). |
| 18 | E3's probe. |
| 19 | T1 includes `select`; expectations as integer literals. |
| 20 | Totals agree (header and table); bsource.va line citations fixed. |
| 21 | Dotted name → `unknown_node`; E5 case (lead: refuse). |
| 22 | Control-count bound, `out_of_range`. |
| 23 | Decision 14. |
| 24 | Jobs' `ids`, `probed` and piece skip moved to step 4, exercised by elab_agree; step 2 keeps only the buffer `build` now takes. |

### Disagreements with the review

- **Finding 6, "bitwise".** D1 cannot be bitwise: bsource.va computes three ops differently from `core.expr.apply`:
  `tan` is `sin(a) / cos(a)` (bsource.va:205) against `@tan` (expr.zig:599); `log10` is `ln(a) * 0.4342944819032518`
  (:183) against `@log10` (:593); `powi` multiplies e − 1 times (:169-175) against `std.math.pow` (:578). Each differs
  by rounding only, so the tolerance is 1e-12 relative, from the worst (254 roundings ≈ 2.8e-14). M1 stays bitwise
  (same ops, same order).
- **Finding 2, "powc may stay" for a fractional exponent.** The lead asked for sign-correct, so it does not stay bare:
  `powc` gives \|x\|^e for x < 0 where `core.expr` gives NaN. The guard makes them agree in value; D1 checks it at
  x = −2, −0.5 with e = 2.5, −0.5.
