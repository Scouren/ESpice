# Spec E6b-2: behavioural tapes (`bsource v=` / `i=` expressions, `table`, `i()` probes, the `controlled` twin)

Read `RULES.md` in this directory first, then all of this file. Zig is 0.18.0-dev.349.

**Status: PHASE 1, design only.** Nothing in this file has been compiled or run: the author ran no Zig (the
machine's one build slot was another agent's). Every count marked **[measure]** is phase 2's (section 14). No
staged files: the shapes are given verbatim in section 4 and the algorithms in section 2; phase 2 writes the staged
files at `$SPEC/E6b2a/step1..2` and `$SPEC/E6b2b/step3..4` once it can compile them.

- **Section.** E6b-2 of `E-elaborator-plan.md` part 4, as E6b-1's section 12 and TODO.md Part A item 3 hand it over.
- **Split.** The projection is about 625 production lines (section 7, totals), over the 600 line. So it ships as two
  sections, each its own branch and pull request:
  - **E6b-2a, the device side (≈ 385 lines):** a new lowering `src/device/bsource_tape.zig` from `core.expr` to the
    bsource opcodes with control pins and pieces, and `device.build` reading `Design.tapes`. Its oracle is the
    legacy path on hand-written Designs (build_agree): no elaborator change.
  - **E6b-2b, the elaborator (≈ 240 lines):** a `bsource` expression becomes a `Design.tapes` row, `v()` and `i()`
    resolve per instance, the device among four, `table`, Jobs and publish, and the `controlled` twin end to end.
  - The cut is between steps 2 and 3: E6b-2b reads only E6b-2a's public surface (section 4), which 2a's tests fix.
- **Base.** `dev/netlist-language` at 81c4e0f with **E6c landed** (not landed at 81c4e0f: its staged files are in
  `$SPEC/E6c/step1..3`). This design was made on 81c4e0f with E6c's staged files laid over it. When E6c lands, the
  implementer's step 0 rechecks every fact in section 12 against the landed tree.
- **Files owned.**
  - E6b-2a step 1: create `src/device/bsource_tape.zig`, `src/device/bsource_tape_test.zig`.
  - E6b-2a step 2: replace `src/device/build.zig`, `src/device/select.zig` (four rows), `src/device/root.zig` (one
    export), `src/core/design.zig` (one doc comment), `src/frontend/Jobs.zig` (the `places` buffer and the ids),
    `src/device/tests/build.zig`, `src/frontend/tests/build_agree.zig`.
  - E6b-2b step 3: replace `src/frontend/elab/{globals,filters,template,expand,numbers,refs,root,testing,root_test}.zig`,
    `src/frontend/elab_tests.zig`; create `src/frontend/elab/tapes.zig`, `src/frontend/elab/tapes_test.zig`.
  - E6b-2b step 4: replace `src/frontend/elab/publish.zig`, `src/frontend/elab/publish_test.zig`,
    `src/frontend/Jobs.zig`, `src/frontend/tests/elab_agree.zig`, `src/tests/lang_deck.zig`, `docs/using/language.md`
    (the rows of section 1, if the lead takes them).
  - Nothing else: no `models/*.va`, no legacy `Netlist/` or `Circuit/` file (the legacy `bsrc_tape.zig` and
    `net_tape.zig` do NOT move and are not edited), no diagnostic code, no `build.zig` of the build system, no CI.
- **What `espice` runs by default does not change.** Only `Options.language`, the tests and `prepdump --lang` take
  the language path.

## The first questions, answered

1. **Scope.** A `bsource` whose `v=` or `i=` is an expression (not `laplace`, `pole`, `delay`: those are E6b-1's
   filters): its tape in `Design.tapes`, its `v(node)` rows as `NodeId`s and `i(name)` rows as `DeviceId`s resolved
   in the instance's own scope, the device among `bsource`, `bsource_i`, `bsource_d`, `bsource_di` by output and
   `ddt`, the lowering to the opcodes of `models/bsource.va` with control pins and pieces, `table` and `pwl`,
   `pins_hidden = 8` on the four rows, P4's `tapes.len == 0` assert dropped, and the `controlled` twin end to end.
   Not here: `hertz` in a bsource (refused, decision 3), `mod`, `idiv`, `int` (refused, decision 6), the E/G `TABLE`
   of the legacy reader (the translator writes the `table` form), any analysis.
2. **Data.** One `Tape` row per behavioural instance (an existing table). Its ops are `core.expr` rows; a `v` row's
   `a`/`b` are `NodeId`s, an `i` row's `a` a `DeviceId`. No new column on `Design`. One new out column of
   `device.build`, `places: []u32` per device (its ordinal in its frozen prototype; section 3).
3. **The oracles, named before the code.**
   - `models/bsource.va`'s header (the opcode table and its semantics) and the legacy algorithm of
     `src/frontend/Circuit/bsrc_tape.zig` (`fits`, `cut`, `tapeOf`, `emitTable`) by hand: bsource_tape_test.
   - The legacy path, every bound field and every deck field, on hand-written Designs (build_agree, 2a) and on
     language decks (elab_agree, 2b).
   - docs/using/language.md "Behavioural sources" and "Names", by hand: tapes_test.
   - An operating point by hand: lang_deck's `controlled` twin.
   - The scalar `W == 1` instantiation of `numbers.eval` for the hole values (no new lane axis, section 5).
