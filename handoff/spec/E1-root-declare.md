# Spec E1 (with P2): the language twins; the elaborator's root and declare

Read `RULES.md` in this directory first, then all of this file. Zig is 0.18.0-dev.349.

- Sections: **P2** (step 1) and **E1** (steps 2 to 4) of `E-elaborator-plan.md` part 4.
- Worktree `.` (`$W`), the branch your launch prompt names; the tree was
  read at `1fb488bb` (branch `dev/netlist-language`). `git merge-base --is-ancestor 1fb488bb HEAD` must succeed and
  `git status --short` must print nothing, else stop.
- Spec author: `spec-e1` (message this name with any question); if it does not answer, `main`.
- `$SPEC` = this directory. `$SPEC/E1/step1`, `step2`, `step3` hold the byte-exact files of steps 1 to 3 at their paths in the tree.
- Files owned. Created: `tests/lang/examples/*` (25), `src/frontend/elab_tests.zig`, `src/frontend/elab/declare.zig`,
  `declare_test.zig`, `root.zig`, `root_test.zig`. Modified: `build.zig` (step 4, the two edits given there). Nothing else.

## 0. Hard facts

1. Only the wrapper runs Zig, one command at a time, from the top of `$W`:

   ```sh
   Q=handoff/bin/q
   SPEC=handoff/spec
   cd .
   $Q test file src/frontend/elab_tests.zig                # "the command": every test of this spec; green ends `All N tests passed.` then `Q_EXIT=0`
   $Q fmt <files> ; $Q style <files>                       # clean prints only `Q_EXIT=0`; `$Q fix <file>` when fmt lists a file you created
   $Q check frontend-elab_tests                            # step 4 only: ONE run (a second only after a fix); `$Q waitcheck frontend-elab_tests` if `Q_EXIT=3`
   python3 -I $SPEC/../bin/loc src/frontend/elab           # the production-line count a step states
   ```

   Never `$Q utest`, never `$Q check` of another root, never `zig`, never `nix`: the machine has 15 GB and ran out twice.
   `Q_EXIT=3` or "only N GB memory available": run the same line again later.
