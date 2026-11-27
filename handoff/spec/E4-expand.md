# Spec E4: expand

Read `RULES.md` in this directory first, then all of this file. Zig is 0.18.0-dev.349.

- Section: **E4** of `E-elaborator-plan.md` part 4 (line 245). It builds on E1, E2 and E3, which are in the tree: the base
  is `dev/netlist-language` at **1044987** ("elab: templates: the top level and each reached .subckt compiled once into rows").
- Worktree `.`, the branch your launch prompt names. Spec author: the session that hands you this file.
- `$SPEC` = this directory. `$SPEC/E4/step1`, `step2` hold the byte-exact files of the two steps at their paths in the tree.
  Each staged file that replaces a file of the base has a `.diff` beside the step (`step1/diag.diff`, `template.diff`,
  `elab_tests.diff`; `step2/expand.diff`, `expand_test.diff`): to read, not to apply.
- Files owned. Created: `src/frontend/elab/expand.zig`, `src/frontend/elab/expand_test.zig` (step 1),
  `src/frontend/elab_bench.zig` (step 2). Replaced by a staged version: `src/core/diag.zig` (+2 lines),
  `src/frontend/elab/template.zig` (the private `report` becomes the public `diagAt`), `src/frontend/elab_tests.zig` (+1 line),
  all in step 1; `expand.zig` and `expand_test.zig` again in step 2. Nothing else: not `root.zig`, not `declare.zig`,
  not `globals.zig`, not `src/core/design.zig` or `plan.zig`, not `src/device`, not `src/frontend/esp`, not `build.zig`.
- **No contract type changes.** `core.Design` (`src/core/design.zig`) is written as it stands. The one edit in `src/core`
  is a diagnostic code (`design_too_large = 5018`), as E2 added 5017.
- **Every number below was printed by a run** of the staged files on this toolchain (author's phase 2, base 1044987,
  2026-11-27). Nothing in this spec is "expected": it is what the commands printed.

## The first questions, answered

1. **Light tools only (brief A).** Yes. `$Q test file src/frontend/elab_tests.zig` compiles and runs every test E4 adds,
   in about 20 s. The device table is a comptime-typed argument, as in E3 (`template.zig` `compile`): E4 reads two fields
   and one method of a row: `pins_shown`, `resolve("m")`, `resolve("mfactor")` (`src/device/catalog/descriptor.zig`;
   the real `Descriptor` has them). The tests pass `fakes`, eight rows of a 12-line `Fake` in `expand_test.zig`. No P4
   (`device.build`), no real catalog (`device.catalog.builtins`), no `prepdump`: those are integration (section 9).
2. **SIMD first (brief B).** The lane axis is the expanded instances of one template. Section 5.
3. **Hierarchy without recursion (brief C).** Three passes, each an explicit loop; the walk is a fixed stack of
   `depth_max + 1` = 33 frames. Section 3.
4. **Node naming (brief D).** The opamp's flattened names and net order, by hand, against `tools/flat_name.zig:96-110`.
   Section 6, test 1.
5. **The `m` product (brief E).** Multiplied level by level into each device's multiplier, on the old reader's device
   set (`src/frontend/Netlist/reader_card.zig:182`). Section 2.3. Which devices take it stays the owner's question.

## 0. Hard facts

1. Only the wrapper runs Zig, one command at a time, from the top of the worktree:

   ```sh
   Q=handoff/bin/q
   SPEC=handoff/spec
   $Q test file src/frontend/elab_tests.zig                # "the command"; green ends `All N tests passed.` then `Q_EXIT=0`
   $Q test core                                            # step 1 only, after the edit of src/core/diag.zig
   $Q fmt <files> ; $Q style <files>                       # clean prints only `Q_EXIT=0`
   python3 -I $SPEC/../bin/loc src/frontend/elab           # the production-line count a step states
   Q_CPU=<level> $Q bench src/frontend/elab_bench.zig      # step 2 only; <level> = x86_64, x86_64_v2, x86_64_v3
   Q_CPU=x86_64_v3 $Q asm src/frontend/elab_bench.zig      # step 2 only
   ```

   Never `$Q check`, `$Q utest`, `$Q corpus`, `zig` or `nix`.
2. **The author compiled and ran every staged file** in a worktree at 1044987: the totals, the RED messages, the probe
   results and the `loc` counts below are copied from that run. So no line is to be respelled: a compile error, or any
   other output than the one given, means your tree is not the base or a file was copied wrong. Stop and report it.
3. One commit per step, the subject and body given, then these two lines exactly:

   ```text
   Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
   Claude-Session: https://claude.ai/code/session_014DSyq6hHNdFVK75Ab9TeGX
   ```

## 1. Plan corrections (the spec is built on these)

