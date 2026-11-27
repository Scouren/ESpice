# Spec E3: templates

Read `RULES.md` in this directory first, then all of this file. Zig is 0.18.0-dev.349.

- Section: **E3** of `E-elaborator-plan.md` part 4 (line 239). It builds on E1 and E2 (`E1-root-declare.md`,
  `E2-globals-functions.md`), which must be complete in the tree.
- Worktree `.`, the branch your launch prompt names (E2's).
- Spec author: `spec-e1` (message this name with any question); if it does not answer, `main`.
- `$SPEC` = this directory. `$SPEC/E3/step1`, `step2` hold the byte-exact files of the two steps at their paths in the tree;
  `$SPEC/E3/globals.diff` and `globals_test.diff` are step 1's changes against E2's staged text (for step 0's outcome B).
- Files owned. Created: `src/frontend/elab/testing.zig`, `template.zig`, `template_test.zig`. Replaced by a staged version:
  `src/frontend/elab/globals.zig`, `globals_test.zig` (step 1). One line added: `src/frontend/elab_tests.zig` (step 2).
  Nothing else: not `declare.zig`, not `root.zig`, not `src/core`, not `src/device`, not `src/frontend/esp`, not `build.zig`.

## The first question, answered: E3's tests run with the light tools

1. **Yes.** `$Q test file src/frontend/elab_tests.zig` (the 3 GB quick test; the module has one dependency, `core`: `bin/q:120`)
   compiles and runs everything E3 adds. No `$Q check`, no lane run, no generated model.
2. **Why the catalog cannot be imported.** `Descriptor` is plain data (`src/device/catalog/descriptor.zig:150-200`; it imports
   `std`, `core`, `params.zig`: `:29-34`), but it stands outside the module rooted at `src/frontend/`, and a file is in one
   module only. The real table is `device.catalog.builtins` (`src/device/catalog.zig:52`), whose file imports `device_abi` and
   the VerA-generated `models` (`:19`, `:24`): the 88-model build this machine cannot run.
3. **The arrangement: `compile(..., devices: anytype)`.** The table is a comptime-typed argument. E3 reads three fields and
   one method of a row: `primitive`, `pins_shown`, `pins_required`, `resolve(key)` (`descriptor.zig:152, :162, :164, :193`).
   The real `Descriptor` has exactly these; the tests pass `fakes`, seven rows of a 12-line `Fake` in `template_test.zig`.
   Rejected: a plain view table (it needs an adapter that re-implements `resolve`'s "a host key wins", a second lookup that
   can drift, and a wrong ordinal is a wrong number with no error); a named module (`$Q test file` gives none); a request
   table answered by the caller (two phases, more code, no second caller).
4. **The real wiring, and who does it.** `template.compile(arena, &deck, &declared, device.catalog.builtins)`. `Master.ix` of
   a device is the row, which is a built-in's `core.DeviceType` (`src/core/ids.zig:14-17`, `descriptor.zig:357`). **E4, with
   P4**, adds `devices` to `elaborate` and makes the call (E3 leaves `root.zig` alone: nothing reads `Templates` before
   E4). **E7** extends the table with runtime-loaded modules and resolves `.model` masters. The first compile of the generic
   code against `Descriptor` is E4's `$Q check`.
5. `Descriptor.pins()` (now `descriptor.zig:184`) is not called: an instance's nodes are written in the master's port order
   (`docs/using/language.md:217`), so E3 checks the count and stores them in written order.

## 0. Hard facts

1. Only the wrapper runs Zig, one command at a time, from the top of the worktree:

   ```sh
   Q=handoff/bin/q
   SPEC=handoff/spec
   $Q test file src/frontend/elab_tests.zig                # "the command"; green ends `All N tests passed.` then `Q_EXIT=0`
   $Q fmt <files> ; $Q style <files>                       # clean prints only `Q_EXIT=0`; `$Q fix <file>` when fmt lists a file you created
   python3 -I $SPEC/../bin/loc src/frontend/elab           # the production-line count a step states
   ```

   Never `$Q check`, `$Q utest`, `zig` or `nix`: this section changes no build file, and the command compiles every source it adds.
2. **The author could not compile** (no Zig, the lead's rule); every std call was read in the pinned std
   (`MultiArrayList.set`, `get`, `shrinkRetainingCapacity`: `lib/std/multi_array_list.zig:315, :322, :585`). E1's licence
   holds: a line the COMPILER rejects, in a production or a test file, you respell (RULES "Always 3"), changing neither
   behaviour nor what an assertion checks, and list it (file, old, new, the message) in your report; a test that COMPILES and
   fails is never edited: stop and message the author; two failed tries at one line: stop and message. Likely respellings,
   should the compiler ask: `if (p == .modelled)` → `if (comptime p == .modelled)`; `break @intCast(k)` → `break @as(u32,
   @intCast(k))`; `return .{ .number = n.value };` → `return globals.Value{ .number = n.value };`; in a test, `&.{ x, nan, nan }`
   with a runtime `x` → a named `[_]f64{ ... }` and its address; `for (devices, 0..) |*d, k|` → `|d, k|`.
3. One commit per step, the subject and body given, then this last line exactly:
   `Claude-Session: https://claude.ai/code/session_01FGvVFSyY1PbWhiZHHx1M1j`

## 1. Plan corrections (the spec is built on these)

| # | The plan says | Fact | This spec |
|---|---|---|---|
| 1 | ceiling 220 production lines | measured with `loc`: **353** (`template.zig` 333, `globals.zig` 171 → 191). By part: row types and constants 66, state 15, the template walk 65, an instance 47, a subcircuit instance's settings 25, own-parameter order 28, nets 12, device key 9, value 13, report 10, entry 21, typed keys 22. It replaces `reader_frame.zig` 115 and `reader_expand.zig` 123 with E4, and `reader_nets.zig`'s `netOf` | the cut list is in section 10, decision 1; all of it together leaves about 290 |
| 2 | "`NetRef` (ground, port k, local k, global k)" | two bits of kind leave 30 for the row, and 2^30 names is not provably out of reach (`core/intern.zig:41`: under 2^30 + 2^25) | one bit: `frame` (port k is row k, local k is row `ports + k`) or `shared` (ground is row 0, a `.global` net row 1 + its name's id); the bound is proved in `NetRef`'s comment |
| 3 | "ports in the descriptor's pin order (`Descriptor.pins`, descriptor.zig:157)" | it is `:184`, and nothing needs reordering (answer 5 above) | pins in written order; the count against `pins_required..pins_shown`, or the `.subckt`'s ports |
| 4 | "each key resolved to its ordinal once (`Descriptor.resolve`)" | the language's keys are not all the device's: `vccs gm=` is the device's `gain` (`models/vccs.va:24`); `m` is `mfactor` unless the device declares `m` (`D-catalog.md:1120-1122`, `src/device/catalog/params.zig:191-200`) | a comptime table `typed` for the six primitives of E4's row list; the open settings by their own spelling; the `m` rule in `key` |
| 5 | "Depends: E2, P3" | answer 3: no catalog is linked | depends on E2 only; P3 is needed at E4 |
| 6 | E2's spec, section 6: E3 "makes `put` public" | a caller needs the settled result (a number or a kept tape), not rows on the scope's output | `Scope.value(bits, slots)` and the public `bitsOf`; `number` is now `value` with no slot; `put` stays private |
| 7 | "each `.subckt` compiled once" | a library defines thousands of subcircuits a deck does not use, with masters it does not define | compiled once, and only when an instance reaches it; the top level is template 0, which E4 instances |
| 8 | oracle: "bound semantic node lines and card names of `opamp_subckt`" | needs `prepdump`, E4 and the catalog | the same lines by hand: a reference expansion in words in the test (`flat`), against the old reader's recorded names (`tools/flat_name.zig:96-110`); the hash is integration's |
| 9 | (not said) | a default may read other own parameters, in any written order (the old reader read a default when asked: `reader_expand.zig:54-57`) | `Templates.slots` holds each template's parameters in an order where a default reads only rows before it |

## 2. The rules

### 2.1 Scope: own, then global (D4 (2); `language.md:488-491`)

A name is **own** to a `.subckt` when its header gives it (`key=default`) or a `.param` of its body defines it. The top level
owns nothing: its `.param`s are the globals of E2.

| A value read | Where it stands | A name in it is | Guide |
|---|---|---|---|
| a setting of an instance, or a default | in `.subckt` S, and S owns the name | S's slot: the tape row `slot k` | `:489` "its own subcircuit first" |
| the same | in S, S does not own it, the top level defines it | the global: its number, or its kept tape (E2 `Scope.read`) | `:489` "then at the top level" |
| the same | neither owns it | refused: `undefined_name` | |
| a setting of an instance | at the top level | the global | `:488` |
| the VALUE of `X2 (p) leaf a=b` | in S | read in S (`b` is S's); the KEY `a` names leaf's parameter | `:470-471` |
| a `.func` body, called from S | defined at the top level | its formals, then the global: never S's own name (E2 rule 10) | `:491` |
| a name the subcircuit that HOLDS the instance owns | read inside the instanced subcircuit | not visible: the global, or `undefined_name` (decision 5) | `:489` |

How it uses E2: `template.zig` keeps one column `own` (per name: its slot in the template being compiled, else `rows.none`)
and calls `Scope.value(bits, own)` (step 1). `Scope.expand` resolves a `param` row as: a formal of the function being expanded;
else `slots[name]` → a `slot` row (`core/expr.zig:47`); else `Scope.read` (the global). `Scope.fold` and `Scope.call` pass no
slots, so a global's definition and a function's body never see one. A literal value skips the scope
(`Deck.number`, `esp/rows.zig:185`): the usual setting of a flat deck costs no tape and no constant.

Own parameters: slot k is the k-th as written, the header's first, then the body's. An instance sets a header's parameter by
its slot; a body's `.param` is not an instance's to set. A name owned twice is `duplicate_name` (the top level's "later wins"
is not a subcircuit's). Defaults may read one another in any order: `place` emits each row after the rows its default reads
(depth-first, at most `globals.depth_max` = 64 reads deep, else `too_deep`; a default that reads itself is `cyclic_parameter`).
A body's `optimize(...)` stands at its initial value, as a global's does (E2).

### 2.2 Nets

A node name resolves in this order (the old reader's: `src/frontend/Netlist/reader_nets.zig:76-82`): a port of the template or
a local already met; else ground (`0`, `gnd`, `ground`: `language.md:82-83`); else a `.global` net (`Declared.global`); else a
new local, numbered in first-seen order. So a port named `gnd` or like a `.global` net is the port. A port named twice is
`duplicate_name`. At the top level there are no ports: every net is a local of template 0, ground, or shared.

### 2.3 Masters, pins, settings

| Instance | Master | Pins | Settings compiled to `Key` rows |
|---|---|---|---|
| a primitive (`inst.prim`) | the table row whose `primitive` is the primitive's name; none: `unknown_master` | `pins_required <= n <= pins_shown`, else `port_count` | the typed keys of `typed` (below), then every open setting (`rest`) through `resolve`; `m`: the device's own `m`, else `mfactor`; none: `unknown_parameter` |
| `Declared.master[name]` is a `.subckt` | its template, asked for on first sight | exactly its ports, else `port_count` | each key is a header parameter, by its place there; `m`, when the header declares none: the instance's multiplier, a row with the reserved key `multiplier` (decision 4); any other key, and `off`: `unknown_parameter`; a string value: `wrong_kind` |
| `Declared.master[name]` is a `.model`, or nothing | `unknown_master` (a model: KNOWN GAP until E7) | | |

`typed`: resistor `r`→`r`; capacitor `c`→`c`; inductor `l`→`l`; vcvs `gain`→`gain`; vccs `gm`→`gain`; tline `z0 td f nl` as
spelled. Every other typed field (`ic`, a source's `dc wave ac ...`, `probe`, `inductors`, `v`, `i`, `k`, cccs and ccvs gains)
stays in the deck row, reached by `TInst.stmt`, for E4, E6 and risk 3. Two instances of one template with one name:
`duplicate_name` (`language.md:88-89`; names ignore case, `:66-67`). A value with no number is reported with the scope's code.

### 2.4 Bodies and hierarchy

A `.subckt` body is its direct statements (a nested block is stepped over by `Stmt.end`). Instances and `.param` are compiled;
`.model` is left for E7; **every other statement is `misplaced`** (an `.if` chain, a nested `.subckt`, `.include`, `.func`, an
analysis: decisions 2, 3). The top level's statements are `Declared.order`: only its instances are read here.
Subcircuit instances nest `depth_max` = 32 levels below the top level (`language.md:472`; old: `reader_expand.zig:38`). A
template is compiled depth-first after its parent's rows; each records `height`, the levels below it, so an already compiled
template reached again one level lower is still checked. One level too many, or a subcircuit that reaches itself:
`hierarchy_too_deep` at the instance, and that child is not entered.

## 3. Data shapes (`template.zig`; the staged file is the text)

Six questions. **What:** the reached templates and their instance statements, compiled; nothing per expanded instance.
**How much:** `TInst` rows <= instance statements of the deck (a statement is in one template); pins <= `Deck.nodes`; a flat
1M-device deck is 1M `TInst` (22 bytes of columns), about 2.5M pins (4 bytes) and 2M keys (20 bytes). **Written:** once, by one
owner (`Compiler`), append-only. **Read:** by E4, once per instance of the template: all pins of one `TInst`, then its keys, in
row order. **Together:** `key`, `number`, `tape` of one setting; the pins of one instance. **Lifetime:** the arena's; immutable
after `compile`.

| Table (SoA: `std.MultiArrayList` or one list) | Row | Columns and widths | Hot or cold |
|---|---|---|---|
| `list` | a template; row 0 the top level | `stmt u32` (`rows.none` = top), `ports u32`, start and count of its runs in `locals`, `slots`, `insts` (`u32` each), `height u8` | cold |
| `locals` | a local net | `core.Name` | cold (names only) |
| `slots` | an own parameter, in evaluation order | `Key`: `key u32` = its slot, `number f64`, `tape Span` | hot |
| `insts` | an instance statement | `stmt u32`, `master Master`, `pins u32`, `n_pins u16`, `keys u32`, `n_keys u32` | `stmt` cold, rest hot |
| `pins` | a node of an instance | `NetRef` (4 bytes) | hot |
| `keys` | a setting | `Key`: `key u32` = `ParamId` ordinal or the child's slot, `number f64`, `tape Span` | hot |
| `diags` | a problem | `core.Diag` | cold |

Handles and sentinels: `NetRef` and `Master` are `packed struct(u32)` with a one-bit kind and a `u31` row, size asserted at
comptime; `rows.none` marks the top level's `stmt`; a constant has `tape.len == 0`; a value with a tape has `number` NaN unless
it only draws. A tape is rows of `Declared.scope.kept` over `Declared.scope.out.consts`: one pool with the globals' tapes.
Existence, not flags: a setting an instance does not give has no row.

| Capacity | Bound | At the bound |
|---|---|---|
| `NetRef.ix`, `Master.ix` (`u31`) | ports < 65,536 (only an instance that fits asks for a template; `esp/statements.zig:206`), locals and templates <= names < 2^30 + 2^25 | cannot be reached; every narrowing is a checked `@intCast` |
| row counts (`u32`) | the reader's own `u32` handles: `Stmt.row`, `Instance.nodes` (`esp/rows.zig:57-82`) | the reader's bound |
| subcircuit levels | `depth_max` = 32 | `hierarchy_too_deep` |
| own parameters read through one another | `globals.depth_max` = 64 | `too_deep` |
| rows of one value | `globals.ops_max` (E2) | `too_deep` |
| memory | the arena | `error.OutOfMemory`, nothing else fails |

Scratch, all sized once from the name count: four per-name columns (`net`, `own`, `seen`, `asked`); after each template only
the entries it wrote are cleared (the names in `nets`, `params`, its `insts`), never the whole column.

## 4. Public surface and contracts

```zig
// globals.zig (step 1)
pub const Value = struct { number: f64, tape: core.expr.Span = .{} };
pub fn value(s: *Scope, bits: u32, slots: []const u32) Allocator.Error!?Value   // null: `s.refusal` says why
pub fn bitsOf(val: anytype) u32                                                 // was private
// template.zig (step 2)
pub const depth_max = 32;
pub const multiplier: u32 = rows.none;   // `Key.key` of a subcircuit instance's `m`; no row means 1
pub const NetRef = packed struct(u32) { ix: u31, table: enum(u1) { frame, shared }, pub const ground: NetRef };
pub const Master = packed struct(u32) { ix: u31, kind: enum(u1) { device, template } };
pub const Template = struct { stmt, ports, locals, n_locals, slots, n_slots, insts, n_insts: u32, height: u8 };
pub const TInst = struct { stmt: u32, master: Master, pins: u32, n_pins: u16, keys: u32, n_keys: u32 };
pub const Key = struct { key: u32, number: f64, tape: core.expr.Span = .{} };
pub const Templates = struct { list, locals, slots, insts, pins, keys, diags };
pub fn compile(arena: Allocator, deck: *const Deck, declared: *Declared, devices: anytype) Allocator.Error!Templates
```

Every doc comment, assertion and loop bound is in the staged files. Each new function has two or more assertions (`typed`
checks at compile time that each language key is a setting of its primitive). Loops: one pass
per statement of a block (`s = ends[s]`, which only grows), per row of a default, per header parameter, per file; two
recursions, each under a named cap (`template` under `depth_max`, `place` under `globals.depth_max`). `declared` is mutable
because its scope settles values and grows by the tapes kept; nothing else of it is written.

## 5. Diagnostics (all existing codes; no new one; no docs row before E15)

| Code | When | `at` | `arg` |
|---|---|---|---|
| 5001 `unknown_master` | no table row for the primitive; a master that is no `.subckt` | the instance | the master's name (0 for a primitive) |
| 5002 `port_count` | section 2.3 | the instance | 0 |
| 5003 `unknown_parameter` | section 2.3 | the instance | the key's name (0 for a typed key, for `off`) |
| 3008 `wrong_kind` | a string for a subcircuit's parameter | the instance | the key's name |
| 3017 `duplicate_name` | an instance name, a port, an own parameter, twice in one template | the second instance; the `.subckt`; the defining statement | the name |
| 3011 `misplaced` | section 2.4 | the statement | 0 |
| 5007 `hierarchy_too_deep` | section 2.4 | the instance | 0 |
| 5006 `cyclic_parameter`, 2004 `too_deep` | own parameters, section 2.1 | the defining statement | the parameter |
| 5004, 5005, 5008, 3009, 3010, 5017 | a value the scope refuses, or a constant NaN (`not_a_number`) | the statement that holds the value | the scope's |

`file` is the file whose run of statements holds the row (`esp/root.zig:70-72`). Rows are in compile order: a template's own,
then each child's, depth-first.

**SIMD first.** Compiling templates has no lane axis. Each statement's result depends on what the statements before it wrote
to the per-name columns (a local's frame row is the count of locals met before it; a name is a duplicate only after a first),
the rows are heterogeneous, and the pass runs once per template, not once per instance. No `@Vector`, no assembly probe, no
speed claim. Its loops over plain rows (four `@memset`s, a scan of three ground ids, the clearing of the entries a template
wrote, which is a scatter) are left to the compiler. The lane axis is E4's: one `Key` tape evaluated for all instances of
its `TInst` at once, which is why a tape reads `slot` rows of a frame column and never a name.

## 6. Tests and their oracles (14: one in `globals_test.zig`, thirteen in `template_test.zig`)

| Test (full name) | Oracle |
|---|---|
| "a value over a subcircuit's own parameters: a name is its slot first, then the scope's" | `language.md:488-491` by hand: `slot0 slot1 mul 3 add`; `slot1 5 mul`; 6 |
| "the top level is template 0: its nets, its instances, their pins and their settings" | `language.md:214-219, :82-83, :500` and the table `fakes`, by hand |
| "the docs twin `opamp_subckt`: the names its hierarchy flattens to, and each template's rows" | the old reader's names, recorded from `nldump --text` (`tools/flat_name.zig:96-110`); the twin's text by hand; exact arithmetic (R1 = 10^12/62831853, tolerance 1e-12) |
| "a name is its own subcircuit's first, then the top level's" | section 2.1's table by hand; frames by arithmetic (19, 30, 13; 15) |
| "own parameters are placed after the ones their defaults read, in whatever order they are written" | by hand; the old reader's lazy defaults (`reader_expand.zig:54-57`); frames (8, 4, 3, 3) and (20, 10, 3, 3) |
| "a port's name is the port before it is ground or a `.global` net; a local is its own template's" | `reader_nets.zig:76-82` |
| "an instance's `m` is its subcircuit's multiplier, unless the header declares `m`" | the old reader's test of the same deck (`src/frontend/tests/cards.zig:381-421`, from ngspice's inpcom.c:4227-4344) |
| "a subcircuit is compiled once, and only when an instance reaches it" | by hand; names compared, never counts |
| "an instance that cannot be compiled is refused with its code" | the titles in `core/diag.zig`; `language.md:88-89, :66-67` |
| "a subcircuit that cannot be compiled is refused with its code" | the titles in `core/diag.zig`; `language.md:390, :488-489` |
| "subcircuits nest `depth_max` levels; one more, or a subcircuit that reaches itself, is refused" | `language.md:472`; the old cap's test (`src/frontend/tests/cards.zig:504-520`); the named cap, both sides |
| "a default reads other own parameters `globals.depth_max` deep; one more is refused" | the named cap, both sides |
| "the docs twin `include_lib`: a problem is reported in the file its statement stands in" | the twin's three files by hand |
| "an allocation failure while templates compile is OutOfMemory, with nothing leaked" | `std.testing.checkAllAllocationFailures` |

Hand-derived lines of the twin (`tests/lang/examples/opamp_subckt.esp`), which the second test asserts and E4 must reproduce
as `Design` rows: cards and their nodes `vin (in 0)`, `r1 (in inv)`, `r2 (inv out)`, `x1.e1 (x1.int 0 0 inv)`,
`x1.r1 (x1.int x1.p1)`, `x1.c1 (x1.p1 0)`, `x1.e2 (x1.drv 0 x1.p1 0)`, `x1.ro (x1.drv out)`, `rl (out 0)`; nodes `in inv out
x1.int x1.p1 x1.drv` and `0`. Template `opamp`: ports `inp inn out` = frame rows 0-2, locals `int p1 drv` = rows 3-5, slots
`a0 fp rout` = 0-2 with defaults 100000, 10, 10; X1's frame is (200000, 10, 10). Two tests carry `KNOWN GAP (E7)` in a
comment: a `.model`'s instance (`nch`; `dlib` of the twin `include_lib`) is `unknown_master` until E7, which deletes those rows.

## 7. Steps

### Step 0: gates (no edit)

1. `git status --short` prints nothing. `git log --oneline -2` shows E2's commits (`elab: declare reads the global scope; ...`
   on top of `elab: the global scope: ...`). The command: `All 33 tests passed.` `loc src/frontend/elab`: production 432,
   test 806. Any other result: stop and message.
2. `diff src/frontend/elab/globals.zig $SPEC/E2/step1/src/frontend/elab/globals.zig` and
   `diff src/frontend/elab/globals_test.zig $SPEC/E2/step2/src/frontend/elab/globals_test.zig`.
   **Outcome A**, both print nothing: step 1 copies the staged files. **Outcome B**, one prints (E2's implementer respelled
   a line): for that file, in step 1, instead of `cp`: `patch --dry-run -p1 < $SPEC/E3/<name>.diff`, and when it reports
   no failed hunk, the same without `--dry-run`. A failed hunk: stop and message, with the hunk.

### Step 1: the scope gives a value over a subcircuit's own parameters

1. `cp $SPEC/E3/step1/src/frontend/elab/testing.zig src/frontend/elab/` and the staged `globals_test.zig` (outcome A: `cp
   $SPEC/E3/step1/src/frontend/elab/globals_test.zig src/frontend/elab/`; B: the patch).
2. RED: the command does not compile: the new test calls `s.value`, which `Scope` does not have.
3. The staged `globals.zig` (A: `cp $SPEC/E3/step1/src/frontend/elab/globals.zig src/frontend/elab/`; B: the patch). GREEN:
   `All 34 tests passed.` E2's 14 tests of the scope pass unchanged: `number` is `value` with no slot.
4. Probes: `git add src/frontend/elab` first. For each row: the one-line edit in `globals.zig`, the command, the named test
   among the failures, `git checkout -- src/frontend/elab/globals.zig`. After both, `git diff --stat` prints nothing.

   | Edit | The test that must fail | With |
   |---|---|---|
   | `if (reads.frame or reads.live or reads.temper or reads.draws) {` → `if (reads.live or reads.temper or reads.draws) {` | "a value over a subcircuit's own parameters ..." | expected `slot0 slot1 mul 3 add`, found an empty string |
   | `.{ .code = .slot, .a = names.slots[op.a] }` → `.{ .code = .live, .a = names.slots[op.a] }` | the same | found `live0 live1 mul 3 add` |

5. `$Q fmt`, `$Q style` on the three files. `loc src/frontend/elab`: production 452, test 856.
6. Commit:

   ```text
   elab: the scope gives a value over a subcircuit's own parameters: a slot first, then the global

   Scope.value(bits, slots) expands a value with each own parameter as the row `slot k` and
   every other name through the scope, and returns its number, or the tape it keeps when it
   reads a slot, a swept name, `temper` or a distribution. A global's definition and a
   function's body see no slot. number() is value() with no slot; bitsOf is public.
   elab/testing.zig: a tape as words, and the frame a tape is evaluated in (test support).
   Oracle: language.md:488-491 by hand.
   Red: two one-line probes (a slot tape not kept, a slot read as a swept name). Green:
   $Q test file src/frontend/elab_tests.zig, All 34 tests passed. src/frontend/elab: 432 -> 452.
   ```

### Step 2: templates

1. `cp $SPEC/E3/step2/src/frontend/elab/template_test.zig src/frontend/elab/`. In `src/frontend/elab_tests.zig` add the line
   `    _ = @import("elab/template_test.zig");` after the `globals_test.zig` line (outcome A: the file then equals
   `$SPEC/E3/step2/src/frontend/elab_tests.zig`; check with `diff`).
2. RED: the command does not compile: `template_test.zig` imports `template.zig`, which is not there.
3. `cp $SPEC/E3/step2/src/frontend/elab/template.zig src/frontend/elab/`. GREEN: `All 47 tests passed.`
4. Probes, as in step 1, on `src/frontend/elab/template.zig` (each old text is unique in it):

   | Edit | A test that must fail | With |
   |---|---|---|
   | `if (std.mem.findScalar(u32, &c.ground, n) != null) return` → `if (false) return` | "the top level is template 0 ..." | `gnd` pins become frame rows |
   | `std.mem.eql(u8, text, "m")` → `false` | "the top level is template 0 ..." | expected 0 problems, found 1 |
   | `if (op.code == .param and c.own[op.a] != rows.none)` → `if (false and c.own[op.a] != rows.none)` | "own parameters are placed after the ones their defaults read ..." | the slots in written order |
   | `if (depth == depth_max or` → `if (depth + 1 == depth_max or` | "subcircuits nest `depth_max` levels ..." | expected 0 problems, found 1 |
   | `c.seen[name] = true;` → `c.seen[name] = false;` | "an instance that cannot be compiled ..." | no `duplicate_name` row |
   | `== c.m) multiplier else {` → `== c.m and false) multiplier else {` | "an instance's `m` is its subcircuit's multiplier ..." | expected 0 problems, found 3 |

5. `$Q fmt`, `$Q style` on `src/frontend/elab/template.zig src/frontend/elab/template_test.zig src/frontend/elab_tests.zig`.
   `loc src/frontend/elab`: production 785, test 1416.
6. Commit:

   ```text
   elab: templates: the top level and each reached .subckt compiled once into rows

   template.compile: per template its local nets and its own parameters in the order to
   evaluate them; per instance its master (a row of the device table, or a template), each node
   as a NetRef (a row of the instance's frame, or of the shared nets), each setting as the
   ordinal its master knows it by with a number or a tape over the template's slots. A name is
   its own subcircuit's first, then the top level's. The device table is a comptime argument:
   the catalog's Descriptor rows, or a test's. `m` on a subcircuit's instance is its multiplier,
   one reserved key, unless the header declares `m`. Nothing is expanded. Bounds: 32 levels, 64
   reads.
   Not yet: a model's instance (E7), an .if or a nested .subckt in a body (refused: misplaced).
   Oracles: the old reader's names of docs example opamp_subckt (tools/flat_name.zig:96-110);
   language.md "Instances", "Subcircuits", "Parameters and functions" by hand; reader_nets.zig's
   net order; core/diag.zig's titles; the caps, both sides; a failing allocator.
   Red: six one-line probes (ground a local, no mfactor, defaults in written order, the cap one
   level early, a duplicate name kept, no multiplier). Green: $Q test file
   src/frontend/elab_tests.zig, All 47 tests passed. src/frontend/elab: 452 -> 785.
   ```

## 8. What E3 must NOT do (it belongs to the section named)

- Expanding an instance, node ids, `Design` rows, card and node names, evaluating a tape for instances, `m` across levels:
  **E4**. `ic=`, `Plan.start`: **E4**. Adding `devices` to `elaborate`, any edit of `root.zig`: **E4**.
- `.model` masters, local models, bins, `.hdl` modules, string and list values of devices: **E7**. Sources, waves, `bsource`
  tapes, nodes a behavioural tape reads: **E6**. `mutual`, `cccs`, `ccvs` references: risk 3.
- An `.if` chain, a nested `.subckt`, an `.include` in a body: refused here; no owner yet (decisions 2, 3).
- No change to `declare.zig`, `src/core`, `src/device`, `src/frontend/esp`, `build.zig`, docs; no new diagnostic code; no
  helper, field, `pub` item or test this spec does not give.

## 9. Integration, not for the implementer

- Lane, when memory allows: `Q_LANE=1 $Q utest frontend-elab_tests` → `run test 47 pass (47 total)`.
- **Only a run can settle:** (1) whether E2 landed byte for byte (step 0); (2) that the staged text compiles (never compiled
  by the author); (3) that `zig fmt` keeps the staged layout (`$Q fix` if not); (4) the generic code against the real
  `Descriptor`, whose `resolve` returns `?params.ParamId`: first seen at E4's `$Q check` (`@backingInt` takes either enum).
- The plan's oracle (bound semantic hash of `opamp_subckt`): with `prepdump`, P3, P4 and E4.
- **For E4.** A frame is `ports` node rows then one new node per local, named path + `.` + the local's name; shared row 0 is
  ground and row 1 + n the `.global` net of name n. A `TInst` of a template gives the child's set slots, each evaluated in
  the parent's frame; the child's `slots` rows, taken in order, fill the rest. The test helpers `flat`, `frameOf` and
  `valueIn` are that expansion one instance at a time: the scalar reference for E4's rows. A name may hold a dot
  (`language.md:81`), so a top-level `x1.int` can equal a flattened name: E4 or E8 must refuse it. `Templates.diags` join
  `Elaborated.diags`. A flat deck resolves every key by a string search per setting: a per-(device, name) memo if a profile asks.
- **For E6.** Add `vsource`/`isource` rows to `typed` (`ac` is the device's `acmag`: `models/vsource.va`) or read them from the
  deck row. `compile` forgets a template's name-to-net column after the template: a tape that reads a node must be compiled
  inside `Compiler.instance`, or rebuild the map from `locals`.
- **For E7.** A `.model` master enters at `Compiler.instance`'s `unknown_master` branch; a body's `.model` statements are
  stepped over by the body walk; the two `KNOWN GAP (E7)` test rows go.
- **Guide sentences owed** (`docs/using/language.md`, "Subcircuits" unless said):
  1. "A subcircuit's body holds instances, `.param` and `.model` statements."
  2. "An instance sets the parameters of the subcircuit's header. A `.param` of the body cannot be set from outside."
  3. "A subcircuit's parameters may read one another in any order; a name is defined once in a subcircuit."
  4. "Inside a subcircuit a port's name is that port, even when it spells ground or a `.global` net."
  5. "A subcircuit no instance reaches is read for its syntax only."
  6. "Instances": "`m=` is the device's own `m` when it declares one, else its multiplier."
  7. "Parameters and functions": "A subcircuit does not see the parameters of the subcircuit its instance stands in."
  8. "`m=` on a subcircuit's instance multiplies the multiplier of every device below it, level by level, unless the
     subcircuit's header declares a parameter `m`, which then is an ordinary parameter."

## For the translator (SPRack)

Where a legacy deck's meaning is not kept by spelling alone, with the old code that shows the old behaviour:

1. A subcircuit that reads a parameter of the subcircuit holding its instance (every enclosing scope was searched:
   `reader_expand.zig:54-62, :74`): add the parameter to the inner header and pass it as an explicit setting.
2. A nested `.subckt` definition (local to its parent: `reader_walk.zig:146`, `src/frontend/tests/netlist.zig:1144`): hoist it
   to the top level under a unique name and rename its instances.
3. A `.param` in an arm of a top-level `.if` that a later condition reads (the kept arm's value reached it:
   `reader_walk.zig:47-53, :176-177`): one definition with `?:` outside the chain (E2 refuses the read, 5017).
4. A name defined twice: a `.subckt` (the later definition won: `reader_walk.zig:163`), a subcircuit's default (the later won:
   `reader_expand.zig:57`), a port (its first position: `reader_walk.zig:155-159`). Keep the one the old reader used.
5. `.include`, `.lib` or `.func` in a `.subckt` body (a file was inlined as text before any card was read:
   `src/frontend/source.zig:15-16`; a `.func` was global wherever it stood: `reader_walk.zig:170`): inline the cards; hoist the function.
6. An `.if` chain in a `.subckt` body (chosen per instance: `reader_expand.zig:115-127`; a `.param` under it applied
   unconditionally: `reader_walk.zig:58-59`): kept as written once E4b lands (`E4-expand.md`); refused until then.
7. The earlier language front's positional values (`resistor 1k`) and `.espice 1` header (`src/frontend/lang/instance.zig:130-134`,
   `lang/diag.zig:107`; now `retired`, `esp/statements.zig:62-68`): keyed values and no header (E1's nine re-spelling rules).
8. A flattened name with its device letter (`r.x1.r1`: `tools/flat_name.zig:96-110`): the instance path alone (`x1.r1`).
9. An X card's `m` needs no rewrite: it is the instance's multiplier here too (decision 4).

## 10. Decisions for the lead

1. **Ruled: 353 lines against 220 are accepted, no cuts.** The cuts were, each with its price: defaults only in written order, a forward read refused (-14; the old
   reader allowed any order); the level count moved to E4 (-8 here, +4 there; E3 keeps the cycle refusal); typed keys moved
   to E4 (-22 here, the same there); no body `.param` (-9; the guide says local); no duplicate refusals (-9; silent). All
   together about 290. The ceiling did not count the subcircuit instance's settings, the row types or
   the body walk.
2. **Ruled: an `.if` chain in a `.subckt` body is refused here (`misplaced`)** and owned by the follow-up "E4b conditional
   bodies" at the end of `E4-expand.md` (guard-tagged rows, evaluated per instance), which lands before the swap.
3. **Ruled: a nested `.subckt` definition is refused (`misplaced`).** The language stays flat; a translator hoists.
4. **Ruled: `m=` on a subcircuit instance is its multiplier**, unless the header declares `m` (then an ordinary parameter).
   E3 stores it as one `Key` row with the reserved key `multiplier`, a number or a tape like any setting; no row means 1
   (not a column: it would put 16 bytes on every device row for a field only a subcircuit's instance has). E4 multiplies it
   down into each device's multiplier, level by level. **What the tree records:** ngspice spreads an X card's `m` onto the
   devices below it that take `m`, and a header that declares `m` reads it as its own (`src/frontend/tests/cards.zig:381-421`,
   from inpcom.c:4227-4344; corpus decks `tran/behavioural_capacitor.sp:11-12` and `dc/behavioural_resistor_gf180.sp:2-3`, each
   corroborated on ngspice-45 in its `.expected.json`). The old reader made the same product and never made copies
   (`reader_card.zig:177-193`, `reader_expand.zig:63-72`), so the product changes no number it published. A product and real
   copies differ in two places: **decide at integration.** (a) Which devices take it: the old reader left V, E, H, T and a
   `v=` B alone (`reader_card.zig:182`, inpcom.c:4253-4271), but every VerA instance has `mfactor`
   (`src/device/catalog/params.zig:191-200`); a multiplied voltage source changes `i()` of it. (b) Monte Carlo and mismatch: m
   copies draw m times (a spread smaller by sqrt(m)), the product draws once; no deck of `mc/` or `dcmatch/` has `m=` on an X
   card (counted), and sky130 scales by its own `mult` parameter (`dcmatch/sky130_pdk_mismatch.sp:2`). One widening: the old
   reader refused an X `m` that is not a number (`reader_expand.zig:71`); here it is any value.
5. **Ruled: own, then global, as D4 (2).** What a translator must rewrite is under "For the translator (SPRack)".
6. `.model` masters are `unknown_master` until E7 (two test rows marked). A subcircuit no instance reaches is not compiled,
   so its errors are not reported (ngspice does the same).
7. A port wins over ground and `.global` (the old order); a name owned twice in a subcircuit is refused; a body's
   `optimize(...)` stands at its initial value (E14); `.func` in a body is `misplaced` (a function is global).
8. `NetRef` has two kinds, not four (correction 2); `Master.ix` of a device is the table row, taken as `core.DeviceType`.

## 11. Stop rules

A mismatch with this spec (a total, a red reason, a probe that does not fail, a `diff` or `patch` that reports), a test that
compiles and fails, a line you cannot respell in two tries, anything unclear: stop, message the author with the file, the line,
the command and its output, and wait. Never edit an assertion to pass, never skip a test, never start section 8's work.

Final report to `main` (at most 15 lines): one line per step (commit hash, subject, tests N of N); `loc src/frontend/elab`; step
0's outcome (A or B); every line respelled under fact 2; every question asked and its answer; anything not done.