2. **The author could not compile.** No Zig ran while this spec was written (the lead's rule): every `.zig` file under `$SPEC/E1/`
   was written from the tree's source, against calls existing code makes (section 4.3). So, for this spec only: a line the COMPILER
   rejects, in a production or a test file, you respell (RULES "Always 3": find how `src/` spells the same call), changing neither
   behaviour nor what an assertion checks, and you list each one (file, old, new, the compiler's message) in your report. A test that
   COMPILES and fails is never edited: stop and message the author with its name and output. `$Q fix` on a file you created is
   formatting, not an edit. A line you cannot respell in two tries, or one that needs another signature, type or rule: stop and message.
3. One commit per step, the subject and body given, then this last line exactly:
   `Claude-Session: https://claude.ai/code/session_01FGvVFSyY1PbWhiZHHx1M1j`
4. No push, no stash, no reset, no edit outside "Files owned". `docs/examples/` is not touched: the shipped program still reads it.

## 1. Plan corrections (the spec is built on these)

| # | The plan says | Fact | This spec |
|---|---|---|---|
| 1 | P2 re-spells `docs/examples/*.esp*` (in place) | The shipped exe reads `.esp` only through the old front, chosen by a first line `.espice` (`src/frontend/lang.zig:36-39`, callers `Jobs.zig:156`, `source.zig:179`). `tools/doc_decks.sh:71-79` runs every `docs/examples/*.esp` through it and twins it with its `.sp`; 28 `--8<-- "examples/X.esp"` lines of `docs/index.md`, `docs/learn/*.md`, `docs/using/{analyses,devices}.md` show them; `build.zig:662` declares the directory as a test input; TESTING.md:48 is the gate's row | The twins are NEW files in `tests/lang/examples/`, same names. The directory is named `examples` so `tools/golden.sh pairs` keys them with their legacy decks (`golden.sh:97-100`: last directory + stem). They move over `docs/examples/` at E15 |
| 2 | P2 records the legacy twins' four hashes with `tools/golden.sh run` | needs `prepdump`, a multi-GB link | integration (section 7), not this implementer |
| 3 | E1 ceiling 180 production lines | the two files measure **247** (`loc`: declare.zig 218, root.zig 29), with two assertions a function and every bound. Largest parts: the option fold with the old ranges 48, the walk 77, constants 27 | built as measured; what could leave if the ceiling binds is in section 7 |
| 4 | "the `.option` fold" (34 keys) | 16 keys have no column in `Design`/`Plan`/`Report` (plan part 1, `.option` row) | E1 folds the 18 that have one; each other key enters the fold with the section that reads it (section 6) |
| 5 | `.if` arms kept in E1; parameters in E2 | a condition may read a parameter | E1 reads a condition or an option value that is a constant; any other is `undefined_name`. E2 makes names resolve; E1's tests use only names nothing defines, so they stay true |
| 6 | `Diag.arg` holds "a `core.Name`; 0 where it has none" (`core/diag.zig:105-107`) | the first name a deck interns has id 0 (`core/intern.zig:30`) | E1 writes the id as the contract says; its tests name no id-0 name. The hole is the contract's: for the lead |
| 7 | P1 oracle "91 of 91" | the reader's root has 99 tests at `e7970152` (`handoff/b7-steps.md:3`), its last change | step 0 expects 99 |

## 2. P2: the twins

25 files, created under `tests/lang/examples/` (the list is in step 1's test). Rules, each applied to its old file
`docs/examples/<same name>`; every other byte, comments, blanks and the final newline included, is kept. The staged files are the result;
the rules are how to check one by eye.

| # | Rule | Before | After | The reader decides (schema, test) |
|---|---|---|---|---|
| 1 | drop line 1 | `.espice 1` | (no line) | `esp/statements.zig:68` retired; `statements_test.zig:259-268` |
| 2 | a primitive's first setting, when it is no `key=value` and no wave, takes the master's key: `resistor r=`, `capacitor c=`, `inductor l=`, `vsource dc=`, `isource dc=`, `vcvs gain=`, `vccs gm=`, `cccs gain=`, `ccvs r=`; the blanks before it stay | `R1 (in out) resistor 1k`; `VDD (vdd 0)         vsource   vdd`; `F1 (0 f)     cccs 2 probe=Vsense` | `R1 (in out) resistor r=1k`; `VDD (vdd 0)         vsource   dc=vdd`; `F1 (0 f)     cccs gain=2 probe=Vsense` | `esp/schema_devices.zig:58-136`; `statements_test.zig:26-27`, `regressions_test.zig:156` |
| 3 | a source's wave call takes `wave=` | `vsource   dc=0 pulse(0, vdd, td=1ns, ...)` | `vsource   dc=0 wave=pulse(0, vdd, td=1ns, ...)` | `schema_devices.zig:87`; `regressions_test.zig:177` |
| 4 | `pwl`'s points are a list | `pwl((0, 0), (1ps, 1V))` | `wave=pwl(points=[(0, 0), (1ps, 1V)])` | `schema_calls.zig:75-79`; `statements_test.zig:162`, `root_test.zig:266` |
| 5 | `sweep` is a key | `.dc sweep monte(200)` | `.dc sweep=monte(200)` | `schema_dc_ac.zig:42-45`; `fill_test.zig:321`, `regressions_test.zig:23` |
| 6 | a library section | `.lib typ {` | `.section typ {` | `schema_structure.zig:123-128`; `root_test.zig:82` |
| 7 | a difference of two crossings is a `delay(target, trigger)` | `.meas tran tphl = cross(A) - cross(B)` | `.meas tran tphl = delay(cross(A), cross(B))` | `schema_meas.zig:45-47,112-117` (one call or arithmetic over names; language.md:899-900); `lexer_test.zig:189` |
| 8 | `wcd_ota.esp`'s six-line `.variation { local { nmos nch vto=2m` / `pmos pch vto=2m } }` | (6 lines) | `.variation local nch vto=2m` and `.variation local pch vto=2m` | `schema_runs.zig:140-145`; language.md:869-870 |
| 9 | `wcd_ota.esp`'s bounds | `.wcd (vo <= 0.91) (vo2 >= 0.89) top=3` | `.wcd vo=le(0.91) vo2=ge(0.89) top=3` | `schema_runs.zig:50-63`; language.md:834 |

Where the guide and the reader could differ, the reader's tests above decide; they agree on all nine (the reader's guide test,
`esp/root_test.zig:158-190`, reads every example of language.md). Three twins in full, and the library one of them reads (`divider.esp.inc` is rule 2 on two lines):

```text
==> tests/lang/examples/divider.esp
.title "Voltage divider"
// A 10 V source across 1k over 3k.
V1 (in 0)  vsource  dc=10V
R1 (in out) resistor r=1k
R2 (out 0)  resistor r=3k
.op
==> tests/lang/examples/rc_ic.esp
.title "Capacitor discharge from an initial condition"
// uic skips the operating point and starts from the .ic values.
R1 (top 0) resistor  r=1k
C1 (top 0) capacitor c=1uF
.ic v(top)=5V
.tran stop=5ms step=10us uic
.meas tran vtau = find(v(top), at=1ms)
==> tests/lang/examples/include_lib.esp
.title "Diode forward voltage from a library corner"
// .lib "file" section reads one section; .include reads a whole file.
.lib "models.esp.lib" slow
.include "divider.esp.inc"
I1 (0 a)     isource dc=1mA
D1 (a 0)     dlib
X1 (a mid 0) divider
.op
==> tests/lang/examples/models.esp.lib
// Two corners of one diode, as .lib sections.
.section typ {
    .model dlib diode is=1e-14 n=1.0
}

.section slow {
    .model dlib diode is=5e-15 n=1.1
}
```

## 3. How the tests run (light tools only)

- The test root is **`src/frontend/elab_tests.zig`**. `$Q test file <f>` compiles `<f>` as the root of a module whose one dependency is
  `core` (`bin/q:118-120`); a module holds only files at or below its root file's directory, and a file of `elab/` imports the reader by
  path (`@import("../esp/rows.zig")`), so the root sits in `src/frontend/`, beside `esp/` and `elab/`. It imports `esp/root.zig`,
  `elab/declare_test.zig`, `elab/root_test.zig`; those import `../esp/{rows,root,testing}.zig`, `declare.zig`, `root.zig` and `core`.
- Tests read `tests/lang/examples/*` by path from the working directory, as the reader's guide test reads
  `docs/using/language.md` (`esp/root_test.zig:166`). Every other deck is bytes: a deck given as bytes stands for the path `deck.esp`
  (`esp/testing.zig:118`), and a statement naming `"deck.esp"` links to the deck itself without reading a disk
  (`esp/root.zig:62,120-124`), so sections, loops and depth need no file.
- An unnamed `test { ... }` block counts as one test (99 = 98 named + 1). Totals: step 1 `All 1 tests passed.`, step 2 15, step 3 19.

## 4. E1: the design

`esp.parse` (reader) → the caller checks `core.diag.hasError` → **`elaborate`** (the spine; its one stage so far is `declare`) → later: bind.

### 4.1 Tables (the six questions, one line each)

| Table (owner writes it) | In → out | How many | Fields, widths, handle, sentinel | Access | Lifetime, owner | Parallel |
|---|---|---|---|---|---|---|
| `Declared.order` + `order_file` (`declare`) | the deck's statements → the kept top-level ones in include order | one row per kept statement; reserved once at `Deck.stmts.len`, grows past it only when a file is read twice | `order: u32` a row of `Deck.stmts` (sentinel `rows.none`, `esp/rows.zig:32`; under 2^32 − 1 statements); `order_file: core.diag.FileId` (`enum(u16)`, `.none`; under 65,535 files, `esp/root.zig:44`). Two columns, 6 bytes a row | front to back by every later stage, filtered by kind | the caller's `arena`; frozen at return | read-only after |
| `Declared.master`, `func` (`declare`) | `.subckt`/`.model` and `.func` statements → the defining statement per name | exactly one entry per name of `Deck.names`; sized once, never grows | `u32` statement row, `rows.none` = not defined; indexed by `core.Name` (`enum(u32)`, `core.no_name`) | one load per instance master, per call | `arena`; frozen | read-only after |
| `Declared.global` (`declare`) | `.global` statements → is the name a global net | one entry per name; sized once | `bool` (1 byte), indexed by `core.Name` | one load per node per instance (E4) | `arena`; frozen | read-only after |
| `Declared.options: Options` (`declare`) | the kept `.option` statements in order → one row | 1 | `defaults: core.plan.Defaults` (`core/plan.zig:31-37`), `tnom_c f64`, `em_recovery f64`, `emir_file ?[]const u8`, `soa bool`, `max_warns u32` (0 to 2^32 − 1, the old range) | read once by the spine | `arena` (the text) | none |
| `Declared.diags` (`declare`) | problems → `core.Diag` rows (16 bytes) in walk order | one per problem; grows | `core.diag.Diag` (`core/diag.zig:108-114`): `at` = the statement's first byte, `len` 0, `arg` per 4.4 | printed front to back | `arena` | none |
| walk stack `Frame` (private scratch) | a file, a section, a kept arm → the next statement to visit | at most `frames_max` = (32 + 1) × (64 + 1) = 2,145, reserved once | `first, at, end: u32`; `file: FileId`; `depth: u8` (0 to 32); `taken: bool`; 16 bytes | top of stack only; scanned once per `.include`/`.lib` | `arena`, dead at return | none |

At capacity, never a crash: a 33rd include level, or a file or section opened while still open (a loop), is `include_too_deep` and is
not opened; a 65th nested block cannot arrive (the reader's error `too_deep`, `esp/statements.zig:253`; a deck with an error row is not
elaborated), which the walk asserts; `master`, `func`, `global` hold one entry per name; `order` and `diags` grow in the arena, and
exhaustion is `error.OutOfMemory` to the caller. "The selected section" is no table: it is a `Frame` over the section's block. SIMD
first has no loop here: the walk branches per statement kind over a few top-level statements a file; its one scan is `std.mem.findScalar`.

### 4.2 Public surface (verbatim; the files are `$SPEC/E1/step2/src/frontend/elab/declare.zig`, `step3/.../root.zig`)

```zig
/// An `.include` or `.lib` nests at most this many levels below the deck.
/// The statement that would open one more is `include_too_deep`; so is
/// one that opens a file or section still open above it (a loop).
pub const include_depth_max = 32;
/// What the kept `.option` statements say, a key given again replacing
/// its earlier value. A key no statement gives has its default of
/// docs/using/language.md "Options".
pub const Options = struct { // the fields' doc comments, here and below: in the staged file
    defaults: core.plan.Defaults = .{},
    tnom_c: f64 = 27,
    em_recovery: f64 = 1,
    emir_file: ?[]const u8 = null,
    soa: bool = false,
    max_warns: u32 = 5,
};
/// What `declare` returns. Every slice is the arena's. A name indexes
/// `master`, `func` and `global` by its id: each has one entry per name
/// of `Deck.names`.
pub const Declared = struct {
    order: []const u32 = &.{},
    order_file: []const FileId = &.{},
    master: []const u32 = &.{},
    func: []const u32 = &.{},
    global: []const bool = &.{},
    title: []const u8 = "",
    options: Options = .{},
    diags: []const core.Diag = &.{},
};
/// Walks `deck` from its own file and returns what it declares. All
/// memory is `arena`'s, which must outlive the result: no slice of the
/// result points into `deck`. Fails only with `OutOfMemory`: a problem of
/// the deck is a row of `Declared.diags`, and the walk goes on past it.
/// Asserts that `deck` read with no error row (`core.diag.hasError`).
pub fn declare(arena: Allocator, deck: *const Deck) Allocator.Error!Declared
/// What `elaborate` returns. When `diags` holds an error
/// (`core.diag.hasError`) the deck does not simulate and the other three
/// are not to be used.
pub const Elaborated = struct {
    design: core.Design = .{},
    plan: core.Plan = .{},
    report: core.Report = .{},
    diags: []const core.Diag = &.{},
};
/// Elaborates `deck`. All memory is `arena`'s, which must outlive the
/// result; a name in the result is an id of `deck.names`, the pool that
/// travels beside it. Fails only with `OutOfMemory`: a problem of the
/// deck is a row of `Elaborated.diags`. Asserts that `deck` read with no
/// error row (`core.diag.hasError`).
pub fn elaborate(arena: Allocator, deck: *const Deck) Allocator.Error!Elaborated
```

`Deck` is `esp/rows.zig`'s. Error set of both: `Allocator.Error` (`OutOfMemory` only). An operating error (anything the deck says) is a
`Diag` row; a broken precondition is an assertion.

### 4.3 Functions: rules, assertions, loop bounds (bodies verbatim in the staged files)

| Function | Rule (input → output) | Assertions (split, never joined with `and`) | Loop and bound |
|---|---|---|---|
| `declare` | allocates `master`/`func` (`rows.none`) and `global` (`false`), one entry per name; pushes the deck's file; runs `step` until the stack is empty; then `maxord < 2` → `method = .backward_euler` (after every statement, as `Jobs/analysis_options.zig:283`) | entry: `files.len >= 1`; no error row in `deck.diags`; in the loop: stack ≤ `frames_max`; exit: `order.len == order_file.len` | `while (stack.len > 0)`: a pass closes a frame or steps one frame over one statement; no file or section is open twice at once, so every frame ends |
| `Walk.step` | top frame at its end → pop. Else take statement `s`, move the frame to `s`'s next sibling (`Stmt.end`, `esp/rows.zig:64-66`). `.if`: chain state reset; an arm is read only while no earlier arm of the chain was kept; kept → push its block. `.section` → nothing. `.include`/`.lib` → `enter`. `.subckt`/`.model` → `define(master)`; `.func` → `define(func)`; `.global` → mark each node; `.title` → the text; `.option` → `option`. Every statement but the six structural kinds is appended to `order`, an instance too | stack not empty; `at < end`; the frame moved forward | `for` over a `.global`'s nodes (under 2^32, the statement's own count) |
| `Walk.enter` | the include row of the statement → its file (`esp/rows.zig:95-102`); `.lib`: `section` or `section_not_found`; depth 32, or a frame with the same `first` and `file` already open → `include_too_deep`; else push one level deeper | `d` is `.include` or `.lib`; the file is not `.none` | `for` over the stack (≤ 2,145 frames) |
| `Walk.section` | among the file's top-level statements: first `.section` of that name → its row; each later one → `duplicate_section` | `first <= end`; `end <= stmts.len` | `while (s < end)`: `s` moves to its next sibling, a later row |
| `Walk.define` | name free → `map[name] = stmt`; taken → `duplicate_name`, the first stays | `name < map.len`; `stmt != rows.none` | none |
| `Walk.option` | each of the 18 keys given → `ranged` → its field (table 4.5); `method`: `trap` → `.trapezoidal`, `gear` → `.gear_2`; `soa` ORs | `reltol > 0` on entry and on exit (the pair: `ranged` refuses 0) | two `inline for` over 3 and 4 key names |
| `Walk.ranged` | absent key → null; `constant`; `whole` → `@floor(0.5 + x)`; inside the range → the value; else `out_of_range`, null | `lo <= hi`; the constant is not NaN | none |
| `Walk.constant` | a literal → its number; an expression that reads nothing but distribution calls → `core.expr.eval(.ieee, ...)` with `core.expr.Nominal` (a call gives its first argument); NaN → `not_a_number`, null; a lone name or an expression that reads a name, `temper` or a function → `undefined_name` (`arg`: the first name read, else 0), null | a row was appended before a null return; tags `none`/`call` are `unreachable` (a value slot never holds them) | `for` over the tape's ops (the expression's length) |
| `Walk.report` | one `Diag{ code, file, at = Stmt.at, arg }` | the code is an error; the statement is a row | none |
| `elaborate` | `declare`; then `design.tnom_c`, `plan.defaults`, `report.title`, `report.temp_c`, `report.em_recovery`, `report.emir_file`; `report.soa.max_warns = max_warns` only when `soa` (old: `Jobs.zig:414`) | `files.len >= 1`; no error row; exit: `report.soa.limits` empty (E5 fills it) | none |

Calls the bodies rely on, each as existing code spells it: `deck.row(.x, stmt)`, `deck.item`, `deck.text` (`esp/rows.zig:142-181`);
`Kind.directive()`, `Kind.of` (`rows.zig:41-53`); `expr.Val` by `@bitCast` (`rows.zig:186`); `deck.tape.slice(deck.exprs.items[ix])`,
`core.expr.depth`, `core.expr.eval` (`esp/testing.zig:88-91`); `core.expr.reads` (`core/expr.zig:473`); `lexer.unescape`
(`esp/lexer.zig:320`); `names.offs.items.len -| 1` (`esp/statements.zig:365`); `frames.pop().?` (`statements.zig:124`);
`std.mem.findScalar` (`statements.zig:276`); `@backingInt`/`@fromBackingInt` (`esp/root.zig:67,144`); `ensureTotalCapacityPrecise`
(`src/analysis/dc/op.zig:85`); `arena.dupe(u8, ...)` (`Jobs.zig:389`).

### 4.4 Diagnostics E1 raises (all existing codes of `core/diag.zig`; no new code, no docs row)

| Code | When | Row points at | `arg` | Test (in `elab/declare_test.zig` unless said) |
|---|---|---|---|---|
| 5004 `undefined_name` | an `.if`/`.elseif` condition, or a folded option's value, that is no constant | the statement | the first name read; 0 for none | "a condition that is no constant is one row, and its arm is not kept"; "an option outside its range ..."; root_test "a problem found while elaborating ..." |
| 5005 `not_a_number` | such a value is NaN (`0/0`); the arm is not kept, the option unchanged | the statement | 0 | "a condition that is no constant ..." |
| 5010 `section_not_found` | `.lib` names a section its file does not define at its top level | the `.lib` | the section name | "a section the file does not define, and one it defines twice" |
| 5011 `duplicate_section` | the file a `.lib` reads defines that section again; the first is read; one row per `.lib` that selects it | the later `.section`, in its file | the section name | the same |
| 5012 `include_too_deep` | an `.include`/`.lib` would open level 33, or a file or section still open | that statement | 0 | "a file that reads itself is one row where the loop closes"; "includes nest 32 levels and no deeper" |
| 3017 `duplicate_name` | a second `.subckt`/`.model` of one master name, or a second `.func` of one name, among the kept top-level statements; the first stays | the later statement | the name | "the statement that defines a master, a function and a global net" |
| 6001 `out_of_range` | a folded option's constant outside its range (4.5) | the `.option` | 0 | "an option outside its range is one row and changes nothing" |

The docs page `docs/using/diagnostics.md` lists the OLD front's catalogue, pinned by `src/frontend/tests/lang.zig:203-221`: no row is
added there (a row would fail that test). The page takes `core.diag`'s codes at E15.

### 4.5 The option fold: key → field, range (each range is the old reader's, by its line of `src/frontend/Jobs/analysis_options.zig`)

| Keys | Field | Taken when | Old line |
|---|---|---|---|
| `reltol`, `trtol` | `defaults.tol.reltol`, `.trtol` | > 0 | 254-257 |
| `dv` | `defaults.tol.dv` | > 0 | 258-261 |
| `abstol`, `vntol`, `chgtol`, `gmin` | `defaults.tol.<same>` | ≥ 0 | 262-265 |
| `itl1`, `itl2`, `itl4` | `defaults.tol.<same>` (`u16`) | rounded (`@floor(0.5 + x)`, 213-218), 1 to 65,535 | 225-234 |
| `temp`, `tnom` | `defaults.temp_c`, `tnom_c` | > −273.15 | 221-224 |
| `maxord` | `Walk.maxord`, then the method rule | rounded, ≥ 1 | 235-238, 283 |
| `maxwarns` | `max_warns` | rounded, 0 to 4,294,967,295 | 248-251 |
| `em_recovery` | `em_recovery` | any number | 166-169 |
| `method` | `defaults.method` | `trap` → `.trapezoidal`, `gear` → `.gear_2` | 142 |
| `emirfile`, `soa` | `emir_file` (escapes read, copied), `soa` | given | `Netlist/reader_directives.zig:106-113`; `analysis_options.zig:175-181` |

Differences from the old reader, deliberate: a refusal is a row and the walk goes on (old: `error.InvalidAnalysisArguments`, the deck
stops); a NaN is refused for every key (old: `abstol=NaN` passed `value < 0`).

### 4.6 Oracles: where each expected value comes from (none is produced by the code under test)

No recorded dump holds a docs deck: `$W/zig-out/session-keep/golden-dumps/golden-plan.tsv` and `goldens-baseline-b788538d/` hold two
hashes per corpus deck (1,097 rows, all under `tests/conformance/`), no text and no `docs/examples` row. So the three twins'
`deck_tol deck_temp deck_method` are derived by hand: `docs/examples/divider.sp`, `rc_ic.sp`, `include_lib.sp` (with `models.lib`,
`divider.inc`) hold no `.options` and no `.temp` card, so the old fold returns `DeckOptions{}` (`analysis_options.zig:143`, fields
`:33,36,40`) and `Jobs.zig:394-396` copies it: `deck_tol` = `core/numerics.zig:113-136` (reltol 1e-3, abstol 1e-12, vntol 1e-6, gmin
1e-12, itl 100/50/10, dv null, chgtol 1e-14, trtol 7), `deck_temp` null, `deck_method` null.

| Test | Oracle |
|---|---|
| elab_tests "every language twin of the docs examples reads with no problem" | the reader, whose tests pin each spelling (section 2, last column) |
| declare "the kept arm of an `.if` chain ..." | language.md:502-504, by hand (the walk is traced in the test's comment) |
| declare "a condition that is no constant ..." | code titles `core/diag.zig:164-165`; places by searching the deck's text |
| declare "`.lib` reads the one section it names ..." | language.md:527-528; statement rows counted by hand from the text |
| declare "a section the file does not define ..." | titles `core/diag.zig:170-171` |
| declare "a file that reads itself ..." | title `:172`; `docs/using/diagnostics.md:25` ("usually a file including itself") |
| declare "includes nest 32 levels and no deeper" | the named cap, both sides (32 sections: kept; 33: one row) |
| declare "the statement that defines a master ..." | statement rows counted by hand; title `core/diag.zig:151`; language.md:218, 500 |
| declare "every other statement keeps its place ..." | language.md "Files" and "Structure" tables, by hand |
| declare "`.option` statements fold key by key ..." | language.md:563 (the example) and 568-599 (the table), by hand; prefixes language.md:98-100; every mantissa a power of two, so `mantissa × 10^e` (`esp/number.zig:3-5`) is the literal to the last bit |
| declare "a deck with no `.option` has the guide's defaults" | language.md:570-582, 593, 596 (Default column), typed by hand |
| declare "an option outside its range ..." | the old ranges, table 4.5's lines |
| declare "maxord 1 is backward Euler ..." | a recorded expectation of the old front: `src/frontend/tests/prepared.zig:504` (the card), `:519`, `:520`, `:545` (temp 85, reltol 1e-5, backward Euler), the card re-spelled; `analysis_options.zig:283` |
| declare "the docs twin `include_lib` ..." | the twin's text (section 2), rows counted by hand: the library's 4th statement is `slow`'s model |
| root "the docs twins `divider`, `rc_ic`, `include_lib` ..." | the hand derivation above; titles are the twins' first lines |
| root "an option lands in the plan, the design and the report" | language.md:563, 581-582, 593-599; `Jobs.zig:414` (the SOA cap only under `soa`) |
| root "a problem found while elaborating ..." | title `core/diag.zig:164` |
| root "an allocation failure anywhere ..." | `std.testing.checkAllAllocationFailures` (as `esp/root_test.zig:287-309`) |

## 5. Steps

### Step 0: gate (no commit)

`git status --short` empty; `git merge-base --is-ancestor 1fb488bb HEAD`; `ls tests/lang src/frontend/elab src/frontend/elab_tests.zig`
must report all three missing. Run `$Q test file src/frontend/esp/tests.zig`: `All 99 tests passed.` Another total, or a failure:
stop and report it (the reader is not the one this spec read).

### Step 1 (P2): the twins and their test

1. `cp $SPEC/E1/step1/src/frontend/elab_tests.zig src/frontend/elab_tests.zig`
2. RED: `$Q test file src/frontend/elab_tests.zig` fails in "every language twin of the docs examples reads with no problem": it
   prints `bjt_bias.esp: file 0, line 1, column 1: file_not_found` and `expected 0, found 1`.
3. `mkdir -p tests/lang && cp -r $SPEC/E1/step1/tests/lang/examples tests/lang/examples`; `diff -r $SPEC/E1/step1/tests/lang/examples
   tests/lang/examples` prints nothing; `ls tests/lang/examples | wc -l` prints 25.
4. GREEN: the same command prints `All 1 tests passed.` **If it prints a `<file>: file F, line L, column C: <code>` line instead:
   stop and send the author every such line. Do not edit a twin.**
5. Probe (the oracle sees an old spelling): `cp docs/examples/divider.esp tests/lang/examples/divider.esp`; the command must fail and
   print `divider.esp: file 0, line 1, column 1: retired`. Then `cp $SPEC/E1/step1/tests/lang/examples/divider.esp
   tests/lang/examples/divider.esp`, `diff -r` as in 3 prints nothing, and the command is green again.
6. `$Q fmt src/frontend/elab_tests.zig`, `$Q style src/frontend/elab_tests.zig`. `loc src/frontend/elab`: production 0.
7. `git add tests/lang/examples src/frontend/elab_tests.zig`; `git status --short | grep -c '^A  tests/lang/examples/'` prints 25
   (fewer: an ignore rule hid a file; stop). Commit:

   ```text
   twins: the 25 docs examples in the language the reader reads, under tests/lang/examples

   docs/examples/*.esp open with `.espice 1` and write values by position: the shipped front reads
   them, the reader refuses them (`retired`). These are the same decks in the final language,
   beside the old ones until the elaborator replaces the old front.
   Oracle: the reader. Red: no twin on disk (`file_not_found`); the old divider.esp in its twin's
   place (`retired`). Green: $Q test file src/frontend/elab_tests.zig, All 1 tests passed.
   ```

### Step 2 (E1): `declare`

1. `mkdir -p src/frontend/elab`; `cp $SPEC/E1/step2/src/frontend/elab/declare_test.zig src/frontend/elab/` and
   `cp $SPEC/E1/step2/src/frontend/elab_tests.zig src/frontend/elab_tests.zig` (it gains a `test` block naming `elab/declare_test.zig`).
2. RED: `$Q test file src/frontend/elab_tests.zig` does not compile: `declare_test.zig` imports `declare.zig`, which is not there
   (the error names that file).
3. `cp $SPEC/E1/step2/src/frontend/elab/declare.zig src/frontend/elab/`. GREEN: `All 15 tests passed.` (fact 2 of section 0 governs a
   line the compiler rejects).
4. Probes: `git add src/frontend/elab src/frontend/elab_tests.zig` first, so `git checkout -- <file>` restores your green file. For
   each row: make the one-line edit in `src/frontend/elab/declare.zig` (each old text is unique in it), run the command (no filter), see
   the named test among the failures, then `git checkout -- src/frontend/elab/declare.zig`. After the three, `git diff --stat` prints
   nothing and the command is green.

   | Edit | A test that must fail | With |
   |---|---|---|
   | `if (top.taken) return;` → `if (false) return;` | "the kept arm of an `.if` chain stands in place, and no later condition is read" | found `r0 r2 r3 r4 r6 r8 op` |
   | `first = sec + 1;` → `first = sec;` | "`.lib` reads the one section it names, in place; a `.section` alone reads nothing" (and the other `.lib` tests) | found `r0 r9` |
   | `const v = if (r.whole) @floor(0.5 + raw) else raw;` → `const v = raw;` | "an option outside its range is one row and changes nothing" | expected 2, found 1 |

5. `$Q fmt` and `$Q style` on `src/frontend/elab/declare.zig src/frontend/elab/declare_test.zig src/frontend/elab_tests.zig`.
   `loc src/frontend/elab`: production 218 (± the lines a compile fix changed; say so), test 341.
6. Commit (`git add` the three files):

   ```text
   elab: declare walks a deck's top level in include order and folds its options

   The elaborator's first stage over the reader's rows: an included file, the section a `.lib`
   selects and the kept arm of each `.if` chain stand in place; the statement that defines each
   master and function, the `.global` nets, the title, the `.option` statements folded with the old
   reader's ranges. A problem is a core.Diag row and the walk goes on. One explicit stack, no
   recursion; a loop of includes is one row where it closes.
   Oracles: language.md "Structure", "Files", "Options" by hand; core/diag.zig's titles; the ranges
   of Jobs/analysis_options.zig by line; frontend/tests/prepared.zig:504-545; the twin include_lib.
   Red: three one-line probes (chain state, section start, rounding), each failing its test.
   Green: $Q test file src/frontend/elab_tests.zig, All 15 tests passed. src/frontend/elab: 0 -> 218.
   ```

### Step 3 (E1): `elaborate`

1. `cp $SPEC/E1/step3/src/frontend/elab/root_test.zig src/frontend/elab/` and `cp $SPEC/E1/step3/src/frontend/elab_tests.zig
   src/frontend/elab_tests.zig` (the block also names `elab/root_test.zig`).
2. RED: the command does not compile: `root_test.zig` imports `root.zig` of `elab/`, which is not there.
3. `cp $SPEC/E1/step3/src/frontend/elab/root.zig src/frontend/elab/`. GREEN: `All 19 tests passed.`
4. Probe: `git add src/frontend/elab src/frontend/elab_tests.zig`; in `root.zig` change `if (o.soa) out.report.soa.max_warns =
   o.max_warns;` to `out.report.soa.max_warns = o.max_warns;`; the command must fail in "an option lands in the plan, the design and
   the report" with expected 5, found 9; `git checkout -- src/frontend/elab/root.zig`; `git diff --stat` prints nothing; green again.
5. `$Q fmt`, `$Q style` on the three files. `loc src/frontend/elab`: production 247, test 442.
6. Commit:

   ```text
   elab: elaborate hands the option defaults and the title to Plan, Design and Report

   The spine, with its one stage so far: Plan.defaults, Design.tnom_c, Report.title, temp_c,
   em_recovery, emir_file and the SOA line cap come from declare.
   Oracles: the docs twins divider, rc_ic, include_lib against the old front's defaults, derived by
   hand (no `.options` card in the legacy twins: DeckOptions{}, Jobs/analysis_options.zig:143,
   Jobs.zig:394-396; no recorded dump holds a docs deck); language.md "Options"; a failing allocator.
   Red: the SOA cap copied without `soa` fails its test. Green: $Q test file
   src/frontend/elab_tests.zig, All 19 tests passed. src/frontend/elab: 218 -> 247.
   ```

### Step 4: the root joins `zig build test`

This section owns exactly these two edits of `build.zig`.

Edit A. After this line (unique; `build.zig:283`), `    run_esp_tests.addFileInput(b.path("docs/using/language.md"));`, insert one
blank line and these five lines (the blank line that followed the old line stays after them):

```zig
    // The elaborator (src/frontend/elab) over the reader: one root beside
    // both, because a file of elab/ imports the reader's by path. Its
    // twin tests read tests/lang/examples at run time.
    const run_elab_tests = t.run(M.make(b.path("src/frontend/elab_tests.zig"), &.{.{ .name = "core", .module = g.core }}), &.{}, false);
    for (treeFiles(b, &.{"tests/lang/examples"})) |f| run_elab_tests.addFileInput(f);
```

Edit B. After this line of the list of runs (unique; `build.zig:293`), `        run_esp_tests,`, insert the line
`        run_elab_tests,` (eight blanks, as its neighbours).

The shape is the reader's root (`build.zig:280-283`) and the device tests' declared inputs (`build.zig:266`,
`for (treeFiles(b, &.{"models"})) |f| run_device_tests.addFileInput(f);`). `HostTest.run` names the steps from the path
(`build.zig:771-783`, `checkName` `:805-812`): `check-frontend-elab_tests` and `test-frontend-elab_tests`.

Proof: `$Q fmt build.zig` (`Q_EXIT=0`), then ONE `$Q check frontend-elab_tests`: it must end `Q_EXIT=0` with no `error:` line.
`unknown root 'frontend-elab_tests'` means an edit did not apply: recheck both, do not rerun blindly. A compile error in a file of
steps 1 to 3 that `$Q test file` accepted: stop and report it (the two compile the same sources). Commit (`git add build.zig`):

```text
build: the elaborator's tests are a root of zig build test

src/frontend/elab_tests.zig joins the test step and gets check-frontend-elab_tests;
its run declares tests/lang/examples, which it reads at run time.
Proof: $Q check frontend-elab_tests, Q_EXIT=0. The run itself is the lane's.
```

## 6. What E1 must NOT do (it belongs to the section named)

- Evaluate `.param`, resolve a name, splice a `.func`, treat `temper` or a swept name: **E2** (it replaces `Walk.constant`'s
  `undefined_name` branch; nothing else of E1).
- Read a `.subckt` block, its ports or defaults, an `.include`/`.if` inside one, the 32-level hierarchy cap; refuse a `.subckt` or
  `.model` named as a primitive (language.md:239): **E3**.
- Read an instance, a node, `.connect`, duplicate instance names; write `Design.node_names`, `batches`: **E4**.
- Fill `Report.soa.limits`, `card_names`, read `soalimits`; the `Prepared` adapter; call sites in `src/espice` or `tools/`: **E5**.
- Read a `.model`'s family or values, bins, `.hdl`/`.verilog` files, `scale`, `wnflag`, `vpi`: **E7**.
- `gshunt`, `cshunt`, `rshunt`: **E8**. `xmu`, `delmax`, `tran_ceiling`, `runlvl`, `accurate`, `fast`, any analysis, `.ic`: **E9**.
  `.probe`, `.save`, `.meas`: **E10**. `seed`, `sampling_method`: **E12**. `.alter`'s block, `.error`, `.load`, a condition that
  reads a swept name: **E13**.
- `.option search` in the reader's file search (`esp/root.zig:114-118` does not read it): the reader's, reported to the lead.
- No change to `src/core`, `src/frontend/esp`, `docs/`, TESTING.md, CHANGELOGS.md, `tools/`; no new diagnostic code; no helper,
  field, `pub` item or test this spec does not give.

## 7. Integration, not for the implementer

- Lane, when memory allows: `Q_LANE=1 $Q utest frontend-elab_tests` → `run test 19 pass (19 total)`; `frontend-esp-tests` stays 99.
- P2's recorded hashes (correction 2): build `prepdump` once and `tools/golden.sh run` over `docs/examples/*.sp`; they are compared
  with the twins from E5 on, when the new path produces a `Prepared`.
- TESTING.md rows for the reader and the elaborator roots; `diagnostics.md` over `core.diag` (E15).
- If the 180-line ceiling binds, what leaves E1 with the least harm, in this order: the `func` map to E2 (about −5 lines); `em_recovery`,
  `emirfile`, `soa`, `maxwarns` to E10 (about −10); the loop check, leaving the depth cap alone (about −3); `order`'s reserve (−2).
  That reaches about 227, not 180: the walk, the fold of the plan's own keys and the constant reader are the section.
- `vres.va` is not copied beside the twin `hdl_divider.esp`: the reader opens no `.hdl` file. E7 copies it.

## 8. Decisions taken here, for the lead to review

1. A second top-level definition of a master or a function is the error `duplicate_name`. Old: silent, the first `.model` and the
   last `.subckt` and `.func` won (`Netlist/reader_models.zig:101-102`, `reader_walk.zig:163,218`). No corpus deck defines one twice
   or reads a file twice (scanned: 1,097 decks). A model and a subcircuit share one master namespace (language.md:218).
2. Includes nest 32 levels (`core/diag.zig:172`); the old pasting allowed 31 (`source.zig:128`). A loop is refused where it closes,
   not after 32 rounds.
3. An out-of-range option is 6001 `out_of_range`, a code of the binding stage raised by elaboration, to add no code; a 5xxx code
   of its own is two lines in `core/diag.zig` if the stage digit matters.
4. A condition that is NaN is `not_a_number` and false. Old: `n != 0`, so NaN kept the arm (`reader_branch.zig:53`).
5. A file included twice at the top level is walked twice ("in place", language.md:526); with decision 1 its second definitions are errors.
6. The compile-fix licence of section 0, fact 2, relaxes RULES "Never 5" for lines the compiler rejects, tests included.

## 9. Stop rules

A mismatch with this spec (a total, a red reason, a probe that does not fail, a `diff -r` that prints), a twin that does not read, a
test that compiles and fails, a line you cannot respell in two tries, anything unclear: stop, message the author with the file, the
line, the command and its output, and wait. Never edit a twin or an assertion to pass, never skip a test, never start section 6's work.

Final report to `main` (at most 15 lines): one line per step (commit hash, subject, tests N of N); `loc src/frontend/elab`; every line
respelled under fact 2; every question asked and its answer; anything not done.
