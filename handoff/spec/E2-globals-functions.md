# Spec E2: globals and functions

Read `RULES.md` in this directory first, then all of this file. Zig is 0.18.0-dev.349.

- Section: **E2** of `E-elaborator-plan.md` part 4. It builds on section E1 (`E1-root-declare.md`), which must be complete.
- Worktree `.`, the branch your launch prompt names (E1's).
- Spec author: `spec-e1` (message this name with any question); if it does not answer, `main`.
- `$SPEC` = this directory. `$SPEC/E2/step1`, `step2` hold the byte-exact files of the two steps at their paths in the tree;
  `$SPEC/E2/declare.diff` is step 2's change to `declare.zig` as a diff, to read, not to apply.
- Files owned. Created: `src/frontend/elab/globals.zig`, `globals_test.zig`. Replaced by a staged version: `src/frontend/elab/declare.zig`
  (step 2), `src/frontend/elab_tests.zig` (step 1: one line more). Modified: `src/core/diag.zig` (step 1: two lines added, given
  there). Nothing else: not `root.zig`, not a test file of E1, not `build.zig`.

## 0. Hard facts

1. Only the wrapper runs Zig, one command at a time, from the top of the worktree:

   ```sh
   Q=handoff/bin/q
   SPEC=handoff/spec
   $Q test file src/frontend/elab_tests.zig                # "the command"; green ends `All N tests passed.` then `Q_EXIT=0`
   $Q test core                                            # step 1 only, before and after the edit of src/core/diag.zig
   $Q fmt <files> ; $Q style <files>                       # clean prints only `Q_EXIT=0`; `$Q fix <file>` when fmt lists a file you created
   python3 -I $SPEC/../bin/loc src/frontend/elab           # the production-line count a step states
   ```

   Never `$Q check`, `$Q utest`, `zig` or `nix`: this section changes no build file, and the command compiles every source it adds.
2. **The author could not compile** (no Zig, the lead's rule). E1's staged files were written the same way and compiled and
   passed as written (E1's commit `ce49e53d` holds `declare.zig` byte for byte), and this section uses the same calls. The
   licence of E1 holds here: a line the COMPILER rejects, in a production or a test file, you respell (RULES "Always 3"), changing
   neither behaviour nor what an assertion checks, and list it (file, old, new, the message) in your report; a test that COMPILES
   and fails is never edited: stop and message the author; two failed tries at one line: stop and message. `$Q fix` is not an edit.
3. One commit per step, the subject and body given, then this last line exactly:
   `Claude-Session: https://claude.ai/code/session_01FGvVFSyY1PbWhiZHHx1M1j`

## 1. Plan corrections (the spec is built on these)

| # | The plan says | Fact | This spec |
|---|---|---|---|
| 1 | ceiling 120 production lines | measured with `loc`: **187** (`globals.zig` 171, `declare.zig` 218 → 232, `core/diag.zig` + 2), 13 of them the refusal of rule 5. The old code it replaces is 219 lines (`reader_params.zig` 68, `reader_values.zig` 151) and the `.func` inlining of `reader_subst.zig` (202), which the plan lists as deleted | built as measured |
| 2 | "each `.param` once in statement order, last top-level definition wins" | the old path binds late: a reader above a definition reads it (`src/frontend/tests/netlist.zig:716-721`, measured on ngspice-45) | a name stands for its LAST kept definition for every reader, wherever it stands; each winning definition is settled once, in statement order |
| 3 | E1 keeps the `.if` arms, E2 evaluates parameters | a condition reads parameters, and the kept arms decide which parameters exist | two walks (section 2, rule 5): a condition reads the scope outside every `.if` chain, and is refused when it reads a name an arm defines |
| 4 | "a name that reads a swept parameter keeps its tape" | which names are swept is E11's (`.step`, `.dc`, `sweep=`) | `Scope.live`, one column E11 fills; all `rows.none` in E2, and one test marks a name by hand |
| 5 | (question 4) the kept tape and its dependency list in `core.design` / `core.plan` | a global is no row of the contract: `Plan.live` tapes replace number WRITES of devices (`core/plan.zig:72-77`), `Design.tapes` are device values (`core/design.zig:82-90`) | no column is missing and E2 writes none. The kept tape stays in `Declared.scope`; E4/E11 expand the device values that read it and write `Plan.live.names nominal tapes reads ops consts first writes` (`plan.zig:84-92`) |
| 6 | oracle "bound semantic hash of `expressions`, `step_param`" | needs `prepdump` and E4's device values | integration (section 7); E2's tests assert the values of the twins' named parameters |

## 2. The rules (every reader of a parameter follows these)

| # | Case | Rule | Decided by | Refusal (a row at the reading statement) |
|---|---|---|---|---|
| 1 | definition after use | read all the same: a name stands for its last definition wherever it is read | language.md:490; `netlist.zig:716-721` | none |
| 2 | redefinition | the last kept top-level definition in include order wins for every reader, those above it too; the earlier one is never evaluated | language.md:490 | none |
| 3 | `.param` inside an arm that is not kept | defines nothing | language.md:502-504 | a reader: 5004 `undefined_name`, `arg` the name |
| 4 | `.param` inside a kept arm | a global like any other, for every reader but a condition (rule 5) | language.md:488 | none |
| 5 | an `.if` / `.elseif` condition | reads the parameters and functions defined OUTSIDE every `.if` chain, each at its last such definition, above or below. A name that ANY arm defines or redefines, kept or not, also through a file or section an arm reads, may not be read by a condition, directly or through another parameter or function: no condition silently reads another definition than the rest of the deck does (the lead's ruling) | ngspice-45 (`netlist.zig:716-721`); ngspice's manual allows no `.param` in an `.if` (`tests/conformance/tests/netlist/syntax/ngspice_expressions.sp:20`) | **5017 `conditional_name`** (new), `arg` the name an arm defines |
| 6 | a parameter defined through itself | refused where it closes | `core/diag.zig:166` | 5006 `cyclic_parameter`, `arg` the name found open |
| 7 | a `.func` calling a `.func` | each body is spliced where it is called; calls and unsettled parameters nest 64 levels together (`depth_max`, the old cap, `reader_subst.zig:65`); a function that reaches itself runs into it | language.md:491 | 2004 `too_deep` |
| 8 | a function nothing defines; the wrong count | refused | `core/diag.zig:168`, `:143` | 5008 `unknown_function`; 3009 `arity`; `arg` the function |
| 9 | one name as a parameter and as a function | two namespaces: `sq` is the parameter, `sq(` the call | language.md:144 | none |
| 10 | a name in a function's body | its formal, else the global scope; never a formal of the function that calls it | language.md:491 | 5004 |
| 11 | a body that reads the circuit (`v()`, `i()`, `time`, `ddt`), used by a parameter, a condition or an option | refused | language.md:189; `core/diag.zig:144` | 3010 `reads_circuit` |
| 12 | a value that reads a swept name, `temper` or a distribution | a parameter keeps its tape (section 3.4). A condition or an option takes a distribution at its nominal (language.md:860) and has no number over a swept name or `temper` | language.md:491-492; plan E2 | condition, option: 5005 `not_a_number` |
| 13 | `.param p = optimize(...)` | `p` is defined at the call's initial value | language.md:845 | none |
| 14 | one value past 2^20 expanded rows (`ops_max`) | refused | this spec (12 MB a value) | 2004 `too_deep` |

A chain of parameters in statement order may be any length: each is settled where it stands and reads numbers. Read against that
order (rule 1), or by a condition, a chain nests one level a link, at most 64.

## 3. The design

`declare` (E1) walks the deck twice. Walk 1 reads only `.param` and `.func`, follows `.include` and `.lib`, and enters EVERY arm of
every `.if` chain: a name defined outside every chain goes to scope **u**; a name an arm defines is barred there, and stays barred.
Walk 2 is E1's walk; its conditions read `u`; each kept `.param` defines scope **f**. After walk 2 one pass over `order` settles
every parameter of `f` in statement order and folds every `.option` over `f`.

### 3.1 Tables (the six questions, one line each)

| Table (owner) | In → out | How many | Fields, widths, handle, sentinel | Access | Lifetime | Parallel |
|---|---|---|---|---|---|---|
| `Scope` columns `def live state value tape` (`globals.zig`) | `.param` statements → per name: its last definition, then its number or kept tape | one entry per name of `Deck.names`, sized once in `init`; two scopes a deck | `def: u32` the value's `expr.Val` bits, 0 = not defined (`Val.none`, `esp/expr.zig:90`), `barred` = `rows.none - 1` = an arm defines it (no value has those bits: their tag would be 6 of 5); `live: u32` row of the swept parameters, `rows.none`; `state: enum(u8)`; `value: f64`; `tape: core.expr.Span` (8 bytes); indexed by `core.Name`. 25 bytes a name | one load per name read | the caller's arena; `Declared.scope` after `declare` | read-only after `declare` |
| `Scope.kept` (`globals.zig`) | the expanded rows of every kept global | grows; 12 bytes a row; a value adds at most `ops_max` | `core.expr.Op`; a kept tape is a `Span` of it over `Scope.out.consts` | copied whole into each reader | arena | read-only after |
| `Scope.out` (`globals.zig`) | scratch rows of the value being expanded; the one constant pool | rows cut back after every value; the pool only grows | `core.expr.Tape` | append at the end; a call's arguments are cut off the end | arena | none |
| `Walk.func_u` (`declare.zig`) | `.func` statements of walk 1 → statement per name | one per name | `u32`, `rows.none`, `globals.barred` | one load per call in a condition | arena, dead at return | none |

At capacity, never a crash: the per-name columns cannot overflow; a value past `depth_max` levels or `ops_max` rows is the row
`too_deep`; arena exhaustion is `error.OutOfMemory` to the caller. Recursion is bounded by `depth_max` and counted in `put`, as the
reader bounds its own (`esp/expr.zig:45-47`).

### 3.2 Public surface (verbatim; field doc comments in the staged file)

```zig
/// A global read through another, or a `.func` called inside a call,
/// nests at most this many levels (the old reader's cap); the next is
/// `too_deep`.
pub const depth_max = 64;
/// One value expands to at most this many tape rows (12 MB); past it the
/// value is `too_deep`.
pub const ops_max: u32 = 1 << 20;
/// In `Scope.def` and `Scope.func`: a name an `.if` arm defines, kept or
/// not. A condition that reads it is `conditional_name`. No value's bits
/// and no statement row are this number.
pub const barred: u32 = rows.none - 1;
/// Where a `.param` statement stands: outside every `.if` chain, or in
/// an arm of one.
pub const Site = enum(u1) { outside, arm };
/// What a name of the scope is so far: not yet read, being expanded,
/// settled as a number, or settled with a kept tape.
pub const State = enum(u8) { unseen, open, number, kept };
/// Why a value has no number: the code of the row to report, and its
/// `arg` (a name's id, 0 for none).
pub const Refusal = struct { code: core.diag.Code, arg: u32 = 0 };
/// One scope. Every column has one entry per name of `Deck.names`, and
/// all memory is the arena's `init` was given.
pub const Scope = struct {
    arena: Allocator,
    deck: *const Deck,
    func: []const u32,
    def: []u32,
    live: []u32,
    state: []State,
    value: []f64,
    tape: []core.expr.Span,
    kept: std.ArrayList(Op) = .empty,
    out: core.expr.Tape = .{},
    refusal: Refusal = .{ .code = .undefined_name },
    /// A scope that defines nothing. `func` must have one entry per name
    /// and outlive the scope; it may still be written until the first
    /// `settle` or `number`.
    pub fn init(arena: Allocator, deck: *const Deck, func: []const u32) Allocator.Error!Scope
    /// Makes `.param` statement `stmt` the definition of every name it
    /// sets, in place of an earlier one. From an `.if` arm (`site` is
    /// `.arm`) it bars each name instead, and a barred name stays barred:
    /// that is for the scope a condition reads. An `optimize(...)` value
    /// defines its name at the call's initial value. Asserts no name it
    /// sets is settled yet: every `define` comes before the first
    /// `settle` or `number`.
    pub fn define(s: *Scope, stmt: u32, site: Site) void
    /// Settles every name whose last definition is in `.param` statement
    /// `stmt`: each once, as a number or with its kept tape. False at the
    /// first name that has no value: `refusal` says why, and the name
    /// stays unsettled. Fails only with `OutOfMemory`.
    pub fn settle(s: *Scope, stmt: u32) Allocator.Error!bool
    /// The number of the value-slot bits `bits` over this scope, every
    /// distribution at its nominal. Null when it has none, and `refusal`
    /// says why: a name nothing defines or a barred one, a parameter
    /// defined through itself, a function nothing defines or called with
    /// the wrong count, an expansion past `depth_max` or `ops_max`, a
    /// read of the circuit, or `not_a_number` (NaN: also every value that
    /// reads a swept name or `temper`). Fails only with `OutOfMemory`.
    pub fn number(s: *Scope, bits: u32) Allocator.Error!?f64
};
```

`Declared` (E1) gains `scope: globals.Scope` (scope `f`, settled), and its `diags` doc becomes "the walk's rows in the order it met
them, then the parameters' and the options' in statement order". The caller owns memory and flow: a refusal is a value the caller
turns into its row, at its own statement; no callback, no diagnostics list inside the scope.

### 3.3 Splicing: the tape operations (private functions of `Scope`; bodies in the staged file)

A value's source rows are the reader's: a name is a `param` row with `a` its name (`esp/expr.zig:240`, `core/expr.zig:44-45`), a call
of a user function a `ucall` row with `a` its name and `b` its argument count, after its arguments' rows (`esp/expr.zig:293`,
`core/expr.zig:166-167`); a lone literal or a lone name is no row but the value itself (`esp/expr.zig:361-366`). A `.func` is
`FuncDef`: its formals `deck.words[formals_start..][0..formals_len]`, its body a value read as a behavioural one (`esp/slots.zig:443-464`).

| Function | Rule (input → output on `out`) | Assertions | Loop and bound |
|---|---|---|---|
| `put(val, formals, args, depth)` | `depth == depth_max` → `too_deep`. A literal → `Tape.num` (`core/expr.zig:203`); a lone name → `expand` of the one row `param`; an expression → `expand` of `deck.tape.slice(...)` (`:215`) | `depth <= depth_max`; tags `none`/`call` unreachable | none |
| `expand(ops, formals, args, depth)` | per row: output longer than `ops_max` → `too_deep`; `num` → `Tape.num` of the deck's constant (the scope has its own pool); `param` naming a formal → that argument's rows appended, else `read`; `ucall` → `call`; any other row → `Tape.append` (`:195`) | `ops.len >= 1`; `formals.len == args.len`; output not empty at exit | `for` over the rows of one expression |
| `call(op, depth)` | no `.func` of that name → `unknown_function`; a barred one → `conditional_name`; `formals_len != op.b` → `arity`; the arguments are the last `op.b` subtrees of the output: found last to first with `core.expr.subtreeStart(out[0..end], end - 1)` (`:458`), each copied to the arena, the output cut back to the first one's start; then `put(body, formals, args, depth + 1)`. Example: `sq(x) = x*x`, rows `live0 ucall(sq, 1)` → `live0 live0 mul` | `op.code == .ucall` | `while (k > 0)`: one pass per argument |
| `read(n, depth)` | first read → `fold`; swept (`live[n] != rows.none`) → the row `live` with that row; `number` → `Tape.num(value[n])`; `kept` → its rows copied from `kept`; `open` → `cyclic_parameter` | `n < def.len`; `unseen` unreachable after `fold` | none |
| `fold(n, depth)` | `def[n] == 0` → `undefined_name`; `def[n] == barred` → `conditional_name`; `open`; `put(def, depth + 1)`; `value[n] = nominal`; kept test (3.4); output cut back; on an error the name is `unseen` again (`errdefer`) | `state[n] == .unseen` on entry | none |
| `nominal(mark)` | rows read the circuit (`core.expr.reads(...).circuit`, `:473`) → `reads_circuit`; else `core.expr.eval(.ieee, rows, out.consts, core.expr.Nominal{}, stack)` (`:502`, `:348-364`): a distribution gives its first argument, a `live` or `temper` leaf NaN | `rows.len >= 1`; `core.expr.depth(rows)` (`:442`) is not null: the splice kept the tape well formed | none |
| `root`, `fail`, `bitsOf` | `put` then `nominal`; record the refusal and return `error.Refused`; the bits of a definition (`optimize` → its `init`) | output grew; the code is an error and not `not_a_number`; bits neither 0 nor `barred` | none |

Every refusal travels as `error.Refused` to `number`, which returns null: one refusal a value, the first one met.

### 3.4 "Keeps its tape": the exact test, and where the tape lives

In `fold`, over the expanded rows of the definition: `const reads = core.expr.reads(rows)` (`core/expr.zig:473-492`);
**kept iff `reads.live or reads.temper or reads.draws`**. Kept: the rows are appended to `Scope.kept`, `Scope.tape[n]` is their span,
`state[n] = .kept`. Otherwise `state[n] = .number` and only `value[n]` stays. `value[n]` of a kept name is its nominal: the number
with every distribution at its first argument, NaN when it reads a swept name or `temper`.

- Swept: a name whose `Scope.live` entry is a row; every reader gets the row `live` with that operand, which is a row of
  `Plan.live.names` (`core/plan.zig:74`). Its own definition is still settled: that number is its `Plan.live.nominal`.
- The dependency list of a kept tape is the tape: its `live` rows (operands), `temper`, its distribution calls. `core.expr.reads`
  of it gives the flags `Plan.live.reads` holds (`plan.zig:88`).
- Old rule, for comparison: kept when it read a live name, or drew while some card ran Monte Carlo (`reader_values.zig:218`,
  `reader_params.zig:48-50`). New: every distribution is kept; whether it draws is E12's.

### 3.5 What changes in E1's files (question 1)

`root.zig`: nothing. `declare.zig`, 12 hunks (`$SPEC/E2/declare.diff`; the staged file is E1's staged file with exactly these):

| Where | Change |
|---|---|
| header, imports | the two walks said in the header; `const globals = @import("globals.zig");` added; `const expr = ...` removed (no longer used) |
| `Declared` | field `scope: globals.Scope` (no default) before `diags`; `diags` doc as in 3.2 |
| `Frame` | field `armed: bool = false` (walk 1: the statements stand inside an `.if` arm); 20 bytes now |
| `Walk` fields | `scan: bool = true`, `u: globals.Scope`, `f: globals.Scope`, `func_u: []u32` |
| new `Walk.walk` | E1's push of the deck's frame and its `while` loop, moved out of `declare` (it runs twice) |
| `Walk.step` | before the directive switch: `if (w.scan)`: `.if`/`.elseif`/`.else` → push its block as a frame with `armed = true`; `.param` → `w.u.define(s, .arm)` under an armed frame, else `.outside`; `.func` → `w.func_u[name]` is `globals.barred` under an armed frame, else the statement unless already barred; `.include`/`.lib` → `enter`; then `return`. The condition reads `w.constant(&w.u, bits, at)`. New prong `.param => w.f.define(s, .outside),`. Prong `.option` removed (folded after the walk) |
| `Walk.enter` | the frame it pushes takes `armed` from the frame it is entered from: a file or section an arm reads is the arm's |
| `Walk.ranged` | `w.constant(&w.f, bits, at)` |
| `Walk.constant` | E1's 25-line body is replaced: `scope.number(bits)`, or one row `scope.refusal` at `at` and null |
| `Walk.report` | `if (w.scan) return;`: walk 1 is silent, walk 2 reports the same rows once |
| `declare` | `func`, `func_u` allocated and set to `rows.none`; the two scopes built; `walk`, `scan = false`, `walk`; then one pass over `order`: a `.param` statement → `w.f.settle(s)`, a false result is its refusal as a row there; an `.option` → `w.option(at)`; the result gains `.scope = w.f` |

**E1 tests whose expectation changes: none.** All 19 stay as written: E1's tests read only names nothing defines, and those are
still `undefined_name` with the name; an option's rows keep their order among themselves. What changes and has no E1 test:

| Input | E1 | E2 |
|---|---|---|
| a condition or option that reads a defined parameter, or calls a defined function | `undefined_name` | its number |
| one that calls a function nothing defines | `undefined_name`, `arg` 0 | `unknown_function`, `arg` the function |
| one that reads `temper` | `undefined_name`, `arg` 0 | `not_a_number` |
| a deck with a walk row below an option row | rows in statement order | the walk's rows, then the parameters' and the options' |

### 3.6 SIMD first (question 5)

E2 has no lane axis, said plainly: each global has ONE value here, its nominal, and the expansion is a rewrite whose output
length depends on the data (a body per call, an argument per use of its formal), not a loop over a column. Its bulk operations
are std's: the column fills of `init` (`@memset`), the row copies (`appendSlice`), the scan of a function's few formals
(`std.mem.findScalar`). The lane axis of a global is the VARIANTS, and it is E11's: one kept tape evaluated for every sweep point by
`core.expr_lanes.evalRows` (`core/expr_lanes.zig:159`) over `Columns.live` and `Columns.temper` (`:38`, `:42`), its scalar oracle the
`W == 1` form. What E2 owes that step, and gives: a kept tape is closed (no `param` row, no `ucall` row), so it runs there as it is.

### 3.7 Diagnostics (existing codes of `core/diag.zig`, and ONE new row: 5017)

| Code | When | Row at | `arg` | Test (`elab/globals_test.zig`) |
|---|---|---|---|---|
| 5004 `undefined_name` | a value reads a name the scope does not define | the `.param` that reads it (settle), or the condition or option | the name | "what has no value is refused ..."; "a parameter of a kept arm is global; a condition does not read it" |
| 5006 `cyclic_parameter` | a parameter read while it is being expanded | same | the name found open | "what has no value is refused ..." |
| 5008 `unknown_function`, 3009 `arity` | rules 8 | same | the function | same |
| 2004 `too_deep` | rules 7 and 14 | same | 0 | same; "one value expands to at most `ops_max` rows" |
| 3010 `reads_circuit` | rule 11 | same | 0 | "what has no value is refused ..." |
| 5005 `not_a_number` | a condition or an option whose value is NaN (rule 12) | that statement | 0 | E1's "a condition that is no constant ..." (`0/0`) |
| **5017 `conditional_name`** (new) | a condition reads, directly or through a parameter or a function, a name an `.if` arm defines (rule 5) | the `.if` / `.elseif` | the name the arm defines | "a condition that reads a name an `.if` arm defines is refused"; "a name an `.if` arm defines is barred, and a barred name stays barred"; "a parameter of a kept arm is global; a condition does not read it" |

No existing code says this exactly (3011 `misplaced` would blame the `.param`, which is legal where it stands; 5006 is a parameter
through itself), so step 1 adds the row to `src/core/diag.zig`: `conditional_name = 5017`, title "a condition reads a name an .if
arm defines". `docs/using/diagnostics.md` is pinned to the old catalogue (`src/frontend/tests/lang.zig:203-221`): its row comes at E15.

A statement gets one row: the first name of it that has no value. A `.param` whose value is NaN (`0/0`) is a number NaN, refused
where a condition or an option reads it; a device write of it is E4's check.

## 4. Oracles (none is produced by the code under test; no recorded dump holds a docs deck)

| Test | Oracle |
|---|---|
| "the guide's `.param` and `.func` examples have their values" | language.md:483-485, 832, 845, by hand: 1.8, 20e-12, 0.9, 18/9 = 2, 0.9, 1e-6; tolerance 1e-15 = the reader's accuracy for a decimal fraction (`esp/number.zig:3-8`), whole numbers exact |
| "a name stands for its last definition, wherever it is read" | language.md:490, by hand: b = 2, a = 3, c = 20, q9 = 10 |
| "a chain of parameters longer than the nesting cap settles in statement order" | by hand: p199 = 200; the old reader's #110 (`reader_params.zig:45-48`) |
| "a function is spliced where it is called" | language.md:491, :144, by hand: 81, 5, 11 |
| "what has no value is refused with its code and its name" | the titles `core/diag.zig:131, 143, 144, 164, 166, 168` |
| "a name an `.if` arm defines is barred, and a barred name stays barred" | by hand on the scope alone (statement rows counted from the text); the new code's title |
| "a value that reads a swept name, `temper` or a distribution keeps its tape" | by hand: the rows `live0 2 div`, `live0 2 div 1 add`, `live0 live0 mul`, `2 temper mul`, `1000 30 3 agauss`; language.md:860 (a distribution returns its nominal) |
| "one value expands to at most `ops_max` rows" | the named cap, both sides: f(k)(1) = 2^k in 2^(k+1) − 1 rows; k = 19 is 524288, k = 20 is refused |
| "the docs twins `expressions` and `step_param`: the values of their parameters" | the twins' text and exact rational arithmetic: f0 = 1000, c = 1e-8, r = 10^12/62831853 = 15915.494327375638..., tolerance 1e-12; rval = 1000 |
| "a condition reads the parameters outside every `.if` chain, wherever they stand" | a recorded measurement of ngspice-45: `src/frontend/tests/netlist.zig:716-721`, the two decks re-spelled |
| "a parameter of a kept arm is global; a condition does not read it" | language.md:502-504, :490, by hand; rule 5 |
| "a condition that reads a name an `.if` arm defines is refused" | rule 5 (the lead's ruling), by hand: three refused conditions with their names, one kept; places by searching the text |
| "an option reads the global scope: a parameter and a function defined below it" | language.md:490 and "Options", by hand: 2e-4, 85, 2*60 = 120 |
| "an allocation failure while the scope settles ..." | `std.testing.checkAllAllocationFailures` |

## 5. Steps

The tests join the root E1 made: `src/frontend/elab_tests.zig` gains the line `    _ = @import("elab/globals_test.zig");` after the
line that names `elab/root_test.zig`. Totals of the command: E1 19; step 1 **28** (9 more); step 2 **33** (5 more).

### Step 0: gate (no commit)

`git status --short` empty. The command prints `All 19 tests passed.` Both of these print nothing:
`diff $SPEC/E1/step2/src/frontend/elab/declare.zig src/frontend/elab/declare.zig` and
`diff $SPEC/E1/step3/src/frontend/elab_tests.zig src/frontend/elab_tests.zig`. If one prints (E1's implementer respelled a line):
stop and send the author the diff; the staged files of this section are re-based on it. Run `$Q test core` and note its total N.

### Step 1: the diagnostic row and the scope

1. `src/core/diag.zig`, two insertions. After the line `    unknown_node = 5016,` (unique) insert the line
   `    conditional_name = 5017,`. After the line `    .unknown_node = e("a node nothing connects to"),` (unique) insert the line
   `    .conditional_name = e("a condition reads a name an .if arm defines"),`. `$Q test core` prints `All N tests passed.` with
   step 0's N (its catalogue test walks every code: `src/core/tests/contract.zig:140-151`); `$Q fmt src/core/diag.zig`.
2. `cp $SPEC/E2/step1/src/frontend/elab/globals_test.zig src/frontend/elab/` and
   `cp $SPEC/E2/step1/src/frontend/elab_tests.zig src/frontend/elab_tests.zig`.
3. RED: the command does not compile: `globals_test.zig` imports `globals.zig`, which is not there.
4. `cp $SPEC/E2/step1/src/frontend/elab/globals.zig src/frontend/elab/`. GREEN: `All 28 tests passed.` It may take a few seconds
   more than E1's: one test expands two million rows.
5. Probes: `git add src/core/diag.zig src/frontend/elab src/frontend/elab_tests.zig` first. For each row: the one-line edit in
   `globals.zig`, the command, the named test among the failures, `git checkout -- src/frontend/elab/globals.zig`. After the
   four, `git diff --stat` prints nothing and the command is green. Rows 1 and 2 edit the same text, `(slot.* != barred)`, unique.

   | Edit | A test that must fail | With |
   |---|---|---|
   | `(slot.* != barred)` → `(slot.* == 0)` | "a name stands for its last definition, wherever it is read" | expected 2, found 1 |
   | `(slot.* != barred)` → `(true)` | "a name an `.if` arm defines is barred, and a barred name stays barred" | its first `expect` |
   | `if (reads.live or reads.temper or reads.draws) {` → `if (reads.live or reads.temper) {` | "a value that reads a swept name, `temper` or a distribution keeps its tape" | expected `1000 30 3 agauss`, found an empty string |
   | `try s.out.ops.appendSlice(s.arena, args[k]) else` → `try s.out.ops.appendSlice(s.arena, args[0]) else` | "a function is spliced where it is called" (and the guide's examples) | expected 5 |

6. `$Q fmt`, `$Q style` on `src/frontend/elab/globals.zig src/frontend/elab/globals_test.zig src/frontend/elab_tests.zig`.
   `loc src/frontend/elab`: production 418, test 683.
7. Commit (`git add` the four files):

   ```text
   elab: the global scope: a parameter stands for its last definition, a function is spliced where it is called

   globals.Scope over the reader's rows: each `.param` settled once as a number, or with its
   tape when it reads a swept name, `temper` or a distribution; a value expanded onto one closed
   tape (a constant global is a number, a `.func` call its body with each formal replaced by its
   argument's rows); what has no value is a refusal the caller reports. A name an `.if` arm
   defines can be barred from a scope: reading it is the new code 5017, conditional_name
   (core/diag.zig). Bounds: 64 levels, 2^20 rows.
   Oracles: language.md "Parameters and functions" and its examples by hand; core/diag.zig's titles;
   the caps, both sides; the twins expressions and step_param by exact arithmetic.
   Red: four one-line probes (first definition wins, a bar lifted, a distribution folded, the wrong
   argument). Green: $Q test file src/frontend/elab_tests.zig, All 28 tests passed; $Q test core
   unchanged. src/frontend/elab: 247 -> 418.
   ```

### Step 2: `declare` reads the scope

1. `cp $SPEC/E2/step2/src/frontend/elab/globals_test.zig src/frontend/elab/` (5 tests more, through `declare`).
2. RED: the command does not compile: the new tests read `Declared.scope`, a field E1's `Declared` does not have.
3. `cp $SPEC/E2/step2/src/frontend/elab/declare.zig src/frontend/elab/` (by step 0, the change against E1's file is exactly
   the 12 hunks of `declare.diff`). GREEN: `All 33 tests passed.`
4. Probes, as in step 1, on `src/frontend/elab/declare.zig` (each old text is unique in it):

   | Edit | A test that must fail | With |
   |---|---|---|
   | `.armed = true });` → `.armed = false });` | "a condition that reads a name an `.if` arm defines is refused" | expected three `conditional_name` rows, found none |
   | `if (kind == rows.Kind.of(.param)) w.u.define(` → `if (false) w.u.define(` | "a condition reads the parameters outside every `.if` chain, wherever they stand" | found `r0 r2` |
   | `if (kind == rows.Kind.of(.option)) try w.option(at);` → `if (false) try w.option(at);` | "an option reads the global scope ..." (and E1's option tests) | expected 2e-4 |
   | `if (w.scan) return;` → `if (false) return;` | E1's "a section the file does not define, and one it defines twice" | each row twice |

5. `$Q fmt`, `$Q style` on `src/frontend/elab/declare.zig src/frontend/elab/globals_test.zig`. `loc src/frontend/elab`:
   production 432, test 806.
6. Commit:

   ```text
   elab: declare reads the global scope; a condition that reads a name an .if arm defines is refused

   The deck is walked twice. The first walk reads the `.param` and `.func` outside every `.if`
   chain, which a condition reads wherever they stand, and enters every arm, kept or not: a name
   an arm defines is barred, and a condition that reads it, directly or through another
   parameter, is conditional_name at the condition, never a silent read of another definition.
   The second walk is the full one; then every kept parameter is settled in statement order and
   every option folded over the settled scope. E1's constant reader goes.
   Oracles: a recorded measurement of ngspice-45 (frontend/tests/netlist.zig:716-721), the decks
   re-spelled; the barred-name rule and language.md by hand; a failing allocator. E1's 19 tests
   are unchanged.
   Red: four one-line probes (arms not marked, walk 1 defines nothing, no option folded, walk 1
   reports). Green: $Q test file src/frontend/elab_tests.zig, All 33 tests passed.
   src/frontend/elab: 418 -> 432.
   ```

## 6. What E2 must NOT do (it belongs to the section named)

- A `.subckt`'s own parameters and defaults ("own, then global", language.md:488-489), a `.param` or `.func` inside a `.subckt`,
  instance paths: **E3**. It resolves a subcircuit's names first and reads the rest through this scope; it makes `put` public
  when it calls it. Not now.
- Device and model values, the unit a parameter keeps (language.md:146-150), a write of a NaN: **E4**, **E7**.
- Which names are swept, `Scope.live`'s rows, `Plan.live`, the values of kept tapes per variant, lanes: **E11**.
- Drawing a distribution, site keys, `seed`: **E12**. `.alter` redefining a parameter, a condition over a swept name: **E13**.
  `optimize(...)` beyond its initial value: **E14**.
- No change to `root.zig`, to a test of E1, to `src/core`, `src/frontend/esp`, `build.zig`, docs; no new diagnostic code; no
  helper, field, `pub` item or test this spec does not give.

## 7. Integration, not for the implementer

- Lane, when memory allows: `Q_LANE=1 $Q utest frontend-elab_tests` → `run test 33 pass (33 total)`; the `core` root's total is
  unchanged by the new code.
- The plan's oracle (bound semantic hash of `expressions`, `step_param`): with `prepdump` and E4.
- `docs/using/diagnostics.md` gets the row `E5017` with the catalogue at E15.
- **Guide sentences owed** (the lead adds them to `docs/using/language.md`):
  1. "Structure": "A condition reads the parameters and functions defined outside every `.if` chain, wherever they stand."
  2. "Structure": "A condition may not read a name that an `.if` arm defines, whether or not that arm is kept: write the choice
     as one definition with `?:` instead."
  3. "Parameters and functions": "A parameter may be read above its definition."
  4. "Parameters and functions": "A function's body reads its own arguments and the top-level parameters."
  5. "Parameters and functions": "Parameters read through one another and function calls nest 64 levels."

## For E12

A distribution's draw key (`Plan.live.site_keys`, `core/plan.zig:93-94`) must name the GLOBAL that defines the call, so that every
reader of one global shares its draw (old: `reader_subst.zig:103-112`, the key is the defining parameter's name and the call's
ordinal in its text). Here a kept tape is copied whole into each reader (`Scope.read`, the `.kept` prong) and the copy no longer
says which global its rows came from. E12 must record, per kept tape, the site key of each of its draw rows where `Scope.fold`
keeps the tape, and carry those keys where `Scope.read` copies it. Nothing in E2 may be relied on to recover them afterwards.

## 8. Decisions (reviewed by the lead)

1. **Rule 5, as ruled:** a condition reads only what stands outside every `.if` chain, and one that reads a name any arm defines
   or redefines, kept or not, is refused with 5017 at the condition. The old reader let a kept arm's `.param` reach later
   conditions (`reader_walk.zig:47-55`); no corpus deck has a `.param` in an `.if` (3 decks use `.if`).
2. Accepted: a body reads its formals and the global scope (rule 10; the old inlining also saw the caller's formals,
   `reader_subst.zig:170-177`).
3. Accepted: `too_deep` (2004), `arity` (3009) and `reads_circuit` (3010) are raised by elaboration; one code is added, 5017.
4. Accepted: a condition reads through at most 64 unsettled links (scope `u` is not settled in statement order first).
5. Accepted: every distribution keeps its tape, with or without a Monte Carlo card (3.4).
6. Accepted: a NaN parameter is refused where a condition or an option reads it, not at its definition.
7. `Scope.live` is a column E2 allocates and only E11 fills.

## 9. Stop rules

A mismatch with this spec (a total, a red reason, a probe that does not fail, a `diff` that prints), a test that compiles and
fails, a line you cannot respell in two tries, anything unclear: stop, message the author with the file, the line, the command and
its output, and wait. Never edit an assertion to pass, never skip a test, never start section 6's work.

Final report to `main` (at most 15 lines): one line per step (commit hash, subject, tests N of N); `loc src/frontend/elab`; every
line respelled under fact 2; every question asked and its answer; anything not done.