| # | The plan says | Fact | This spec |
|---|---|---|---|
| 1 | ceiling 280 production lines | measured with `loc`: **372** (`expand.zig` 367, `template.zig` 333 → 338; plus `core/diag.zig` +2). By function of `expand.zig`: header and types 29, `Expander` columns 32, `size` 61, `walk` 58, `node` 16, `flat` 9, `claim` 7, `values` 28, `writeOf` 42, `eval` 10, `expand` 56, `takesProduct` 12, `filled` 7 | built as measured; what could leave is in section 10, decision 1 |
| 2 | "Depends: E3, P4" | E4 writes `core.Design` rows; nothing of it calls `device.build` | depends on E3 only; P4 is integration's |
| 3 | oracle: bound semantic hash of `divider`, `rc_lowpass`, `diode_iv`, `bjt_bias`, `cmos_inverter`, `opamp_subckt` | the hash needs `prepdump`, P3, P4; and `diode_iv`, `bjt_bias`, `cmos_inverter` instance `.model` masters (`D1 (a 0) dmod`, `Q1 ... qnpn`, `M1 ... nch`), which E3 refuses (`unknown_master`, KNOWN GAP E7) | E4's tests: `opamp_subckt`, `divider`, `rc_lowpass` expanded and checked line by line by hand; the three model decks' hashes are E7's integration |
| 4 | "`Columns.slots` = the parent frames' parameter columns" | a tape of template t reads t's OWN slots (E3: a name is own, then global; never the parent's) | the columns are the template's own frame; what a parent sets is written into that frame first |
| 5 | "sorted owner order for text and list writes (design.zig:127-129)" | E4 writes no text and no list row (strings and lists are E6, E7) | `text_writes`, `list_writes` stay empty |
| 6 | "Replaces: net_builder, net_passive (minus K/F/H), reader_devices, reader_nets, netlist_view" | the old path ships until E15 | nothing is deleted here; deletion order of plan part 5 |
| 7 | (not said) | `elaborate` (root.zig) would need the device table, and the twins its tests read include `include_lib`, whose `D1 (a 0) dlib` is `unknown_master` until E7 | `elaborate` is not changed: E5 (with P4 and the real catalog) adds `devices` and calls `compile` then `expand` (section 9, "For E5") |
| 8 | A4 makes `core/expr_lanes.zig`'s `default_width` a function of the target before E4 | A4 has not landed; `default_width` is still the literal 32 | E4 does not use `default_width`: its own `width`, a function of the target, measured (section 5) |

## 2. The rules

### 2.1 Names and nodes (language.md "Names": "Inside a subcircuit instance a name is the instance path joined by dots")

| What | Its node or name | Old code |
|---|---|---|
| ground (`NetRef.ground`) | node row 0, named `0` | `reader_nets.zig:80` |
| a port of the template | the node the instance was given for that port | `reader_nets.zig:78-79` |
| a local of the template | a new node the first time the walk meets it in that expanded instance, named path + local name (`x1.int`), owned by the instance | `reader_nets.zig:81` |
| a `.global` net | one node for the whole design, made where first met, named as written, owned by the top level | `reader_nets.zig:80` |
| a device | the next row of its device's batch, named path + instance name (`x1.r1`), owned by the subcircuit instance it stands in (0 at the top) | |
| a subcircuit instance | the next owner id (1, 2, ... in walk order); path gains its name and a dot | |

The walk visits the top level's instance statements in order and enters each subcircuit instance where it stands
(depth first): the old reader's card order, so nodes are numbered where the old reader numbered them. A node name or an
instance name that a second node or instance of the design has (a top-level name with a dot can equal a flattened one,
language.md:81) is `duplicate_name` at the statement that meets it second (E3 section 9 asked E4 or E8 to refuse it).

### 2.2 Values

Per template, the frame is one column per slot, one row per expanded instance. A column starts NaN (not set); each
instance of the template that a subcircuit instance makes gets the values that instance sets, evaluated in the PARENT's
frame. Then the template's `Templates.slots` rows, in their order, fill the frame: a header slot keeps a set value and
takes its default where NaN; a body slot is its default. Then each instance statement's settings are evaluated in this
frame, for all instances of the template at once. A constant (`tape.len == 0`) is a `@memset`, no tape. `temper` is
`.option temp`, else 27 °C (language.md "Options"); a distribution is its nominal (E2); no tape reads a swept name before
E11 (asserted). A value that is NaN for any instance is ONE `not_a_number` row at its statement (a set value that is NaN
is reported where it is set, so NaN never stands for "not set" unreported).

### 2.3 The `m` product (brief E; E3 decision 4)