4. **SIMD.** No new lane axis. The holes are evaluated by `numbers.eval` over slots with lanes, as every key is.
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
4. Base counts: E6c's finals (its section 14): elab_tests 89, core 162, esp 99, `utest device` 45, `utest
   frontend-Jobs` 135, `utest tests-espice` 262 pass, 6 skip (268). **[measure]** on the landed E6c.
5. `bsource_tape_test.zig` imports `bsource_tape.zig` beside it and `core` only, so `$Q test file` runs it
   (SPEC-FORMAT.md: the file's directory is the module root, no `../`). `bsource_tape.zig` therefore imports std
   and core only. **[measure]** step 0: `$Q test file` on a two-line trial file in `src/device` that imports core.

## 1. Plan corrections

1. **`table` is opcode 37, not pwlx.** TODO says "`table` as a pwlx tape". The guide's `table` row (smoothed over a
   tenth, ends held) is bsource.va's 37 (`pwl`, a = the block, b = its point count, consts[a] = the corner width,
   then the pairs) with width 0.1, as the legacy E/G TABLE gives (`TABLE(x, 0.1, pairs)`). The language's `pwl(x,
   x0, y0, ...)` (odd argc ≥ 5, end segments extended) is 38, pwlx, width 0, as the legacy B `pwl(` with an odd count.
2. **`pins_hidden = 8` on all four rows,** not only `bsource`: `bsource_i`, `_d`, `_di` have the same ports p, n,
   c0..c7. A 2-node bsource shows 2 and hides 8.
3. **`Links.inner` is the branch row of a bsource,** found by the unknown name `flowZ28pZ2cnZ29`, as Jobs `probed`
   finds it today; `bsource_d`'s internal unknowns are d0..d3 first, so "the first internal unknown" is wrong there.
4. **The ~300 device-owned lines** are one file, `src/device/bsource_tape.zig` (≈ 300), with std and core only, so its
   light test runs in a second.
5. **Pieces are counted with card "".** A piece is an instance the netlist did not write; legacy counts it with card ""
   and its n_devices never includes it. The language path does the same (decision 8).

## 2. The rules

### 2.1 Lowering (`bsource_tape.zig` `lower`)

Input: one tape's `core.expr` rows and constants, with every `v` row's `a`/`b` already a probe key (`u32`: a matrix
row number, given by build; `b = core.expr.none` single-ended) and no `i` row (build turned it into a `v` of the
branch row). The walk is recursive over subtrees (`core.expr.subtreeStart`), bounded by `cap.ops`, so an argument may
be emitted out of its written order.

| core.expr | bsource ops |
|---|---|
| `num` | `num` a = new const |
| `v` a, b = none | `v` a = key (control assigned by `tapeOf`) |
| `v` a, b | `vd` a, b = keys |
| `time`, `temper` | 35, 36 |
| `neg not add sub mul div lt le gt ge eq ne land lor select sqrt exp ln log10 abs floor ceil sin cos tan atan tanh sinh cosh asin acos asinh acosh atanh sgn nint min max ddt` | 3 4 5 6 7 8 12 14 13 15 16 17 18 19 20 21 25 26 27 22 33 34 28 29 30 31 32 44 42 45 46 47 48 49 41 39 23 24 40 (ddt: a = its slot, numbered in written order) |
| `sqr` | `powi` a = 2 |
| `pow_real` x, e: e a constant integer 0..255 | `powi` a = e (no `abs`: real power; legacy's `abs` is ngspice's \|x\|^k) |
| `pow_real` x, e: any other constant e | `powc` a = const index of e |
| `pow_real` x, e: e not constant | `pow` (11, \|x\|^e) only if x's last row is `abs`, `sqrt` or `exp` (x ≥ 0, so \|x\| = x); else `NotExpressible` (decision 4) |
| `pow_abs` | `pow` 11 |
| `pow_sgn` (`pwr`) | `pwr` 43 |
| `u` x | x, `sgn`, `num 1`, `add`, `num 0.5`, `mul` (0, 0.5, 1 below, at, above 0) |
| `uramp` x | x, `num 0`, `max` |
| `u2` x | x, `num 0`, `max`, `num 1`, `min` |
| `eq0 ne0 gt0 lt0 ge0 le0` x | x, `num 0`, and 16 17 13 12 15 14 |
| `limit` x, lo, hi | x, lo, `max`, hi, `min` |
| `table` x, w, pairs | x, `pwl` (37) a = block, b = n; block = [w, x0, y0, ...]; past 15 pairs `emitTable` |
| `pwl` x, pairs | x, `pwlx` (38) a = block, b = n; block = [0, x0, y0, ...] |
| `mod`, `idiv`, `int` | `NotExpressible` (decision 6) |
| `hertz`, `i`, `param`, `slot`, `global`, `live`, `result`, `column`, `scale`, `soa_count`, `op`, `ucall`, distributions | asserted absent (build, the elaborator and `numbers.eval` remove them) |

A `table` or `pwl` point must be a constant row, and the x's strictly ascending; else `NotAscending` (build:
`out_of_range`). Legacy `emitTable`: past `cap.pairs` (15) points, split at k = n/2 − 1, mid = (x_k + x_{k+1}) / 2,
emit `x < mid ? left : right` with left = points 0..k+1 and right = points k..n−1 (each keeps the corner), recursing.

### 2.2 Pieces (`cut`, `tapeOf`; the legacy algorithm)

A program fits when ops ≤ 64, consts ≤ 32, distinct probe keys ≤ 8, stack depth ≤ 16, ddt slots ≤ 4. While the main
program does not fit, `cut` returns the largest proper subtree (by ops + consts) that fits by itself, ties to the
earliest, as legacy `cut`; build gives it a new node, binds it as a piece (a `bsource`, or `bsource_d` when it holds a
`ddt`) whose output is that node, and replaces the subtree with a `v` of the node's row (`Prog.replace`). Pieces are
cut in order, the main program last. `tapeOf(prog)` assigns control ports c0..c7 to the distinct keys in first-read
order (the `vd` row's a before its b) and renumbers ddt slots from 0; its `probes` list is the key per control.

### 2.3 Binding (`device.build`)

- Tapes are sorted by (batch, instance), one per instance of a behavioural batch, `param = .none` (asserted).
- A behavioural batch's prototype hides 8 pins; `pins_per` is 2. Unused controls are tied to ground (row 0), as the
  host ties them today.
- **Two passes.** An instance whose tape reads an `i` row numbers its own pins at bucket `b`, as every one, but is
  staged in a second pass after the deferred letters (`fhwk`), because its target's branch row exists only then.
  Legacy defers the same instances (net_tape `addBsource`, topoMark).
- Per instance, in order: the rows of its `v` keys in tape order (each `NodeId` to its row, `addNode` as for pins);
  each `i` row's target's branch row (`Links.inner`; no row → Refusal `not_expressible`); `lower`; `cut` pieces
  (each: `addNode` for the output, bind the piece's own internal rows, countCard ""); the main last.
- Writes of a tape instance: its own writes, then `n_ops`, `op_code[k]`, `op_a[k]`, `op_b[k]` for k < n_ops,
  `consts[k]` for k < n_consts, in that order (the legacy order; Model bytes equal, section 9).
- A lowering error is a `Refusal{ .code = not_expressible | out_of_range, .write = no_write }`.
- `places[id]` = the device's ordinal within its frozen prototype (pieces included), which Jobs reads for `ids`.

### 2.4 Elaboration (`elab/tapes.zig`, E6b-2b)

- **Expand** the `v=`/`i=` expression with `globals.Scope.behavioural` (expands and always keeps the rows; no nominal),
  or the `table(x, points=[...])` form: x, `num 0.1`, the points, `table` with b = 2 + 2n; a single point is its y.
- **Split** into a skeleton and holes. A hole is a maximal subtree that reads neither the circuit nor `temper` and is
  not a lone `num`. Two passes over the rows (bounded by the span): start/pure/parent, then emit. A hole becomes a
  `Key{ key = sources.aux_base + h, number = NaN, tape = the subtree in kept }`, so `numbers.eval` gives its value per
  instance (distributions at their nominal, `W == 1` the oracle). In the skeleton a hole is a `param h` row.
- **Controls.** Every distinct `v` net is resolved by `netOf` in the instance's scope and appended to the statement's
  extra pins after its two shown ones; the skeleton's `v` rows hold the control index.
- **Device:** row 4 + 2·ddt + current of `filters.filter_models` (rows 4..7: `bsource`, `bsource_i`, `bsource_d`,
  `bsource_di`).
- **Per instance (the walk):** copy `num` rows, reserve one const per hole, a `v` row's index → the `NodeId` of
  `x.ports[at + pins + index]`, an `i` row keeps its name (refs.zig resolves it). `Tape.batch` is the device row,
  remapped to the design batch at the end, then the tapes are sorted. `fill` writes the hole consts from `aux` after
  the values are known.
- **`i(name)`** → the `DeviceId` of path + name, as `probe=` (refs.zig). The target's device must be one with a branch:
  `vsource`, `inductor`, `vcvs`, `ccvs`, `vcvs_laplace`, `vcvs_delay`, `bsource`, `bsource_d`; else `wrong_kind`;
  none → `undefined_name`.
- **Refusals:** `hertz` → `not_expressible`; `m=` on a `v=` output → `unknown_parameter` (legacy refuses it).

### 2.5 Where the guide and the old pass disagree, or the guide is silent

- `u(0)`: the guide says 0, `core.expr` and ngspice say 0.5. The lowering follows `core.expr` (lead question 1).
- `hertz`: the guide lists it among the reads; bsource.va has no opcode. Refused (lead question 2).
- `**`, `pow`: the guide's real power; legacy's \|x\|^y. The language follows the guide; the translator writes
  `abs(x)**y` for an ngspice deck (section 11).
- `v(name)` of a node nothing else connects: legacy creates the node; so does this (lead question 5).

## 3. Data shapes (the six questions)

| Table | Who writes / reads | Rows, bound | Widths | Lifetime |
|---|---|---|---|---|
| `Design.tapes` (`Tape{batch u32, instance u32, param ParamId, ops Span}`, 20 B) | elab `tapes.zig` writes; `device.build` reads | one per behavioural instance; ≤ `instances` | unchanged | the Design |
| `Design.ops` / `consts` | as above; a tape's span | the expression's rows; no cap (pieces cut it later) | `Op` 9 B, f64 | the Design |
| `bsource_tape.Prog` (`Ins` SoA: `code u8`, `a u32`, `b u32`; `consts f64`) | `lower` writes, `cut`/`replace` edit, `tapeOf` reads | ≤ `cap.prog_ops` = 1024 per source (asserted; ≈ 64 pieces) | 9 B per row | build's arena, one instance |
| `bsource_tape.Tape` (fixed arrays of `cap.ops`, `cap.consts`, `cap.probes` keys, `n_ops u8`, `n_consts u8`, `n_probes u8`, `n_ddt u8`) | `tapeOf` | one per piece or main | `[64]u8`, `[64]u32`×2, `[32]f64`, `[8]u32` | stack |
| `places` | `build` | one per `DeviceId` | `u32` | caller's buffer |
| `Templates.behave` (2b) | `tapes.compile` | one `Span` of skeleton rows per behavioural statement | `Span` | the elaboration |

1. *What varies?* The expression per statement; the values of its holes and its control nets per instance.
2. *How many?* Tapes ≤ instances; ops per tape ≤ the expression's rows (≤ `core.expr` limits); controls ≤ 8 per piece.
3. *Hot?* No: build runs once. The hot path is the model's own opcode loop, unchanged.
4. *Widths:* opcodes `u8` (50 < 256); `op_a`/`op_b` `u32` (probe keys are rows before `tapeOf`, ports after);
   counts `u8` (64 max).
5. *Handles:* `NodeId`, `DeviceId` (`.none` sentinel) in the Design; rows `u32` in build.
6. *Existence:* a behavioural instance is a `Tape` row; no flag.

Size assertions: `comptime assert(@sizeOf(Ins) == 12)` for the AoS form the walk uses, or the SoA `MultiArrayList(Ins)`
(9 B per row) the author prefers. **[measure]** which one phase 2 stages; the hot loop is the model's, not this.

## 4. Public surface (phase 2 writes it verbatim, with doc comments)

```zig
// src/device/bsource_tape.zig  (std and core only)
pub const cap = struct { pub const ops = 64; pub const consts = 32; pub const probes = 8; pub const depth = 16;
    pub const ddt = 4; pub const pairs = 15; pub const prog_ops = 1024; };
pub const Code = enum(u8) { num = 0, v, vd, neg, not, add, sub, mul, div, powi, powc, pow, lt, gt, le, ge, eq, ne,
    @"and", @"or", sel, sqrt, abs, min, max, exp, ln, log10, sin, cos, tan, atan, tanh, floor, ceil, time, temper,
    pwl, pwlx, nint, ddt, sgn, cosh, pwr, sinh, asin, acos, asinh, acosh, atanh };   // = bsource.va's numbers
pub const Ins = struct { code: Code, a: u32, b: u32 };
pub const Prog = struct { ins: std.ArrayList(Ins), consts: std.ArrayList(f64),
    pub fn replace(p: *Prog, gpa: Allocator, start: u32, end: u32, key: u32) Allocator.Error!void };
pub const Tape = struct { code: [cap.ops]u8, a: [cap.ops]u32, b: [cap.ops]u32, consts: [cap.consts]f64,
    probes: [cap.probes]u32, n_ops: u8, n_consts: u8, n_probes: u8, n_ddt: u8 };
pub const Error = error{ NotExpressible, NotAscending } || Allocator.Error;
pub fn lower(gpa: Allocator, ops: []const core.expr.Op, consts: []const f64) Error!Prog;
pub fn fits(p: *const Prog, start: u32, end: u32) bool;
pub fn cut(p: *const Prog) ?struct { start: u32, end: u32, ddt: bool };
pub fn tapeOf(p: *const Prog, start: u32, end: u32) Tape;

// src/device/build.zig: one new parameter, after `ids`
pub fn build(..., places: []u32, ...) ...;     // places.len == the design's device count; filled for every device

// src/frontend/elab/globals.zig
pub fn behavioural(s: *Scope, bits: ..., slots: ...) Error!?core.expr.Span;   // like `value`, keeps circuit reads
// src/frontend/elab/tapes.zig
pub fn compile(c: *template.Compiler, stmt: u32, form: Form) Error!?Behave;    // the skeleton, holes, controls, row
pub fn emit(e: *expand.Expander, inst: u32, behave: Behave, ports: []const core.design.NodeId) Error!void;
pub fn fill(design: *core.design.Design, aux: []const f64, behave: []const Behave) void;
```

Exact parameter lists of `build` and `behavioural` follow the landed E6c signatures; phase 2 copies them.

## 5. SIMD

No new lane axis. Holes go through `numbers.eval` (lanes over instances, `W == 1` the oracle, E6a's probe). The
lowering and the cut are build-time walks, not kernels.

## 6. Tests and their oracles

### E6b-2a, `src/device/bsource_tape_test.zig` (new, light, `$Q test file`)

Oracle for every test: bsource.va's header (opcode numbers and their stack effect) and legacy `bsrc_tape.zig`'s
algorithm, by hand. Inputs are written as `core.expr` rows with probe keys 10, 11, ... A `v` key k becomes control
`c(first-read order)`.

| # | Test | Input | Expected, derived | Mutation probe → RED |
|---|---|---|---|---|
| T1 | every 1:1 code → its opcode | `[v 10, <unary>]` per unary code; `[v 10, v 11, <binary>]` per binary | `op_code[1]` / `[2]` = section 2.1's number, from bsource.va lines 16-25 | swap `tan` and `atan` in the map |
| T2 | real power | `v10**3`; `v10**2.5`; `abs(v10)**v11`; `v10**v11`; `sqr(v10)`; `pwr(v10, 3)` | `[1, 9]` a `[0, 3]`, consts `[]`; `[1, 10]` a `[0, 0]`, consts `[2.5]`; `[1, 22, 1, 11]` a `[0, 0, 1, 0]`; `error.NotExpressible`; `[1, 9]` a `[0, 2]`; `[1, 0, 43]` consts `[3]` | emit `abs` before `powi` (legacy) |
| T3 | u, uramp, u2, gt0 | `u(v10)` etc. | `u`: `[1, 41, 0, 5, 0, 7]`, consts `[1, 0.5]`; by hand at v = −2: sgn −1, +1 = 0, ×0.5 = 0; at 0: (0+1)·0.5 = 0.5; at 3: (1+1)·0.5 = 1. `uramp`: `[1, 0, 24]` consts `[0]`. `u2`: `[1, 0, 24, 0, 23]` consts `[0, 1]`. `gt0`: `[1, 0, 13]` | `num 1` written as `num 0` in `u` |
| T4 | table | `table(v10, 0.1, 0,0, 1,1, 2,4)` | `op_code [1, 37]`, `op_a [0, 0]`, `op_b [0, 3]`, consts `[0.1, 0, 0, 1, 1, 2, 4]` (block = width then pairs, b = 3 points) | width written 0 |
| T5 | pwl, ascending | `pwl(v10, 0,0, 1,1)`; `pwl(v10, 1,0, 0,1)` | `[1, 38]` `op_b [0, 2]` consts `[0, 0, 0, 1, 1]`; `error.NotAscending` | drop the ascending check |
| T6 | nine controls: one piece | `v10+v11+...+v18`, left-assoc: 9 `v` + 8 `add` = 17 rows | 9 probes > 8, so `cut` = rows `[0, 15)` (the inner sum of v10..v17: 8 `v`, 7 `add`, 8 probes, 15 ops, the largest proper subtree that fits); after `replace` with key 100: `[v 100, v 18, add]`; the piece's `tapeOf`: controls `[10..17]`, n_ops 15 | `fits` ignores probes (no cut, 9 controls) |
| T7 | sixteen pairs | `table(v10, 0.1, i,i for i in 0..15)` | k = 16/2 − 1 = 7, mid = (7 + 8)/2 = 7.5; left = points 0..8 (9), right = 7..15 (9); two `37` rows with b = 9; consts 1 + 2·(1 + 18) = 39 > 32, so `cut` gives one piece and each tape's consts ≤ 32 | split at k = n/2 |
| T8 | ddt slots | `ddt(v10) + ddt(v11)` | `[1, 40, 1, 40, 5]`, `op_a [0, 0, 1, 1, 0]`, n_ddt 2 | every slot 0 |
| T9 | refusals | `mod`, `idiv`, `int` | `error.NotExpressible` each | map `int` to `floor` |
| T10 | vd | `v(10, 11)` | `[2]`, a 0, b 1, n_probes 2 | `b` dropped |

### E6b-2a, `src/device/tests/build.zig` (heavy, `utest device`): two tests added

- `places`: a Design with one behavioural batch `[B1 (9 controls: one piece), B2]`. By hand from 2.3 (pieces are
  bound before their main, instances in order): B1's piece 0, B1's main 1, B2 2, so `places = [1, 2]` for B1, B2 by
  DeviceId. Probe: pieces bound after the main (`places [0, 2]`).
- A refusal (`mod` in a tape → `not_expressible`, no write) and the OOM test extended over a tape instance (every
  allocation index fails cleanly). Probe: swallow the lowering error (the refusal list is empty).

### E6b-2a, `src/frontend/tests/build_agree.zig` (heavy, `frontend-Jobs`): three pairs added

Oracle: the legacy path, every bound field, the Model bytes of each tape instance and every deck field. Each pair is a
hand-written Design next to a legacy deck. Nodes `[0 a b c d e]`.

- **A, the four devices:** `B1 c 0 V={v(a)*2}`, `B2 d 0 V={ddt(v(a))*0.5}`, `B3 0 d I={ddt(v(b))*0.25}`, `B4 e 0
  I={v(a,b)*0.5}`, sources and loads around them, in batch order `bsource, bsource_i, bsource_d, bsource_di`.
- **B, pieces and a split table:** a 9-node sum (one piece) and an E with a 16-pair `TABLE` (the legacy `TABLE(x, 0.1,
  pairs)`; the Design writes `table`).
- **C, a late `i()`:** `B1 o 0 V={i(H1)*2+i(Vs)}` (read after `H1`'s bucket) and a plain B2.
- Mutation probes, one combined run: the `op_a` write before `op_code` (bytes differ in A), no second pass (C refused
  `not_expressible`: the branch row is not yet there).

### E6b-2b, `src/frontend/elab/tapes_test.zig` (new, light, `elab_tests.zig`)

Oracle: docs/using/language.md "Behavioural sources", "Subcircuits" and "Names", by hand, over `testing.fakes` with
rows 15..18 the four bsource devices.

| # | Test | Deck | Expected, derived | Probe |
|---|---|---|---|---|
| E1 | a subcircuit parameter is a hole, per instance | `.subckt s (o in) k=2 { B1 (o 0) bsource v=k*v(in)+time }`, `X1 (a b) s k=3`, `X2 (c d) s` | tapes 2; ops `[num, v, mul, time, add]` each; consts 3 and 2 (X1 k=3, X2 the default 2); `v.a` = NodeId of `b`, of `d` (looked up by name) | hole const not filled (NaN) |
| E2 | table form | `B1 (o 0) bsource v=table(v(i), points=[(0, 0), (1, 2)])` | `[v, num 0.1, num 0, num 0, num 1, num 2, table b=6]` (2 + 2·2) | b = 2n |
| E3 | one point | `... points=[(0, 5)]` | `[num 5]` | — |
| E4 | the device | `v=v(i)`, `i=v(i)`, `v=ddt(v(i))`, `i=ddt(v(i))` | batches `bsource`, `bsource_i`, `bsource_d`, `bsource_di` (row 4 + 2·ddt + current) | ddt and current swapped |
| E5 | refusals | `v=hertz*v(i)`; `v=v(i) m=2`; `v=i(R1)`; `v=i(Vx)` (none) | `not_expressible`, `unknown_parameter`, `wrong_kind`, `undefined_name`, one row each | `i()` of a resistor accepted |
| E6 | distribution folds, temper stays | `v=v(i)*agauss(1, 0.1, 3) + temper*2` | `[v, num 1, mul, temper, num 2, mul, add]` (the hole at its nominal 1; `temper*2` is no hole: `temper` is excluded, `2` a lone num) | `temper` made pure (the second term folds to one num) |
| E7 | `i()` in a subcircuit | `.subckt t (o) { V1 (o 0) vsource dc=1  B1 (p 0) bsource v=i(V1) }`, `X1 (a) t` | the `i` row's a = the DeviceId of `X1.V1` | resolve in the top scope |

`root_test.zig`: the `reads` case for `.bsource` turns true (the row that was false). Probe: `.bsource => false`.

### E6b-2b, `src/frontend/tests/elab_agree.zig` (heavy): four pairs; `src/tests/lang_deck.zig`: one test

- elab_agree, oracle the legacy path (every bound field, every deck field): the `controlled` twin
  (docs/examples/controlled.sp vs tests/lang/examples/controlled.esp); the four variants plus `table` and `pwl` plus
  a subcircuit parameter; pieces; a late `i()`. The decks avoid `**`, `u`, `uramp` and suffixes (decision 9), and
  every number is exactly representable.
- lang_deck, `controlled` OP by hand. V1 sets v(in) = 2. E1: v(e) = 3·2 = 6. G1 (0 g in 0) 1 mS pushes 2 mA into g:
  v(g) = 2 mA · 1 kΩ = 2. Vsense is 0 V: v(sense) = 2, i(Vsense) = 2 V / 2 kΩ = 1 mA (into its + terminal). F1
  gain 2: 2 mA into f, v(f) = 2. H1: v(h) = 500 Ω · 1 mA = 0.5. B1: v(b) = 2·2/4 = 1. Tolerance 1e-9 relative (the
  solver's own, a linear circuit except B1, whose Newton converges to rounding). Probe: B1's `div` lowered as `mul`
  (v(b) = 16).

## 7. Steps

### Step 0: gates

The landed E6c matches section 12 (each fact at its line; the files byte-identical to E6c's staged ones or the
differences listed). The light base counts of hard fact 4. `$Q test file` on a trial file in `src/device` that
imports core, then deleted. STOP on any mismatch.

### Step 1 (E6b-2a): the lowering, its own file

`src/device/bsource_tape.zig` (section 4; rules 2.1, 2.2) and `bsource_tape_test.zig` (T1-T10). Light only.
Commit: `device: bsource_tape lowers core.expr to the bsource opcodes, with pieces (E6b-2a)`.

### Step 2 (E6b-2a): build reads Design.tapes

- `select.zig`: `pins_hidden = 8` on the four rows (lines 52-55 at 81c4e0f); `bsource_i`, `_d`, `_di` get `letter = 'b'`.
- `build.zig`: drop `assert(design.tapes.len == 0)` (line 135); the tape asserts of 2.3; `hidden` is 8 for a
  behavioural batch (line 222); `Links.inner` by the flow unknown's name; `stage(pass)`; the per-instance tape
  binding of 2.3; `places`.
- `device/root.zig`: export `bsource_tape`. `core/design.zig`: `Tape.param` doc: `.none` for a behavioural output.
- `Jobs.zig`: a `places` buffer to `build`; `ids` from `places` and `original_ids`; `probed` gains `bsource`,
  `bsource_d`; `prepareLanguage` skips a circuit batch with no design batch (pieces only).
- Tests: device/tests/build.zig two; build_agree three pairs.
Commit: `device: build binds behavioural tapes, the four bsource devices, pieces and late i() (E6b-2a)`.

### Step 3 (E6b-2b): the elaborator writes Design.tapes

`globals.behavioural` (+14), `filters.filter_models` rows 4..7 (+4), `template.zig` (`Compiler`, `netOf`, `report`
pub; `instance()` calls `tapes.compile` and adds the controls to `n_pins`: +6), `tapes.zig` (≈ 150), `expand.zig`
(the pins copy clamps to `@min(n_pins, pins_per)`; a non-source instance's aux width is its hole count, in `size` and
`walk`; the behave column; tapes/ops/consts into the Design: +12), `numbers.zig` (+5), `refs.zig` (`i` rows → DeviceId,
the kinds of 2.4: +22), `root.zig` (`.bsource` reads: +1), `testing.zig` (four fake rows), `tapes_test`, `root_test`.
Commit: `elab: bsource expressions become Design.tapes, v() and i() per instance (E6b-2b)`.

### Step 4 (E6b-2b): end to end

`publish.zig`: skip `.none` ids; the rows assert counts the tape instances' rows; a second pass emits the late
(`i()`-reading) instances' cards and probes after every batch, as legacy (+25). `Jobs.zig` (+10). elab_agree four
pairs, lang_deck `controlled`, publish_test one card-order test. `docs/using/language.md` per the lead's answers.
Commit: `elab: the controlled twin end to end; late i() cards after every batch (E6b-2b)`.

### Totals (projected production lines; tests not counted)

| File | Lines | Section |
|---|---|---|
| `src/device/bsource_tape.zig` (new) | ≈ 300 | 2a |
| `src/device/build.zig` (301 → ≈ 381) | +80 | 2a |
| `select.zig`, `device/root.zig`, `design.zig`, `Jobs.zig` (places) | +5 | 2a |
| **E6b-2a** | **≈ 385** | |
| `elab/tapes.zig` (new) | ≈ 150 | 2b |
| `globals` +14, `filters` +4, `template` +6, `expand` +12, `numbers` +5, `refs` +22, `root` +1 | +64 | 2b |
| `publish.zig` +25, `Jobs.zig` +10 | +35 | 2b |
| **E6b-2b** | **≈ 250** | |
| **Total** | **≈ 635 > 600: split** | |

`template.zig` sits at 491 lines (E6c staged): +6 leaves it at 497 of 500. If phase 2 measures it over, the
`instance()` change moves into `tapes.zig` (a function that takes the statement), not into a new template file.

## 8. What E6b-2 must NOT do

- Move, edit or import the legacy `bsrc_tape.zig` or `net_tape.zig`; the lowering is new and the legacy is its oracle.
- Change `models/bsource.va` or its opcode numbers.
- Retry a tape that does not fit with a different cut, or loosen a tolerance to pass a pair.
- Read `hertz`, or lower `mod`, `idiv`, `int` silently.
- Change what `espice` runs by default.

## 9. Integration, and facts only a run settles

- The Model bytes of every tape instance equal legacy's (build_agree `expectSameRows`): the write order of 2.3.
- The branch unknown index of each `i()` target, per device kind (`vsource`, `inductor`, `vcvs`, `ccvs`,
  `vcvs_laplace`, `vcvs_delay`, `bsource`, `bsource_d`): `Links.inner` finds `flowZ28pZ2cnZ29`, or each model's own
  branch name. **[measure]** per kind; STOP if one has neither.
- Readers of `pins_shown` and `pins_per` across `src/` (grep): none may assume `num_ports − pins_shown == 0` for `b`.

## 10. Decisions taken here

1. `table` → 37 with its width; `pwl` → 38 (plan correction 1).
2. `u` → `(sgn(x) + 1)·0.5`, following `core.expr` (0.5 at 0).
3. `hertz` in a bsource is refused, `not_expressible`.
4. A non-constant exponent is refused unless the base is provably ≥ 0 (`abs`, `sqrt`, `exp`).
5. `m=` on a `v=` output is refused, as legacy.
6. `mod`, `idiv`, `int`: refused; no opcode, and the compositions repeat the subtree.
7. `limit(x, lo, hi)` → `min(max(x, lo), hi)`.
8. Pieces are instances with card "", never counted in n_devices, as legacy.
9. Agreement decks avoid `**`, `u`, `uramp` (legacy's text macros and \|x\|^y give other bytes) and suffixes.
10. A `_d` main whose every `ddt` moved into pieces keeps `bsource_d` (legacy makes it plain). Rare; recorded.
11. Batch order of the four variants is the device-row order; legacy's card order differs when variants interleave.
    The differential decks keep batch order.
12. Ordering between late B's across batches: the new path accepts some decks legacy refuses (a B reading another
    late B's branch). Recorded, not tested against legacy.

## 11. Lead questions, and corpus facts

1. **`u(0)`**: 0 as the guide says, or 0.5 as `core.expr` and ngspice? This spec takes 0.5 and asks to fix the guide.
2. **`hertz`** in a bsource: refuse (this spec), or add an opcode to bsource.va (out of scope: a model change)?
3. **Non-constant exponent:** refuse unless the base is ≥ 0 (this spec), or \|x\|^y (legacy's bytes), or
   `sgn`-corrected \|x\|^y with NaN for a negative base and a fractional y (needs an opcode)?
4. **The split** into E6b-2a (device, ≈ 385) and E6b-2b (elaborator, ≈ 250): accepted?
5. **`v()` of an unconnected name:** create the node (legacy, this spec), or `unknown_node` 5016 (a post-pass that
   would push `template.zig` past 500)?
6. **`int`, `mod`, `idiv`:** refuse (this spec), or one opcode each in bsource.va later?

### For the translator (SPRack)

- ngspice `x**y`, `x^y`, `pow(x, y)` in a B source → `abs(x)**y`.
- E/G `TABLE` → the `table(x, points=[...])` form.
- B `u(x)`, `uramp(x)` → the language's functions (same values; other bytes).

## 12. Facts relied on (81c4e0f plus E6c's staged files; recheck when E6c lands)

- `core.expr`: `Code` as listed in section 2.1; `pwl` odd argc ≥ 5; `table` even argc ≥ 6; `u` 0.5 at 0;
  `pow_sgn` is `pwr`; `reads()` sets `circuit` for circuit, behavioural and signal sites.
- `core.design.Tape{batch u32, instance u32, param ParamId, ops Span}` (20 B); `Design.tapes`, `ops`, `consts`;
  `DeviceId` `enum(u32)` with `.none`; `Batch.refs_per` `u8`.
- `models/bsource.va` lines 10-66: the opcode table (0..49), ports p, n, c0..c7, `bsource_d`'s d0..d3 before the flow.
- `src/device/build.zig`: line 135 `assert(design.tapes.len == 0)`; line 222 `hidden`; line 224 the pins assert;
  buckets `vlifhwkabcdeg…`, deferred `fhwk`; `Links{base, inner, left, tap, end}`.
- `src/device/select.zig` lines 52-55: the four bsource rows, only `bsource` with a letter.
- `src/frontend/Circuit/bsrc_tape.zig` (390 lines): `fits`, `cut`, `tapeOf`, `emitTable`, `power` (abs before powi);
  `net_tape.zig` (115) `addBsource`: output pins, probe rows in tape order, pieces, the main.
- `globals.Scope.value` refuses circuit reads (`reads_circuit`); `numbers.eval` asserts `!live`; keys ≥
  `sources.aux_base` go to `aux`; `sources.shapeOf` is null for a non-source.
- Jobs `prepareLanguage` asserts `circuit.batches.len == design.batches.len` (relaxed in step 2) and sets
  `ids`, `.role`, `.branch`, `.rank`; `probed` finds the branch by `flowZ28pZ2cnZ29`.
- `publish` asserts `b.rows.len == db.count() * n_u`, ranks batches, instances by `at[k]`.
- `device.build` callers: Jobs.zig:249, build_agree.zig:206, device/tests/build.zig (87, 137, 169, 192, 222, OOM).
- Lines (E6c staged): template 491, expand 393, numbers 189, publish 220, refs 122, filters 75, root 111,
  sources 164, globals 191, build.zig 301.

## 13. Stop rules

STOP and message the spec author when: a fact of section 12 moved and its line no longer means the same; a heavy
pair differs from legacy in a Model byte (never adjust the write order to pass without the author); a file passes 500
code lines; a probe stays GREEN; the projection of a step is exceeded by more than 20%.

## 14. Phase 2 record

Phase 2 must measure, and record here:

- Every staged file compiles (`$Q check device`, `frontend-Jobs`, `tests-espice`, `main`, `tools-prepdump`).
- RED then GREEN counts per test file; each mutation probe of section 6 run once and RED.
- `handoff/bin/loc` per file, against section 7's totals; `template.zig`'s count.
- The readers of `pins_shown` (section 9).
- The heavy runs: `utest device`, `frontend-Jobs`, `tests-espice` totals lines.
- The Model bytes of every tape instance equal legacy's in build_agree pairs A-C.
- The branch unknown index of each `i()` target kind (section 9).
- The hashes of E6c's landed files that this spec builds on.
