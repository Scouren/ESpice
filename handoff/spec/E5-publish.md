# Spec E5: publish and the `Prepared` adapter

Read `RULES.md` in this directory first, then all of this file. Zig is 0.18.0-dev.349.

**Every number below was printed by a run** of the staged files on this toolchain (author's phase 2, base 1fda8b3,
2026-11-27, 4 cores, 15 GB); two lines were respelled to compile (section 12). Nothing here is "expected".

- Section: **E5** of `E-elaborator-plan.md` part 4 ("E5 publish and the `Prepared` adapter", ceiling 200). It builds on
  E1 to E4 (in the tree at 22634fd) and on **P4** (`device.build`; spec `P4-build.md` and `P4/`, committed at 7ea2c50,
  landed as e89a8ef, 0dd1897, 1fda8b3). Base: `dev/netlist-language` at **1fda8b3** ("device: build binds a core.Design
  through the catalog's one binder and freezes the circuit").
- Worktree `.`, the branch your launch prompt names. Spec author: the session that hands you this file.
- `$SPEC` = this directory. `$SPEC/E5/step1` .. `step5` hold the byte-exact files of each step at their paths in the tree.
  Each staged file that replaces a file of the base (or of an earlier step) has a `.diff` beside its step, to read, not
  to apply.
- Files owned. Created: `src/frontend/elab/publish.zig`, `publish_test.zig` (step 2), `src/frontend/tests/elab_agree.zig`
  (step 3). Replaced by a staged version: `src/frontend/elab/root.zig`, `root_test.zig`, `expand.zig`, `expand_test.zig`,
  `template.zig`, `template_test.zig`, `testing.zig` (step 1); `src/frontend/elab_tests.zig` (step 2);
  `src/frontend/Jobs.zig`, `src/frontend/tests/build_agree.zig` (step 3); `src/espice/config.zig`, `src/espice/Problem.zig`,
  `src/tests/lang_deck.zig` (step 4); `tools/prepdump.zig`, `tools/golden.sh`, `TESTING.md` (step 5). Nothing else: not
  `src/core` (no contract column, no diagnostic code), not `src/device`, not `src/frontend/esp`, not `build.zig`, not
  `src/main.zig`, `src/c_api*`, `include/espice.h`.
- **What `espice` runs by default does not change.** `Options.language` defaults to false; no CLI flag and no C API field
  sets it. Only tests, `prepdump --lang` and `golden.sh run --lang` take the new path until the swap (E15).

## The first questions, answered

1. **Which names become which rows.** After `device.build`, as the old pass makes them (section 2.2): `Plan.sources`
   (drive node and branch, output node, the AC vector, the V/I binding rows, every source's AC row), `Plan.record.probes`
   and `probe_labels` (the branch current of each vsource, inductor and vcvs, then every named node by row),
   `Report.probe_labels`, `card_names`, `card_models`; plus the three deck fields with no column (`cards`, `n_devices`,
   `emir_ports`). The plan's other E5 items move (correction 2): `opvars` need `.probe op()` (E10), `start.ic` rows need
   `.ic` (E9), `noise_gaps` need models (E7). Their columns already reach the deck through the adapter.
2. **The adapter.** `publish.deckOf` copies every `core.Plan` and `core.Report` column into its `core.Deck` field (README
   decision 2: nothing outside `src/core` reads `Design`, `Plan` or `Report`; the analysis and the output keep reading
   `Prepared`). A later section that fills a column is published with no edit to E5's code.
3. **`elaborate` (E4 section 9, "For E5").** `elaborate(arena, deck: *Deck, devices: anytype)`: `declare`, then (no error)
   `template.compile`, then (no error) `expand.expand(expand.width, ...)`; `diags` = their rows joined; `design` = the
   expansion's with `tnom_c`. Its one caller passes `&device.Builtins.descriptors`.
4. **The callers, and the default.** `src/espice/Problem.zig:426-429` (the plan's `:418-421`, moved) take
   `frontend.prepareLanguage` when `Options.language`, the legacy three calls otherwise; `tools/prepdump.zig:203-206`
   (`frontEnd`) the same under `--lang`. At the swap each keeps one call.
5. **What E5 takes from E6 and E9 so a twin runs end to end, and which twins wait.** From E6: a source's `dc` (one row of
   `template.typed`) and the `pulse_td` park of a source with no wave (the old pass: `net_publish.zig:124-126`). From E9:
   an `.op` with neither `at=` nor `sweep=` (one query at the deck's tolerances). Then **`divider` runs**. `rc_lowpass` waits
   for E6 (`wave=pulse`, `ac=`) and E9 (`.ac`, `.tran`); `opamp_subckt` for E6 (`ac=`) and E9 (`.tf`, `.ac`). Every
   statement the stages do not read yet is refused (`Elaborated.unread`, `error.NotElaborated`), never dropped.
6. **The oracle, named before the code.** The legacy path: (a) light, the old pass's rules applied by hand to bound rows
   written by hand (`publish_test.zig`); (b) heavy, the language twin through `prepareLanguage` against the legacy twin
   through `prepare`+`build`: the circuit in every field `dumpBound` prints and more (P4's `expectSameCircuit`), the deck
   in every field, part by part, bits for numbers, names under the `flat_name` rule (`elab_agree.zig`), on `divider` and two
   decks written here (a hierarchy; every source and controlled source E5 admits); (c) the run, values equal by `==` (so -0 and +0 are one), every query's
   columns and points (`lang_deck.zig` `expectTwins`, the existing twin comparator) on `divider` and the flat deck. The
   plan's `tools/golden.sh pairs` over `prepdump --lang` is integration (section 9): the wrapper builds no executable.

## 0. Hard facts

1. Only the wrapper runs Zig, one command at a time, from the top of the worktree:

   ```sh
   Q=handoff/bin/q
   SPEC=handoff/spec
   $Q test file src/frontend/elab_tests.zig   # light; green ends `All N tests passed.` then `Q_EXIT=0`
   $Q check <root>                            # type-check only: frontend-Jobs, tests-espice, main, c_api, tools-prepdump
   $Q utest <root>                            # heavy: frontend-Jobs (step 3), tests-espice (step 4); ONCE, after the commit
   $Q fmt <files> ; $Q style <files>          # clean prints only `Q_EXIT=0`
   python3 -I handoff/bin/loc <paths>         # production and test lines
   bash tools/golden.sh --self-test           # step 5; no Zig
   ```

   Before each `q check` or `q utest`: `free -g` shows at least 10 GB available and `df -h /home/user` at least 15 GB.
   Never `q corpus`, `zig build test`, `zig` or `nix`.
2. Costs measured by the author on this machine (4 cores, 15 GB): `q test file src/frontend/elab_tests.zig` 1.1 s
   (light); `q check frontend-Jobs` 6 min 21 s the first time after P4's merge, 42 s after an edit; `q utest
   frontend-Jobs` 2 min 49 s; `q check tests-espice` 25 to 48 s; `q utest tests-espice` 5 min 14 s, its compile 5 GB
   peak (`MaxRSS:5G`); `q check c_api` 1 min 33 s; `q check tools-prepdump` 45 s; `q check main` 4.8 s before step 4,
   3.7 s after (P4's fact 1, the catalog's cost in `main`: not measurable, `check main` does not reach it).
3. One commit per step, the subject and body given, then the attribution lines your session is told to end commits with.

## 1. Plan corrections (the spec is built on these)

| # | The plan says | Fact | This spec |
|---|---|---|---|
| 1 | ceiling 200 production lines | measured with `loc`: **+277** (`src/frontend/elab` 1157 → 1355: `root.zig` 29 → 82, `expand.zig` +4, `template.zig` +4, `publish.zig` 137; `Jobs.zig` 275 → 342; `src/espice` 2514 → 2521; `tools/prepdump.zig` 257 → 262) | built as measured; what could leave: decision 1 |
| 2 | names to rows: `opvars` (`op()`), `start.ic` rows, `noise_gaps` | `op()` is read by `.probe`/`.meas` (E10), `.ic` by E9, a noise gap is a `.model` key (E7); none reaches E5 | E5 writes none of them; the adapter carries their columns (`Plan.record.opvars...`, `Plan.start`, `Plan.admission.noise_gaps`) |
| 3 | oracle: plan and report hashes of every twin E4 covers (`divider`, `rc_lowpass`, `opamp_subckt`) | those of `rc_lowpass` and `opamp_subckt` need E6's `ac=`, `wave=` and E9's `.ac .tran .tf` | `divider` end to end; the hierarchy and the source rules on two decks written in `elab_agree.zig`; the other twins `NotElaborated` until E6, E9 |
| 4 | `Problem.zig:418-421` | the three calls are at `:426-429` at the base | `:426-429` |
| 5 | "Replaces: prepared_deck, prepared_opvars, prepared_soa, net_publish, net_branches, Jobs.zig" | the old path ships until E15 | nothing deleted; E5's code does not call those files, so plan part 5 can delete them |
| 6 | "Depends: E4" | `device.build` is P4's | depends on E4 and P4 |
| 7 | (not said) | `elaborate` takes `*const Deck`; E4's expansion interns names, so it needs `*Deck` and the device table | `elaborate(arena, *Deck, devices)`; E1's tests call it so (step 1) |

## 2. The rules

### 2.1 What the stages read (`root.zig` `reads`; `Elaborated.unread`)

Read: `.title .param .func .model .subckt .global .option`; `.op` with neither `at=` nor `sweep=`; an instance of
`resistor capacitor inductor vcvs vccs vsource isource` or of a subcircuit, that gives no optional setting other than a
source's `dc` (so no `ic=`, `wave=`, `ac=`, `acphase=`, `port=`, `z0=`, `distof*=`, `hblin_*=`). Not read: every other
directive (`.connect` too: no stage handles it), and `mutual cccs ccvs bsource tline`. `unread` is the first statement not
read, looking at the top level in include order (`Declared.order`), then every template's instances (`Templates.insts`).
A `.model`'s instance is `unknown_master` already (E3, KNOWN GAP E7). `prepareLanguage` turns `unread` into
`error.NotElaborated`, logged `path:line:col: the elaborator does not read this statement yet`.

### 2.2 Names to rows (`publish.zig`; the old pass: `net_builder.zig` `publish`, `net_card.zig:100-178`)

The bound circuit's batches come in the order `device.build` staged them (letters `vlifhwkabcdeg...`); a design batch's
instance k sits at bound place `at[k]` (the inverse of `Hooks.original_ids`, else k: `prepared_deck.zig` `frozenIndices`).

| Column | Rule |
|---|---|
| `Deck.cards` | per bound batch, per instance k in design order: `{device, at[k], name}` |
| `Plan.record.probes`, `probe_labels` | per bound batch in order, for `vsource`, `inductor`, `vcvs` (role `vsource`/`branch`): `i(<name>)` at `rows[at[k] * n_u + ports]` (their one unknown past the ports, the branch: `net_card.zig:128,201`, `net_passive.zig:143`); then every row r in 1..n that a design node names, `v(<name>)` |
| `Plan.sources.source_node`, `source_branch` | the first vsource bound: its pin 0's row and its branch; ground (0) without one |
| `output_node` | the row of the design's last node (the old reader's last net; E4 numbers nodes in its order) |
| `ac_drive` | 2n zeros: no source has an `ac=` yet (it is `unread`) |
| `bindings` | V rows (name, branch, pos, neg; `distof1`, `distof2` {0, 0}), I rows (name, pos, neg); `ports` empty; `ac_sources`: each vsource `{name, 0, branch, 0, 0, {1, 0}}`, then each isource `{name, pos, neg, m·0, m·0, {m, m·0}}`, m its last write to its multiplier ordinal (`m`, else `mfactor`), 1 without one |
| `Report.card_names` | `CardNames.init(cards)`; `card_models` `CardNames.init(&.{})` (the old path's value for a deck with no `.model`) |
| `emir_ports` | per bound batch, its vtable's `num_ports` (`portCounts`) |
| `n_devices` | `Design.deviceCount()` |

### 2.3 Sources (from E6, the minimum for `divider`)

`template.typed`: `.vsource, .isource => dc -> dc`. A vsource or isource with no `wave=` gets one more write,
`pulse_td = 1e30`, when its device resolves `pulse_td` (the old pass parks a non-PULSE source's delay past every stop:
`net_publish.zig:124-126`; P4's `build_agree` writes it by hand for the same reason).

### 2.4 Refusals and rows

Reader rows, then elaboration rows, then at most one binder row: `device.Refusal` (`code`, `batch`, `instance`) becomes
`template.diagAt(deck, code, Elaborated.stmts[batch][instance], 0)`, the instance's statement (E4 keeps it per batch:
`Expanded.stmts`). Each row is logged `path:line:col: E5005: <title>` (`W` for a warning); an error row is
`error.ParseError`, as the `.espice 1` front's.

## 3. Data shapes

Six questions (`publish.zig`). **What:** per bound batch its instances' rows; per instance its card, its probe, its source
rows. **How much:** batches ≤ one per device (P4 asserts); instances, probes, rows < 2^32 (the circuit's); allocated
from the counts in `arena`. **Written:** once, by `publish`, into `Elaborated.plan`, `report` and the returned deck.
**Read:** by the analysis and the output through `Prepared.deck`, for the session. **Together:** an instance's branch
row, pins and name; a source's binding and AC rows. **Lifetime:** `sim_arena` (the session's): the reader's rows, the
elaboration and the published tables all live there, so the deck shares their slices with no copy (decision 2).

| Type | Fields, widths |
|---|---|
| `publish.Role` `enum(u8)` | `other vsource branch isource` |
| `publish.Batch` | `design: u32` (a design batch), `role`, `ports: u32`, `n_u: u32` (the ABI's widths), `rows: []const u32`, `ids: []const u32`, `mult: ParamId` (u16) |
| `publish.Bound` | `n: u32`, `node_rows: []const u32` (one per design node), `batches: []const Batch` |
| `Elaborated.stmts` | `[]const []const u32`: per design batch, per instance, its statement |
| `Elaborated.unread` | `u32`, `rows.none` for none |

Loops: batches × instances; rows 1..n; no recursion. No lane axis: once per circuit, each instance a few appends of
names and rows (as P4's binding, section 5 there). One thread: 1 and N threads cannot differ.

## 4. Public surface (verbatim in the staged files, with every doc comment)

```zig
// elab/root.zig (step 1)
pub const Elaborated = struct { design, plan, report, stmts: []const []const u32 = &.{}, diags, unread: u32 = rows.none };
pub fn elaborate(arena: Allocator, deck: *Deck, devices: anytype) Allocator.Error!Elaborated
// elab/expand.zig (step 1): Expanded gains
stmts: []const []const u32 = &.{},
// elab/testing.zig (step 1): moved from expand_test.zig
pub const Fake = struct { ..., pub fn resolve(d: *const Fake, key: []const u8) ?core.design.ParamId }; pub const fakes = [_]Fake{ ... };
// elab/publish.zig (step 2)
pub const Role = enum(u8) { other, vsource, branch, isource };
pub const Batch = struct { design: u32, role: Role, ports: u32, n_u: u32, rows: []const u32, ids: []const u32 = &.{}, mult: ParamId = .none };
pub const Bound = struct { n: u32, node_rows: []const u32, batches: []const Batch };
pub fn publish(arena: Allocator, deck: *const Deck, el: *Elaborated, bound: Bound) Allocator.Error!core.Deck
// Jobs.zig (step 3)
pub fn prepareLanguage(io: std.Io, lib: *const device.Library, sim_arena: Allocator, scratch: Allocator, input: Source, diags: *[]const core.Diag) !Prepared
// tests/build_agree.zig (step 3): private -> pub, moved above `// ---- private ----`
pub fn expectSameCircuit(old: *device.Circuit, new: *device.Circuit) !void
// espice/config.zig (step 4), in Options
language: bool = false,
// tools/prepdump.zig (step 5): `--lang`; tools/golden.sh: `run [--jobs N] [--zig ZIG] [--lang] ...`
```

| Function | Assertions (two or more) | Loop bound |
|---|---|---|
| `elaborate` | ≥ 1 file; no reader error; no SOA limit; one `stmts` row per batch | `Declared.order` |
| `firstUnread`, `reads` | each list within the statements; `stmt` a statement; an instance where no directive | order + template instances |
| `publish` | `node_rows` parallel to the nodes, ground 0; one bound batch per design batch; rows = count × n_u; a branch device has `ports + 1` unknowns; a node's row is a row and not ground | batches × instances; n |
| `multiplier` | k an instance; its writes a run | its writes |
| `deckOf` | bindings set; labels parallel to probes | none |
| `prepareLanguage` | ground stays row 0; one statement row and one bound batch per design batch | files; bound batches × design batches |
| `logRows` | the rows appended in full | the rows |

Error set of `prepareLanguage`: `OutOfMemory`, `ParseError`, `NotElaborated`, and `device.build`'s `TooManyNodes`, freeze
errors (`Refused` becomes a row and `ParseError`).

## 5. Tests and their oracles

`root_test.zig` (step 1; 3 new, 4 changed: `elaborate`'s new arguments; `include_lib` now expects one `unknown_master`,
KNOWN GAP E7; the allocation test also runs a deck through every stage), `expand_test.zig` and `template_test.zig` (a
source's `dc` is now written: `0:10`, `0:0`, `0:num`, `0:1`; the batch `first` of `divider`'s vsource `{2, 3}`):

| Test | Oracle |
|---|---|
| "the docs twin `divider` elaborates end to end: its design, every statement read, one operating point" | the twin's text by hand: statements 0..4, batches r1 r2 / v1, writes 1000 3000 10, stmts `{2,3}` `{1}`, one `.op` at the default tolerances |
| "each `.op` is one operating point at the deck's tolerances" | language.md "Options"; `applyDeckOptions` copies the deck's tolerances into each query |
| "the first statement no stage reads yet is `unread`; ..." | section 2.1 by hand on eight decks and the twins `rc_lowpass` (V1), `opamp_subckt` (VIN) |

`publish_test.zig` (step 2; 4 tests; the command's total 59 → 63):

| Test | Oracle |
|---|---|
| "the docs twin `divider`, bound: its probes, its drive, its output node, its source rows and its cards" | the old pass's rules by hand on P4's hand-derived divider rows (V1: `in` 1, branch 2; R1: `out` 3; ground's row the trash row n = 4, `layout.zig:78`) |
| "a reordered batch, a current source with `m`, an inductor and two vcvs, bound" | by hand: rows in letter order, E2 before E1 (`ids` 1 0), I1's unit 2 from `m=2` |
| "every plan and report column reaches its deck field" | core/plan.zig, report.zig, deck.zig: each column holds its own value, the deck holds that very slice or value |
| "an allocation failure while a design is published is OutOfMemory, with nothing leaked" | `checkAllAllocationFailures` |

`elab_agree.zig` (step 3, root `frontend-Jobs`, 4 tests; 124 → 128):

| Test | Oracle |
|---|---|
| "the docs twin divider prepares through the reader and the elaborator as through the legacy path" | the legacy path, every field (docs/examples/divider.sp and tests/lang/examples/divider.esp byte for byte) |
| "a hierarchy prepares as its legacy twin: ..." | the legacy path; `opamp_subckt` less its `ac=`, `.tf`, `.ac`, R1 a number |
| "every source the elaborator reads, an inductor and both voltage-controlled sources prepare as their legacy twin" | the legacy path; V, I with `m=2`, R, L, C, E, G |
| "a value a device refuses is a row at its statement; a statement no stage reads yet is NotElaborated" | by hand: `r=1e308*10` is +inf, which only the binder refuses (`non_finite` → `not_a_number`, P4 2.2) |

`lang_deck.zig` (step 4, root `tests-espice`, 2 tests; 262 → 264, 6 skipped as before; values compared by `==`): "the docs twin divider and a deck of every source the
elaborator reads run through it as their legacy twins" (oracle: the legacy run, every query's names, points and values bit
for bit, `expectTwins`), and "the language path refuses what it does not read yet: a live parameter, a statement".
`golden.sh --self-test` (step 5): `--lang` reaches prepdump (a stub that marks its row when given `--lang`).

## 6. Steps

### Step 0: gates (no edit)

`git status --short` prints nothing; `git log --oneline -1` shows `1fda8b3 device: build binds a core.Design ...`. `$Q
test file src/frontend/elab_tests.zig`: `All 56 tests passed.` `loc src/frontend/elab`: production 1157, test 1772. Heavy
baselines (P4's step 3 run; you do not rerun them): `q utest frontend-Jobs` `run test 124 pass (124 total)`; `q utest
tests-espice` 262 tests at the base (264 after step 4 less its 2; not run at the base by the author).

### Step 1: `elaborate` runs every stage, plans each `.op`, and names the first statement no stage reads

1. `cp $SPEC/E5/step1/src/frontend/elab/{root_test,expand_test,template_test,testing}.zig src/frontend/elab/`.
2. RED: the command does not compile:
   `src/frontend/elab/root_test.zig:47:27: error: expected 2 argument(s), found 3` (and one per further call).
3. `cp $SPEC/E5/step1/src/frontend/elab/{root,expand,template}.zig src/frontend/elab/`. GREEN: `All 59 tests passed.`
4. Probes: each edit alone; copy the file first, run the command, then restore the file from that copy (the step is not
   committed yet). Each old text occurs once.

   | File | Edit | Fails | Printed |
   |---|---|---|---|
   | template.zig | `.vsource, .isource => &[_][2][]const u8{.{ "dc", "dc" }},` → `.vsource, .isource => &[_][2][]const u8{},` | template_test "the top level is template 0 ...", the opamp twin's; expand_test's twin tests; root_test's divider | `54 passed; 0 skipped; 5 failed.` |
   | root.zig | `.op => deck.row(.op, stmt).at == null and deck.row(.op, stmt).sweep == null,` → `.op => true,` | "the first statement no stage reads yet ..." | `58 passed; 0 skipped; 1 failed.` |
   | root.zig | `if (comptime @typeInfo(F) == .optional and !std.mem.eql(u8, name, "dc")) {` → `if (comptime @typeInfo(F) == .optional) {` | the divider test and the unread test | `57 passed; 0 skipped; 2 failed.` |
   | root.zig | `for ([_][]const u32{ order, insts }) \|stmts\| {` → `for ([_][]const u32{order}) \|stmts\| {` | the unread test (L1 in a body) | `58 passed; 0 skipped; 1 failed.` |
   | root.zig | `.{ .op = .{ .tol = o.defaults.tol } }` → `.{ .op = .{} }` | "each `.op` is one operating point ..." | `58 passed; 0 skipped; 1 failed.` |
   | expand.zig | `c.stmts[k] = inst.stmt;` → `c.stmts[k] = 0;` | the divider test | `58 passed; 0 skipped; 1 failed.` |

5. `$Q fmt` and `$Q style` on the seven files: `Q_EXIT=0`. `loc src/frontend/elab`: production 1157 → 1218, test 1772 →
   1847.
6. Commit the seven files:

   ```text
   elab: elaborate runs declare, compile and expand, plans each .op, and names the first statement no stage reads

   elaborate(arena, *Deck, devices): declare, then template.compile, then expand.expand at
   expand.width, each when the stages before found no error; the design with tnom_c; one .op
   query at the deck's tolerances per .op with neither at= nor sweep=. Elaborated.stmts: each
   instance's statement, kept by the expansion, where a binding refusal is reported.
   Elaborated.unread: the first statement no stage reads yet (an analysis other than a plain
   .op, a source setting other than dc, ic=, a reference, a line, .connect), so the language
   path refuses a deck rather than drop what it says. template.typed reads a source's dc, and
   a source with no wave parks pulse_td at 1e30 (the old pass, net_publish.zig:124-126). The
   device table of E4's tests moves to elab/testing.zig.
   Oracles: the docs twin divider by hand; language.md "Options"; each unread deck by hand; a
   failing allocator. E1's twin include_lib now reports unknown_master (KNOWN GAP E7).
   Red: root_test.zig did not compile (elaborate's new arguments); six probes.
   Green: $Q test file src/frontend/elab_tests.zig, All 59 tests passed. src/frontend/elab:
   1157 -> 1218.
   ```

### Step 2: names to rows, and the plan and report as `core.Deck`

1. `cp $SPEC/E5/step2/src/frontend/elab/publish_test.zig src/frontend/elab/`; `cp $SPEC/E5/step2/src/frontend/elab_tests.zig
   src/frontend/` (one line: `_ = @import("elab/publish_test.zig");`).
2. RED: `src/frontend/elab/publish.zig:1:1: error: unable to load "publish.zig": FileNotFound`, then
   `src/frontend/elab/publish_test.zig:22:25: note: file imported here`.
3. `cp $SPEC/E5/step2/src/frontend/elab/publish.zig src/frontend/elab/`. GREEN: `All 63 tests passed.`
4. Probes (as in step 1):

   | Edit in publish.zig | Fails | Printed |
   |---|---|---|
   | `const branch = b.rows[at[k] * b.n_u + b.ports];` → `const branch = b.rows[k * b.n_u + b.ports];` | "a reordered batch ..." | `62 passed; 0 skipped; 1 failed.` |
   | `for (b.ids, 0..) \|id, q\| at[id] = @intCast(q);` → `for (b.ids, 0..) \|id, q\| _ = .{ id, q };` | "a reordered batch ..." | `62 passed; 0 skipped; 1 failed.` |
   | `s.output_node = bound.node_rows[bound.node_rows.len - 1];` → `s.output_node = bound.node_rows[1];` | both bound tests | `61 passed; 0 skipped; 2 failed.` |
   | `.unit = .{ m, m * 0 } };` → `.unit = .{ 1, 0 } };` | "a reordered batch ..." | `62 passed; 0 skipped; 1 failed.` |
   | `pins[1])] });` → `pins[0])] });` | both bound tests (V1's neg) | `61 passed; 0 skipped; 2 failed.` |
   | `.nodeset = plan.start.nodeset,` → `.nodeset = plan.start.ic,` | "every plan and report column reaches its deck field" | `62 passed; 0 skipped; 1 failed.` |
   | `.deck_tol = plan.defaults.tol,` → `.deck_tol = .{},` | "every plan and report column reaches its deck field" (its `reltol` 1e-4) | `62 passed; 0 skipped; 1 failed.` |

5. `$Q fmt`, `$Q style` on the three files. `loc src/frontend/elab`: production 1218 → 1355 (`publish.zig` 137), test 1847
   → 2019.
6. Commit:

   ```text
   elab: publish: the rows a bound design's names take, and the plan and report as today's core.Deck

   publish.publish(arena, deck, el, bound): from what binding made of the design (Bound: rows,
   node rows, each bound batch's unknown rows, bound order, role), as the old pass makes them:
   the probes are each vsource's, inductor's and vcvs's branch current, then every named node
   by row; the drive is the first vsource; the output node the last node; each source has its
   binding row and its AC row (an isource's scaled by its m). Plan.sources, Plan.record,
   Report.probe_labels, card_names, card_models filled; deckOf copies every plan and report
   column into core.Deck, so a later stage's column is published with no edit here (README
   decision 2). Cites net_builder.zig publish, net_card.zig:100-178, prepared_deck.zig.
   Oracles: the old pass's rules by hand on hand-bound rows (P4's divider; a reordered vcvs
   batch, an isource with m, an inductor); each column into its field; a failing allocator.
   Red: publish.zig missing; seven probes. Green: $Q test file src/frontend/elab_tests.zig, All 63
   tests passed. src/frontend/elab: 1218 -> 1355.
   ```

### Step 3: `prepareLanguage`, and the language path against the legacy path

1. `cp $SPEC/E5/step3/src/frontend/tests/elab_agree.zig $SPEC/E5/step3/src/frontend/tests/build_agree.zig
   src/frontend/tests/`. In `src/frontend/Jobs.zig`, after the line `    _ = @import("tests/build_agree.zig");` add the line
   `    _ = @import("tests/elab_agree.zig");`.
2. RED: `$Q check frontend-Jobs`: `src/frontend/tests/elab_agree.zig:158:24: error: root source file struct 'Jobs' has no
   member named 'prepareLanguage'` (and `:192:52`), `error: 2 compilation errors`.
3. `cp $SPEC/E5/step3/src/frontend/Jobs.zig src/frontend/` (it holds that line). `$Q check frontend-Jobs`: `Q_EXIT=0`.
4. `$Q fmt`, `$Q style` on the three files. Commit, then GREEN: `$Q utest frontend-Jobs`: `run test 128 pass (128
   total)` (its stderr shows the old path's `options:` warnings, as at the base).
   Probes (run by the author once, both edits together in one `q utest frontend-Jobs`, then restored; you do not rerun
   them): P1 step 1's template.zig `.number = 1e30 });` → `.number = 1e29 });` (the `pulse_td` park) and P4 Jobs.zig
   `const at = el.stmts[refusal.batch][refusal.instance];` → `const at: u32 = 0;` printed `run test 124 pass, 4 fail
   (128 total)`, failing "the docs twin divider prepares ...", "a hierarchy prepares ...", "every source the elaborator
   reads ..." (P1: the vsource's `pulse_td` bits) and "a value a device refuses is a row at its statement ..." (P4).
5. `loc src/frontend/Jobs.zig`: production 275 → 342; `src/frontend/tests/elab_agree.zig` test 150.
6. Commit:

   ```text
   frontend: prepareLanguage reads a deck in the language through the reader, the elaborator and device.build

   Jobs.prepareLanguage: esp.parse, elab.elaborate over the built-in catalog, device.build,
   then publish into a Prepared; every row logged with its place (ParseError on an error, as
   the .espice 1 front); a binder refusal becomes a row at its instance's statement; a
   statement no stage reads yet is NotElaborated. Nothing ships through it: Problem and
   prepdump still call prepare, loadModels and build. build_agree.expectSameCircuit is public.
   Oracle: the legacy path, a differential test: the docs twin divider (both texts byte for
   byte), a hierarchy (opamp_subckt less its AC drive and .tf/.ac) and a deck of every source
   and controlled source the elaborator reads give the same circuit in every field the bound
   golden prints and the same core.Deck in every field, names under flat_name's rule; a
   refusal's row by hand. Red: q check frontend-Jobs, no member prepareLanguage.
   Green: q utest frontend-Jobs, 128 pass (128 total). loc: src/frontend/Jobs.zig 275 -> 342.
   ```

### Step 4: `Options.language`, and the divider runs

1. `cp $SPEC/E5/step4/src/tests/lang_deck.zig src/tests/`.
2. RED: `$Q check tests-espice`: `src/tests/lang_deck.zig:93:77: error: no field named 'language' in struct
   'espice.config.Options'` (and `:171:153`), `error: 2 compilation errors`.
3. `cp $SPEC/E5/step4/src/espice/config.zig $SPEC/E5/step4/src/espice/Problem.zig src/espice/`. `$Q check tests-espice`,
   `$Q check main`, `$Q check c_api`: `Q_EXIT=0` each.
4. `$Q fmt`, `$Q style` on the three files. Commit, then GREEN: `$Q utest tests-espice`: `run test 258 pass, 6 skip (264
   total)` (the 6 skips are the base's).
   Probes (run by the author once, both edits together in one `q utest tests-espice`, then restored; you do not rerun
   them): P2 Jobs.zig `t == B.deviceType(.inductor) or t == B.deviceType(.vcvs)` → `t == B.deviceType(.inductor)` and P5
   Problem.zig `if (options.live_params.len != 0 or options.vpi_apps.len != 0) return error.NotElaborated;` → `if
   (options.vpi_apps.len != 0) return error.NotElaborated;` printed `run test 256 pass, 6 skip, 2 fail (264 total); 15
   leaks`, failing "the docs twin divider and a deck of every source the elaborator reads run through it ..." (P2) and
   "the language path refuses what it does not read yet: a live parameter, a statement" (P5; the leaks are its run past
   the refusal). After restoring, the GREEN line above printed again.
5. `loc src/espice`: production 2514 → 2521.
6. Commit:

   ```text
   espice: Options.language runs a deck through the language path; the docs twin divider runs as its legacy twin

   Options.language (default false; no CLI flag, no C API field): Problem.init takes
   frontend.prepareLanguage instead of prepare, loadModels and build; live parameters and VPI
   applications are NotElaborated there. What espice runs is unchanged.
   Oracle: the legacy run (lang_deck.zig expectTwins: every query's names and points, values
   equal by ==), for the docs twin divider (docs/examples/divider.sp against
   tests/lang/examples/divider.esp) and a deck of every source the elaborator reads.
   Red: q check tests-espice, no field 'language'. Green: q utest tests-espice, 258 pass, 6
   skip (264 total).
   loc: src/espice 2514 -> 2521.
   ```

### Step 5: `prepdump --lang`, `golden.sh run --lang`

1. `cp $SPEC/E5/step5/tools/golden.sh tools/` (copying onto the file keeps its executable bit). `bash tools/golden.sh
   --self-test`: `ok`. Probe (measured by the author): with ` ${lang:+--lang} ` removed from `one()`, the self-test prints
   `self-test: --lang did not reach prepdump` and exits 1.
2. `cp $SPEC/E5/step5/tools/prepdump.zig tools/`; `cp $SPEC/E5/step5/TESTING.md .` (row "The same circuit read from another
   text": the `--lang` route and the two new test files). `$Q check tools-prepdump`: `Q_EXIT=0`.
3. `$Q fmt tools/prepdump.zig`, `$Q style tools/prepdump.zig`. `loc tools/prepdump.zig`: 257 → 262.
4. Commit:

   ```text
   tools: prepdump --lang and golden.sh run --lang dump a deck in the language through the new path

   prepdump --lang: frontEnd calls frontend.prepareLanguage, so the bound, plan and report
   dumps of a language twin compare with its legacy twin's by tools/golden.sh pairs (the plan's
   E5 oracle). golden.sh run --lang passes it on; its self-test proves the flag reaches
   prepdump. TESTING.md names the route and the new tests.
   Green: bash tools/golden.sh --self-test, ok; q check tools-prepdump. loc: 257 -> 262.
   ```

## 7. What E5 must NOT do

- A source's `ac=`, `acphase=`, `wave=` and its `.tran` defaults, `port=`, `distof*`, `hblin_*`, `Design.tapes`: **E6**.
  `.model`, `Batch.model`, `.hdl`, text and list writes, `noise_gaps`, SOA limits: **E7**. Shunts, the topology check
  (`Plan.admission.topology`, `needs_tran_op`): **E8**. Every other analysis, `.ic`, `.nodeset`, `uic`, `.sample`: **E9**.
  `.probe`, `.save`, `.meas`, opvars: **E10**. Live values, `temper`, sweeps: **E11**. `.alter`, `.load`, `.error`: **E13**.
- Change a default of `espice`, add a CLI flag or a C API field, add a `core.diag` code or a contract column, delete an
  old-path file, or touch `src/device` (P4's).

## 8. P4 facts relied on (each at 7ea2c50, `handoff/spec/P4/`; recheck after P4 lands)

| # | Fact | Where |
|---|---|---|
| 1 | `build(gpa, scratch, lib, design, names, tol, node_rows, refusal) Error!Circuit`; `Error = error{ Refused, TooManyNodes } \|\| Circuit.FreezeError` | step3/src/device/build.zig:56, :79-88 |
| 2 | `device.build`, `device.Refusal` re-exported | step3/src/device/root.zig:39, :41 |
| 3 | `Refusal { code, batch (design batch), instance, write }`, `no_row`, `no_write` | build.zig:38, :41, :47-52; P4-build.md 2.2 |
| 4 | `node_rows[0]` = ground; every row mapped through the BBD permutation; `no_row` for a node no pin meets, and everywhere on error | build.zig:103-115 |
| 5 | at most one batch per device type (asserted) | build.zig:94 |
| 6 | batches staged in the letter order `vlifhwkabcdegjmnopqrstuxyz`, stably | build.zig:61-63, :96-99 |
| 7 | one proto (future batch) per device type, in first-use order, so the circuit's batches are in stage order | step1/src/device/Builder.zig:49; src/device/Circuit.zig:272-281 |
| 8 | a batch's instances are staged in design order; `countCard(device, "")`: cards are unnamed (E5 names them) | build.zig:129-140, :162 |
| 9 | no models, texts, lists, tapes (asserted); `pins_per == pins_shown == num_ports` | build.zig:90-91, :127 |
| 10 | a node's row is labelled with its design name where a pin first meets it | build.zig:169-178 |
| 11 | host fields from `tol` and `design.tnom_c` | build.zig:92 |
| 12 | `params.ParamId = core.design.ParamId` (E3/E4 compile against the real `Descriptor`) | step2/src/device/catalog/params.zig:38 |
| 13 | `expectSameCircuit` (private) compares every `dumpBound` field, then `expectSameRows` | step3/src/frontend/tests/build_agree.zig:95-148 |
| 14 | the frontend test root imports `tests/build_agree.zig` | step3/src/frontend/Jobs.zig:444 |
| 15 | "For E5": the refusal map, `original_ids`, branch rows from scatter rows `[k * n_u + u]` | P4-build.md:341-347 |
| 16 | a ground pin's scatter row is the trash row `n` | P4-build.md section 12; src/device/layout.zig:78 |

## 9. Integration, not for the implementer

- The plan's hash oracle (not run by the author: `handoff/bin/q` builds no executable). From the build root, after `zig
  build prepdump -Doptimize=Debug -Dgpu=false -Dcuda-arch=none -Dhip-arch=none`:
  `printf '%s\n' docs/examples/divider.sp > L; printf '%s\n' tests/lang/examples/divider.esp > N;
  tools/golden.sh run zig-out/bin/prepdump L b0 p0 r0 w0; tools/golden.sh run --lang zig-out/bin/prepdump N b1 p1 r1 w1;
  for d in b p r; do tools/golden.sh pairs ${d}0 ${d}1; done` must print `IDENTICAL` three times. Add `rc_lowpass`,
  `opamp_subckt` after E6 and E9.
- `tools/doc_decks.sh` cannot select the new path (`espice` has no flag, by design); `lang_deck.zig` is the run oracle.
- **Facts a run settled** (the author's phase 2, all as designed): every device the three `elab_agree` decks use passes
  P4's `pins_shown == num_ports`, and the vsource, inductor and vcvs have one unknown past their ports, their branch (the
  `ports + 1` assertion and the probe rows held); the binder gives the same Model rows, scalar fields and given bits as
  the legacy pass for I (`dc`, `mfactor`), L (`l`), G (`gain`), which no P4 test covered; `r=1e308*10` reaches the binder
  as +inf and is `not_a_number` at R1; `q check main` shows no cost (3.7 s against 4.8 s).
- **For E7**: the KNOWN GAP rows to delete when models are read are now three: E3's two (`template_test.zig`) and
  `root_test.zig`'s `include_lib` row `unknown_master`.
- **Blind spots.** No differential covers `.option` values (`deck_tol`, `temp`, `method`, `tnom` into the host fields):
  the docs twins have none; E9's twins should carry `.option reltol=1e-4 temp=50`. `elab_agree` does not compare
  `Prepared.wcd`, `Deck.op_guess`, `warm_op`, `temper`. `golden.sh pairs` (integration, above) would add an executed
  `prepdump --lang`, the `flat_name` cross-check and `wcd`. `expectName` would accept a dropped one-letter prefix
  (`v(a.b)` against `v(b)`); no deck has such a name.

## 10. Decisions taken here

1. **+277 lines against 200.** What could leave: the `unread` gate (−25; a deck would then lose what an unread statement
   says, silently); the full adapter (−25 of `deckOf` by writing only the fields E5 fills; then each later section edits
   `publish`); `logRows`' rendering (−10; Problem would print only `ParseError`).
2. **The reader's rows and the elaboration live in the session arena**, so the deck shares their slices with no copy (the
   contract: "every slice lives in the arena the elaborator filled"). The price: a deck's rows stay for the session, where
   the legacy netlist dies with the parse arena. A shrink pass can copy the few names out instead.
3. **Names to rows on plain rows (`Bound`)**, not on the `Circuit`, so they are tested light with hand rows and probed;
   the glue that reads the circuit, with the row logging, is 67 lines in `Jobs.zig`.
4. **`.op` and a source's `dc` and `pulse_td` taken from E9 and E6**, the least that runs `divider`; E6 and E9 own the rest
   and replace nothing of it.
5. **Unread statements fail, `NotElaborated`**, a Zig error, not a `core.diag` code: codes are never reused and this one
   would die at the swap.
6. **`Options.language`**, a field the CLI and the C API never set, over a hidden flag or environment variable.
7. **The probe roles by device** (`vsource`; `inductor`, `vcvs`; `isource`), the old pass's V, L, E and I tables.
8. **`card_models` is `CardNames.init(&.{})`**, the old path's value for a deck with no model (its dump differs from
   `.empty`).
9. **`diags` is an out-parameter of `prepareLanguage`**, so a test sees the rows a caller only sees logged.
10. **The twins are copied into the heavy tests byte for byte**, not read from disk: the frontend test root declares no
    file inputs (AGENTS.md: a file read at run time is declared), and `build.zig` is not E5's.

## 11. Owner questions

None raised. A fact for the release notes at the swap: a device inside a subcircuit is published by its path, `i(x1.e1)`,
where ngspice and the legacy reader write `i(e.x1.e1)` (language.md "Names"; `flat_name.zig`).

## 12. Respellings in phase 2 (for the record)

The staged text compiled but for one std API: `@typeInfo(T).@"struct"` has `field_names` and `field_types`, not
`fields`, on this toolchain. `root.zig` `reads` (`inline for (info.field_names, info.field_types) |name, F|`, +1 line)
and `elab_agree.zig` `expectSame` were respelled so; every expected value passed as derived, first run.

## 13. Stop rules

A mismatch with this spec (a total, a RED message, a probe that does not fail, a `loc` count), a test that fails, a compile
error, anything unclear: stop, report the file, the line, the command and its output, and wait. Never edit a test or an
assertion to pass, never skip a test, never run a heavy root more than once per step (the author's one probe run per heavy root aside), never start section 7's work.

Final report (at most 15 lines): one line per step (commit hash, subject, tests N of N); `loc src/frontend/elab
src/frontend/Jobs.zig src/espice tools/prepdump.zig`; every question asked and its answer; anything not done.