A subcircuit instance's `multiplier` row (E3) multiplies the product handed down to its child's instances; no row is 1.
A template is **multiplied** when any instance above any of its instances has a multiplier (counted once, from the
templates). For a device statement in a multiplied template whose primitive takes the product and whose device has a
multiplier (`resolve("m")`, else `resolve("mfactor")`, E3's rule): its own `m=` is multiplied by the product; with no
`m=` of its own, one write more: the multiplier ordinal = the product (1 for an instance nothing above multiplies).
The set, the old reader's (`reader_card.zig:182-187`, from ngspice `inpcom.c:4253-4271`), until the owner answers
(README section 7): **takes** resistor, capacitor, inductor, isource, vccs, cccs, an `i=` bsource; **not** vsource, vcvs,
ccvs, tline, mutual, a `v=` bsource. `modelled` cannot reach E4 (E3: a model's instance is `unknown_master` until E7):
`unreachable` there, and E7 adds its families (old letters `d q j z m`). A header that declares `m` makes it an ordinary
parameter (E3), so nothing multiplies.

## 3. Data shapes (`expand.zig`; the staged file is the text)

Six questions. **What:** the flattened circuit: nodes, and per device type a batch of instances with pins and number
writes. **How much:** rows = expanded instances (devices and subcircuit instances), nodes, writes, each at most
`rows_max` = 2^32 − 2; counted from the templates before anything is allocated. **Written:** once, by one owner
(`Expander`): `size` sizes every table exactly, `walk` writes names, owners, pins, `first`; `values` writes `param`,
`value`. **Read:** by the binder (P4), batch by batch, column by column. **Together:** a batch's columns, instance k
across them; `param`/`value` rows of one instance. **Lifetime:** the arena's; immutable after `expand`.

| Table | Row | Columns, widths | Hot or cold |
|---|---|---|---|
| `Design.node_names`, `node_owner` | a node; row 0 ground | `core.Name` (u32), owner `u32` | cold (names), read by binding |
| `Design.batches[b]` | an instance of device `b.device` | `names` Name, `owners` u32, `model` ModelId (`.none` until E7), `pins` NodeId × `pins_per` (`.none` = an optional pin left out), `first` u32 (n + 1 entries) | hot: pins, first |
| `Design.param`, `value` | a number write | `ParamId` (u16), `f64` | hot |
| scratch per template: `count`, `multiplied`, `next_inst`, `frame`, `mult` | | u32, bool, u32, `[]f64` (slot k of instance i at `k * count + i`), `[]f64` | hot in `values` |
| scratch per instance statement: `base`, `writes`, `takes` | | u32, u32, bool | |
| scratch `made` | (statement j, instance i of its template) at `base[j] + i` | u32: the batch row a device instance took, or the child instance a subcircuit instance made | read once per value |
| scratch `taken` | a name of the pool | u8: bit 1 a node has it, bit 2 an instance | |

Order, so the design is deterministic: batches in device-table row order, only devices with instances; within a batch,
walk order; a batch's writes are one run, batches in that order; one instance's writes in its statement's key order,
then the appended multiplier. One thread: 1 and N threads cannot differ; every `W` gives the same bits (section 5).

| Capacity | Bound | At the bound |
|---|---|---|
| expanded instances, nodes, writes | `rows_max` = 2^32 − 2 each, counted in `u64` with saturating `+|`, `*|` | `design_too_large` (5018, new) at the instance statement whose count passes it; nothing more is allocated |
| open instances in the walk | `template.depth_max + 1` = 33 (E3 refused deeper) | asserted |
| lane stack | the deepest tape's `core.expr.depth` | sized once |
| memory | the arena | `error.OutOfMemory`, nothing else fails |

Passes, none recursive: `size` loops heights `height[0]` down to 0 (≤ 33 passes) over the templates, every template that
holds an instance of t is higher than t, so `count[t]` is whole when t is reached; `walk` is one `while` over an explicit
stack, each pass visits one statement of one open instance or closes one (≤ 2 × instances + 1 passes); `values` loops the
heights again, the parents' frames and products before the children's.

## 4. Public surface (verbatim in the staged files, with every doc comment)

```zig
// template.zig (step 1): `report` now calls this; behaviour unchanged.
pub fn diagAt(deck: *const Deck, code: core.diag.Code, stmt: u32, arg: u32) core.Diag
// expand.zig
pub const rows_max: u64 = std.math.maxInt(u32) - 1;
pub const width: comptime_int = ...;   // step 2, section 5
pub const Expanded = struct { design: core.Design = .{}, diags: []const core.Diag = &.{} };
pub fn expand(comptime W: comptime_int, arena: Allocator, deck: *Deck, declared: *const Declared, tm: *const Templates, devices: anytype) Allocator.Error!Expanded
// core/diag.zig (step 1)
design_too_large = 5018,   // "a hierarchy that expands to more rows than a design holds"
```

`deck` is mutable because the flattened names are interned into `deck.names`, the pool a design's `Name` ids index
(`design.zig:125-126`); `arena` must be the allocator the deck was read with. Error set: `OutOfMemory` only.

| Function | Rule | Assertions (two or more each) | Loop bound |
|---|---|---|---|
| `expand` | allocate per-device and per-template columns; `size`; false → return the row; `walk`; size the value scratch (widest template, most slots, deepest tape); `values`; one `Batch` per device with instances | ≥ 1 template; no error row in `tm.diags`; per batch `made == names.len` | per device, per template, per tape |
| `size` | counts (2.3, 3), exact allocation, `first[n]` | `height[0] <= depth_max`; writes total = last `first` | heights × templates × statements |
| `walk` | 2.1 | ground first; stacks empty at the end; depth ≤ `depth_max` | ≤ 2 × instances + 1 |
| `node`, `flat`, `claim` | 2.1 | the pin is in the template's frame; the path ends in `.`; a known bit | none |
| `values`, `writeOf`, `eval` | 2.2, 2.3 | stack not empty; ≥ 1 instance; `writes ≥ n_keys`; out not empty; no `live` read | per template, per key |
| `takesProduct` | 2.3's set by an exhaustive `switch` on `Primitive` | an instance statement; not `modelled` | none |

## 5. SIMD (brief B)

- **Lane axis:** the expanded instances of one template. Each value is one `core.expr_lanes.evalRows(W, .ieee, ops,
  consts, .{ .slots = frame columns, .temper = column }, stack, out)` over ALL instances of its template (`eval`).
- **Block loop and tail:** `evalRows` runs blocks of W rows, then four-lane blocks while four remain (W > 4), then one
  lane (`expr_lanes.zig:159-185`). The selects and scatters around it (`c = if (c != c) default else c`, the NaN scan, the
  product) are plain loops over columns.
- **Scalar oracle:** `expand(1, ...)`. **Differential test:** "every lane width gives the bits of one lane, at every place
  a block can end": for W in {`expand.width`, 32} and n in {0, 1, W−1, W, W+1, 2W+3} instances of one subcircuit whose
  tapes read slots, a body parameter, a global, `temper`, `exp` and `sqrt`, and hand values to a child: `value`, `param`,
  `node_names` and the whole dump equal byte for byte.
- **Width, chosen at compile time** (step 2): `width = if ((std.simd.suggestVectorLength(f64) orelse 1) >= 2)
  std.atomic.cache_line / @sizeOf(f64) else 1`: 8 on every x86-64 level; 1 (the scalar path) on a target with no `f64`
  vector. Rule: a level where 8 lanes were not faster than one would get 1 here; no x86-64 level measured so.
- **Assembly** (`Q_CPU=x86_64_v3 $Q asm src/frontend/elab_bench.zig`): `asm: ... (2413865 lines; lines using xmm/ymm/zmm:
  8974/5916/0)`. The `Expander.eval` instantiations inline the lane loop: `eval__func_703` holds 24 `vmulpd ymm`, 24
  `vdivpd ymm`, 54 `vblendvpd ymm`, 72 `vcmpltpd ymm`; `eval__func_893`, a narrower instantiation, `vmulpd xmm`,
  `vdivpd xmm`, `vmaxpd xmm`. `Q_CPU=x86_64_v4`: compiles, `xmm/ymm/zmm: 9542/4115/2368`; not run (no AVX-512 here):
  derived, not measured; for the release job.
- **Bench** (`src/frontend/elab_bench.zig`, step 2): 20,000 instances of a cell of eight resistors (160,000 devices), each
  value an arithmetic tape over five slots and `temper`, one with `exp`; `expand` end to end (walk included), median of 9
  runs, ns per device, two runs per level, load average 0.4 to 1.1 on 4 cores; every width checked bit for bit against W=1:

  | Level | W=1 | W=2 | W=4 | W=8 (shipped) | W=16 | W=32 | W=8 vs W=1 |
  |---|---|---|---|---|---|---|---|
  | x86_64 run 1 | 194.89 | 163.91 | 159.75 | 144.80 | 150.74 | 150.58 | 1.35 |
  | x86_64 run 2 | 165.20 | 144.51 | 139.27 | 146.10 | 153.25 | 130.91 | 1.13 |
  | x86_64_v2 run 1 | 196.34 | 166.98 | 129.12 | 125.92 | 123.00 | 143.61 | 1.56 |
  | x86_64_v2 run 2 | 168.53 | 152.18 | 165.31 | 145.65 | 141.92 | 141.83 | 1.16 |
  | x86_64_v3 run 1 | 158.29 | 141.27 | 122.55 | 118.23 | 143.57 | 145.62 | 1.34 |
  | x86_64_v3 run 2 | 177.83 | 132.70 | 124.86 | 117.51 | 124.10 | 121.68 | 1.51 |
  | x86_64_v4 | derived, not measured | | | | | | |

  The spread between runs is about 15%: the best width is not settled beyond "8 is faster than 1 at every level". Your
  own numbers will differ; the step's proof is that W=8 is below W=1 at each level (if not at a level: stop and report).

## 6. Tests and their oracles (9 in `expand_test.zig`; the command's total 47 → 56)

| Test (full name) | Oracle |
|---|---|
| "the docs twin `opamp_subckt`: the old reader's names, its net order, and each value" | the old reader's names (`tools/flat_name.zig:96-110`, from `nldump --text`); its net order (`reader_nets.zig:76-82`); the twin's text; exact arithmetic |
| "the docs twins `divider` and `rc_lowpass`: flat decks, one batch a device" | the twins' text by hand |
| "a port is the node its instance was given; a local is the instance's, named by its path; ground and `.global` nets are shared" | language.md "Names"; `reader_nets.zig:76-82`, by hand |
| "a value is evaluated in the frame of each instance; `temper` is the deck's temperature" | language.md:488-491; E3's frames by arithmetic (19, 30, 13; 15, 20, 11); `temper` 77 × 2 |
| "an instance's `m` multiplies the multiplier of each device below it that takes one, level by level" | the old reader's test re-spelled (`src/frontend/tests/cards.zig:381-421`, ngspice `inpcom.c:4227-4344`); its set (`reader_card.zig:182`); the two writes of 1 (`x4.c1`, `x4.i1`) are this spec's rule 2.3 and decision 3, not the old reader, which wrote no `m` for a product of 1 (`cards.zig:414`, `reader_card.zig:181`) |
| "a value that is no number for some instance is one row at its statement" | `core/diag.zig` title, by hand |
| "a name a flattened one meets again is refused; a design past `rows_max` rows is refused before it is built" | language.md "Names", by hand; the cap by arithmetic: 2^(k+2) instances made after s_k, 2^32 at s30's X2 |
| "every lane width gives the bits of one lane, at every place a block can end" | the `W == 1` instantiation, bitwise |
| "an allocation failure while a design expands is OutOfMemory, with nothing leaked" | `std.testing.checkAllAllocationFailures` |

The opamp by hand (test 1): walk order vin, r1, r2, X1 (e1, r1, c1, e2, ro), rl. Nets where first met: `in` (vin), `inv`
(r1), `out` (r2), X1's ports (0 inv out) nothing new, `x1.int` (e1), `x1.p1` (r1), `x1.drv` (e2): nodes `0 in inv out
x1.int x1.p1 x1.drv`, owners 0 0 0 0 1 1 1. Batches in table order: resistor `r1 (in inv) 1000`, `r2 (inv out) 10000`,
`x1.r1 (x1.int x1.p1)` = 1/(2·3.14159265·10·1e-6) = 15915.494327375638..., `x1.ro (x1.drv out) 10`, `rl (out 0) 10000`;
capacitor `x1.c1 (x1.p1 0) 1e-6`; vcvs `x1.e1 (x1.int 0 0 inv) 200000`, `x1.e2 (x1.drv 0 x1.p1 0) 1`; vsource `vin (in 0)`
with no write (its `dc`, `ac` are E6's). These are E3's hand lines (`E3-templates.md` section 6) with nodes and values.

## 7. Steps

### Step 0: gates (no edit)

`git status --short` prints nothing; `git log --oneline -1` shows `1044987 elab: templates: ...`; the command prints
`All 47 tests passed.`; `loc src/frontend/elab`: production 785, test 1416. Any other result: stop and report.

### Step 1: the expansion

1. `cp $SPEC/E4/step1/src/frontend/elab/expand_test.zig src/frontend/elab/` and
   `cp $SPEC/E4/step1/src/frontend/elab_tests.zig src/frontend/` (one line added: `_ = @import("elab/expand_test.zig");`).
2. RED: the command does not compile:

   ```text
   src/frontend/elab/expand.zig:1:1: error: unable to load "expand.zig": FileNotFound
   src/frontend/elab/expand_test.zig:29:24: note: file imported here
   ```

3. `cp $SPEC/E4/step1/src/frontend/elab/expand.zig $SPEC/E4/step1/src/frontend/elab/template.zig src/frontend/elab/`;
   `cp $SPEC/E4/step1/src/core/diag.zig src/core/`. GREEN: `All 56 tests passed.` Then `$Q test core`:
   `All 161 tests passed.`
4. Probes: `git add -A src` first. For each row: the one-line edit (each old text is unique in its file), the command,
   the named test(s) among the failures, then `git checkout -- <file>`. After all, `git diff --stat` prints nothing.

   | File | Edit | The test that must fail | Printed |
   |---|---|---|---|
   | expand.zig | `x.made[x.base[j] + f.i] = x.next_inst[m];` → `x.made[x.base[j] + f.i] = 0;` | "a value is evaluated in the frame of each instance ..." and "an instance's `m` multiplies ..." | `54 passed; 0 skipped; 2 failed.` |
   | expand.zig | `x.takes[j] = x.multiplied[t] and` → `x.takes[j] = false and x.multiplied[t] and` | "an instance's `m` multiplies ..." | `55 passed; 0 skipped; 1 failed.` |
   | expand.zig | `.vsource, .vcvs, .ccvs, .tline, .mutual => false,` → `.vsource, .vcvs, .ccvs, .tline, .mutual => true,` | "an instance's `m` multiplies ..." | `55 passed; 0 skipped; 1 failed.` |
   | expand.zig | `if (nan and !bad)` → `if (nan)` | "a value that is no number for some instance is one row at its statement" | `55 passed; 0 skipped; 1 failed.` |
   | expand.zig | `if (t.* & bit != 0)` → `if (false)` | "a name a flattened one meets again is refused; ..." | `55 passed; 0 skipped; 1 failed.` |
   | expand.zig | `if (slot.* != .none) return slot.*;` → `if (false) return slot.*;` | the opamp twin, with `expected 0, found 9` (and 8 others) | `47 passed; 0 skipped; 9 failed.` |
   | expand.zig | `if (std.mem.max(u64, &total) <= rows_max) continue;` → `... <= rows_max + 2) continue;` | "a name a flattened one meets again ...; a design past `rows_max` ..." (refused one statement late) | `55 passed; 0 skipped; 1 failed.` |
   | src/core/expr_lanes.zig | `        .add => x + y,` → `        .add => x + y + @as(V, @splat(@as(f64, W - 1))),` | "every lane width gives the bits of one lane ..." with `slices differ. first difference occurs at index 8` | `55 passed; 0 skipped; 1 failed.` |

   (The last probe edits a file outside the section, only to show the differential test sees a lane that is wrong;
   restore it with `git checkout -- src/core/expr_lanes.zig`.)
5. `$Q fmt` and `$Q style` on `src/core/diag.zig src/frontend/elab/expand.zig src/frontend/elab/expand_test.zig
   src/frontend/elab/template.zig src/frontend/elab_tests.zig`: each prints only `Q_EXIT=0`. `loc src/frontend/elab`:
   production 1155, test 1772 (`expand.zig` 365, `template.zig` 338).
6. Commit (`git add src/core/diag.zig src/frontend/elab/expand.zig src/frontend/elab/expand_test.zig
   src/frontend/elab/template.zig src/frontend/elab_tests.zig`):

   ```text
   elab: expand: the templates flattened into core.Design, each value one lane pass over a template's instances

   expand.expand: counts every row from the templates (design_too_large, 5018, past 2^32 - 2,
   before allocating), walks the hierarchy depth first with an explicit stack (nodes where first
   met, names as the instance path joined by dots, one batch per device, owners), then fills the
   number writes a template at a time, highest first: each value is one core.expr_lanes.evalRows
   over every instance of its template, W instances to a lane; W == 1 is the scalar oracle. A
   subcircuit instance's m multiplies, level by level, the multiplier of each device below it
   that ngspice and the old reader multiply (not V, E, H, T, a v= B). A flattened name met again
   is duplicate_name. template.diagAt: the report row, shared.
   Oracles: the old reader's names of docs example opamp_subckt (tools/flat_name.zig:96-110) and
   net order (reader_nets.zig:76-82); its m test (frontend/tests/cards.zig:381-421); the twins
   divider, rc_lowpass by hand; language.md "Names", "Subcircuits"; the W == 1 instantiation,
   bitwise, at 0, 1, W-1, W, W+1, 2W+3 instances; the cap by arithmetic; a failing allocator.
   Red: eight one-line probes (one child for all, no product, the product on V/E, NaN reported
   per value, no duplicate check, a node per meeting, the cap two rows late, a wrong lane).
   Green: $Q test file src/frontend/elab_tests.zig, All 56 tests passed; $Q test core, All 161
   tests passed. src/frontend/elab: 785 -> 1155.
   ```

### Step 2: the lane width, measured

1. `cp $SPEC/E4/step2/src/frontend/elab/expand_test.zig src/frontend/elab/` (the differential test runs at
   `expand.width` and 32 instead of 8 and 32).
2. RED: the command does not compile:
   `src/frontend/elab/expand_test.zig:420:26: error: root source file struct 'elab.expand' has no member named 'width'`.
3. `cp $SPEC/E4/step2/src/frontend/elab/expand.zig src/frontend/elab/` and `cp $SPEC/E4/step2/src/frontend/elab_bench.zig
   src/frontend/`. GREEN: `All 56 tests passed.`
4. Measure: `Q_CPU=x86_64 $Q bench src/frontend/elab_bench.zig`, then `x86_64_v2`, then `x86_64_v3` (each about a minute;
   the last line is `Q_EXIT=0`; a width whose values differ from one lane's ends the run with `error.LaneDiffers`). Each
   prints `instances=20000 devices=160000 runs=9` and one line per W in 1, 2, 4, 8, 16, 32. The W=8 median must be below
   the W=1 median at every level; if not, stop and report the three outputs. Then `Q_CPU=x86_64_v3 $Q asm
   src/frontend/elab_bench.zig`: a `ymm` count above 0. Copy your three W=1 and W=8 medians and the load average
   (`cat /proc/loadavg`) into the commit body where it says `<...>`.
5. `$Q fmt`, `$Q style` on `src/frontend/elab/expand.zig src/frontend/elab/expand_test.zig src/frontend/elab_bench.zig`.
   `loc src/frontend/elab`: production 1157, test 1772; `loc src/frontend/elab_bench.zig`: production 0, test 72.
6. Commit:

   ```text
   elab: expand runs one cache line of f64 to a lane, measured at every x86-64 level this host runs

   expand.width: 8 lanes where the target has an f64 vector, else 1 (the scalar path). The
   differential test runs at that width. elab_bench.zig: expand end to end on 20,000 instances
   of an eight-resistor cell (160,000 devices), W = 1 to 32, each checked bit for bit against
   W = 1. Medians, ns per device, W=1 -> W=8: x86_64 <...>, x86_64_v2 <...>, x86_64_v3 <...>
   (load <...>); x86_64_v4 derived, not measured. q asm: the eval instantiations run vmulpd,
   vdivpd, vblendvpd on ymm.
   Green: $Q test file src/frontend/elab_tests.zig, All 56 tests passed. src/frontend/elab:
   1155 -> 1157.
   ```

## 8. What E4 must NOT do (it belongs to the section named)

- Change `elaborate` or `root.zig`; call `device.build`; pass the real catalog: **E5** (with P4).
- A source's `dc wave ac ...`, `ic=`, `Plan.start`, `bsource` tapes, `Design.tapes ops consts`: **E6** (and E9 for
  `.ic`). `ic=` of a capacitor or inductor stays in the deck row.
- `.model` masters, `Batch.model`, `Design.models`, text and list writes, the `m` set for modelled families: **E7**.
- `mutual`, `cccs`, `ccvs` references to other instances: risk 3 of the plan (no column).
- A tape that reads a swept name, `temper` as a live value, `Plan.live`: **E11** (E4 evaluates `temper` at the deck's
  temperature and asserts no `live` row).
- Shunts, the topology check: **E8**. Monte Carlo draws per instance: **E12** (E4 takes each distribution at its nominal).
- No change to `src/core` beyond the two lines of `diag.zig`; no `docs/` row (E15); no helper, field, `pub` item or test
  this spec does not give.

## 9. Integration, not for the implementer

- Lane, when memory allows: `Q_LANE=1 $Q utest frontend-elab_tests` → `run test 56 pass (56 total)`.
- **The multiplier, unproven until the real catalog (found by review).** (a) That `mfactor` defaults to 1 on every
  device the product reaches, so a write of 1 binds as the old reader's missing key: the old binder takes a missing `m`
  as 1 (`net_passive.zig:104, :124`, `net_card.zig:170`) and `mfactor` has no given flag (`test_descriptor.zig:144`),
  but the real default is VerA's, outside this tree (only fixtures show 1.0: `fakes.zig:69, :116`). (b) An inductor:
  the old path folds `m` into its value as L/m and leaves `mfactor` alone (`net_passive.zig:113-127`); E4 writes the
  product to the inductor's multiplier when the real descriptor resolves one, which scales its branch row, so `i(L)`
  and a `K` coupling can differ. A deck with `m=` on an X card above an inductor, against the old path, decides it
  before E15 (the fake inductor has no multiplier, so no test here sees it). (c) For E7: `hfet1.va:68`, `hfet2.va:80`
  declare an `m` that is a knee-shape parameter (default 3.0), not a multiplier; `resolve("m")` before `mfactor`
  would multiply it: E7 must exclude it from `takesProduct`.
- **For E5 (with P4, P3).** `elaborate(arena, deck: *Deck, devices: anytype)`: after `declare`, when no error row,
  `template.compile(arena, deck, &declared, devices)`; when no error row, `expand.expand(expand.width, arena, deck,
  &declared, &templates, devices)`; `diags` = declare's ++ compile's ++ expand's; `design` = the expansion's with
  `tnom_c`. Its callers pass `device.catalog.builtins` and a `var` deck. The first compile of `expand` against the real
  `Descriptor` (`resolve` returns `?params.ParamId`; `pins_shown: u8`) is that `$Q check`. Then the plan's oracle: the
  bound semantic hash of `opamp_subckt`, `divider`, `rc_lowpass` (`prepdump` over `docs/examples/*.sp` against the
  twins, `tools/golden.sh pairs`); of `diode_iv`, `bjt_bias`, `cmos_inverter` after E7.
- **Facts only a run with the real catalog settles:** (1) that every device the product reaches defaults its `mfactor`
  (or own `m`) to 1, so the write E4 appends for an instance nothing multiplies (value 1) binds as the old reader's absent
  key did (old: no `m` at all, `reader_card.zig:181`); (2) that the semantic hash orders nodes and batches the way this
  walk does (old card order); (3) `x86_64_v4` speed (the release job).
- **For E6.** Sources' typed settings go through `template.typed` (E3 section 9) and arrive here as ordinary `Key` rows:
  no change to `expand.zig`. A behavioural tape (`Design.tapes`) is per expanded instance: `made[base[j] + i]` gives the
  batch row.
- **For E7.** `takesProduct`'s `.modelled` prong becomes the family rule (old letters `d q j z m` take it); `Batch.model`
  is written in `walk` (one more column of `Cols`).
- **For E11.** `eval`'s `.temper` column becomes the live temperature and `Columns.live` the swept values; the `live`
  assertion goes.

## For the translator (SPRack)

10. An X card's `m` on a subcircuit whose devices are V, E, H, T or a `v=` B: those devices are not multiplied (as in
    ngspice); a deck that relied on HSPICE multiplying them needs explicit copies.
11. A top-level node or instance name with a dot that equals a flattened name (`x1.q` beside `X1`'s local `q`): the old
    reader merged them into one net (it interned by name, `reader_nets.zig:80-82`); the language refuses it
    (`duplicate_name`). Rename the top-level one.

## 10. Decisions taken here (for the lead)

1. **372 production lines against 280.** What could leave, each with its price: the duplicate-name refusal (−14 with
   `taken`; two names would be silently one node or two instances of one name); the exact pre-count and
   `design_too_large` (−20; a 2^32 hierarchy would fail as `OutOfMemory` or wrap a `u32`); the `bsource` prong (−1, then
   an `i=` B is not multiplied). The walk, the counting by heights and the value pass are the section.
2. **Batch rows in walk order** (the old card order), not grouped by instance statement: one table `made` maps
   (statement, instance) to the row, so the lanes still run over a template's instances in instance order.
3. **The multiplier write for every instance of a multiplied template**, 1 where nothing above multiplies: the write
   count per statement is fixed by the templates, so every table is sized once (fact 1 of section 9 to confirm).
4. **NaN marks "not set" in a frame column**; a set value that is NaN is reported where it is set first (2.2).
5. **`temper` is `.option temp`, else 27**, until E11 makes it live; a distribution is its nominal (as E2).
6. **A new code `design_too_large` (5018)** rather than a reuse of `out_of_range`: the row names a hierarchy, not a value.
7. **`width` is one cache line of `f64`**, not A4's `8 × suggestVectorLength`: the bench found 8 lanes faster than one at
   all three levels and no width consistently faster than 8.
8. **`elaborate` is not wired** (correction 7).

## 11. Owner questions (recorded, not decided)

- Which devices take `m=` (README section 7): E4 keeps the old reader's set (2.3); a multiplied voltage source would
  change its `i()`. The choice is one `switch` in `takesProduct`.
- Monte Carlo and mismatch with `m=`: E4 makes a product and draws nothing; m copies would draw m times (E12).

## 12. E4b: conditional bodies (the follow-up; lands before the swap; no corpus deck needs it: 0 of 1,097)

E3 refuses an `.if` chain in a `.subckt` body (`misplaced`); the old reader chose the arm per instance
(`reader_expand.zig:116-127`).

**Data.** `template.zig` gains one table and one column:

| Table | Row | Columns | Written |
|---|---|---|---|
| `Templates.guards` (MultiArrayList) | one arm of one chain of a body | `cond: Key` (`number`/`tape` over the template's slots, like a setting; `.else` is the constant 1), `prior: u32` (the guard of the arm before it in the chain, `rows.none` for the `.if`), `outer: u32` (the guard of the arm the chain stands in, `rows.none` at the body's top) | `Compiler.template`'s body walk |
| `TInst.guard: u32` | | the innermost arm the instance stands in; `rows.none` (the sentinel) for no guard | `Compiler.instance` |

An arm is **taken** for instance i iff its `outer` is taken, its `cond` is not 0 for i, and no `prior` arm is taken. A
`.param` in an arm stays refused (`misplaced`): a slot defined in one arm only would have no value in the others, and a
condition that reads it would need E2's `conditional_name` rule per instance. A NaN condition is `not_a_number` and
false (E1 decision 5).

**E3 lines that change.** `template.zig` body walk (`while (s < ends[stmt])`, the second loop): an `.if`/`.elseif`/`.else`
pushes its guard (compiled by `c.value(s, bits)`) and walks its block, an explicit stack of at most 64 (the reader's
nesting cap, `esp/statements.zig:253`); `Compiler.instance` writes `guard`; the `misplaced` test row for `.if 1 { ... }`
in "a subcircuit that cannot be compiled ..." becomes an accepted body. About +35 lines.

**E4 lines that change.** The counts are no longer from the templates alone: `size` and `values` merge into one pass by
height. Per template, after its frame: each guard's `cond` is one `evalRows` over the template's instances (the lane
axis), and `taken[g][i]` a byte column by the rule above (in guard order, `prior` and `outer` already filled). A
guarded statement's instance i makes nothing when its guard is not taken: `made[base[j] + i] = rows.none`, the child's
count grows only by taken instances, and the device's batch rows, writes and nodes are counted after the guards. The
walk skips a `made` of `rows.none`; a local net that only a skipped instance meets is never made. The values of a
device are computed in the merged pass into a per-statement column and copied to the batch rows in the walk. About +60
lines.

**Tests** (oracles by hand; the old reader's per-instance choice, `reader_expand.zig:116-127`, re-spelled): E3: a chain
in a body compiles to guards and guarded rows; nested chains get `outer`. E4: `.subckt s (p) a=1 { .if a > 2 { R1 (p 0)
resistor r=1 } .elseif a > 1 { C1 (p 0) capacitor c=1 } .else { L1 (p 0) inductor l=1 } }` with X1 a=3, X2 a=2, X3 a=1:
x1.r1, x2.c1, x3.l1 and nothing else; a local net only an untaken arm names is no node; a NaN condition is one row; the
differential test with a guard over a lane boundary (taken for even instances only). Estimate: +95 production lines,
5 tests.

## 13. Stop rules

A mismatch with this spec (a total, a RED message, a probe that does not fail, a `loc` count, a bench where W=8 is not
below W=1), a test that fails, a compile error, anything unclear: stop, report the file, the line, the command and its
output, and wait. Never edit a test or an assertion to pass, never skip a test, never start section 8's work.

Final report (at most 15 lines): one line per step (commit hash, subject, tests N of N); `loc src/frontend/elab`; the
bench medians you measured; every question asked and its answer; anything not done.
