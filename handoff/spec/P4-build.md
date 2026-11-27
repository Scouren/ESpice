# Spec P4: `device.build(Design) -> Circuit`

Read `RULES.md` in this directory first, then all of this file. Zig is 0.18.0-dev.349.

- Section: **P4** of `E-elaborator-plan.md` part 4 (line 225): `Circuit.zig`'s `Builder` moves to the device module,
  and the one binder binds a `core.Design` batch by batch (`D-catalog.md` 2.2 items 1, 2, 6). Base: `dev/netlist-language`
  at **aa13048** ("handoff: the spec of E4 (expand) ..."). P4 does not depend on E4's code: its tests write the design by hand.
- Worktree `.`, the branch your launch prompt names. Spec author: the session that hands you this file.
- `$SPEC` = this directory. `$SPEC/P4/step1` .. `step3` hold the byte-exact files of each step at their paths in the tree.
  Each staged file that replaces a file of the base (or of an earlier step) has a `.diff` beside its step, to read, not to
  apply: `step1/Circuit.diff`, `step1/root.diff`; `step2/params.diff`, `step2/test_params.diff`; `step3/abi.diff`,
  `step3/vtable.diff`, `step3/root.diff` (against step 1's `root.zig`), `step3/Jobs.diff`.
- Files owned. Created: `src/device/Builder.zig` (step 1), `src/device/build.zig`, `src/device/tests/build.zig`,
  `src/frontend/tests/build_agree.zig` (step 3). Replaced by a staged version: `src/frontend/Circuit.zig`,
  `src/device/root.zig` (step 1); `src/device/catalog/params.zig`, `src/device/catalog/test_params.zig` (step 2);
  `src/device/abi.zig`, `src/device/vtable.zig`, `src/device/root.zig`, `src/frontend/Jobs.zig` (step 3). Nothing else: not
  `src/core` (no contract change: `core.Design` is bound as it stands), not `build.zig`, not `src/frontend/elab`, not
  `src/frontend/Circuit/*` (the old card pass keeps compiling against the moved `Builder` through one alias).
- **Every number below was printed by a run** of the staged files on this toolchain (author's phase 2, base aa13048,
  2026-11-27, 4 cores, 15 GB). Nothing in this spec is "expected": it is what the commands printed.

## The first questions, answered

1. **What moves into `src/device`.** `Builder` (the old `frontend/Circuit.zig` struct, 242 code lines, unchanged but for
   one `pub` and one import) and a new `build` over it. `bsrc_tape.zig` does **not** move (correction 2).
2. **The signature (caller owns memory and flow).** `device.build(gpa, scratch, lib, &design, &names, tol, node_rows,
   &refusal) Error!Circuit`: `gpa` owns the circuit, `scratch` is freed before the return, the caller allocates
   `node_rows` and reads `refusal` on `error.Refused`. Section 4.
3. **The oracle, named before the code.** The legacy path's frozen circuit for the same circuit (differential), field by
   field as `tools/prepdump.zig` `dumpBound` prints it, on the docs examples `divider`, `rc_lowpass`, `opamp_subckt`; and the
   MNA stamps of a two-resistor divider by hand. Section 6. They run in `frontend-Jobs` and `device`, about 75 s each warm.
4. **The old path keeps working.** It ships until E15. The move leaves `frontend/Circuit.zig`'s `pub const Builder` as an
   alias of `device.Builder`; `q check` of `device`, `frontend-Circuit`, `frontend-Jobs`, `analysis`, `main` and the old
   roots' `q utest` totals unchanged prove it (step 1, step 3).
5. **SIMD.** Binding has no lane axis. Section 5.

## 0. Hard facts

1. Only the wrapper runs Zig, one command at a time, from the top of the worktree:

   ```sh
   Q=handoff/bin/q
   SPEC=handoff/spec
   $Q test file src/device/catalog/tests.zig   # light; green ends `All N tests passed.` then `Q_EXIT=0`
   $Q check <root>                             # type-check only; device, frontend-Jobs, analysis, main, frontend-Circuit
   $Q utest <root>                             # heavy: device, frontend-Jobs, analysis; ONCE per step where named
   $Q fmt <files> ; $Q style <files>           # clean prints only `Q_EXIT=0`
   python3 -I handoff/bin/loc <paths>          # the production and test line counts a step states
   ```

   `q utest` of a device-linking root writes a ~4.6 GB test binary into the shared cache: run it only where a step names
   it, once, after its commit. Check `free -g` shows at least 10 GB available before each `q check` or `q utest`. Never
   `q corpus`, `zig` or `nix`.
2. **The author compiled and ran every staged file** in a worktree at aa13048: the totals, the RED messages and the `loc`
   counts below are copied from that run. A compile error, or any other output than the one given, means your tree is not
   the base or a file was copied wrong. Stop and report it.
3. One commit per step, the subject and body given, then the attribution lines your session is told to end commits with.
4. Times warm (the device objects in the shared cache): `q check device` 49 s, `frontend-Jobs` 23 to 40 s, `analysis` 4 s,
   `main` 5 s; `q utest device` 80 s, `frontend-Jobs` 55 to 73 s, `analysis` 58 s. A cold cache: `q check device` took 6 min 42 s.

## 1. Plan corrections (the spec is built on these)

| # | The plan says | Fact | This spec |
|---|---|---|---|
| 1 | "`Circuit.zig`'s `Builder` ... moves to device" | `Builder` is imported by the old card pass (`frontend/Circuit/net_*.zig`, `Jobs/*.zig` through the `builder` module) and by analysis tests (`frame_tests.zig:14`, `tran/*_test.zig`, `sweep/mc.zig:218`, `dc/op.zig:190`); restricted_imports lets only `src/frontend/` import `builder` | the struct moves to `src/device/Builder.zig` (file-as-struct); `frontend/Circuit.zig` keeps `pub const Builder = device.Builder;`, so no importer changes |
| 2 | "`bsrc_tape.zig` moves to device" | its input is the legacy `netlist.expr.Op` and it calls `NetBuilder` for names (`bsrc_tape.zig:25-31, 265`); device may not import `netlist` (build.zig `restricted_imports`); no `Design.tapes` row exists before E6 | not moved: E6 writes `Design.tapes` and lowers `core.expr` to the bsource opcodes in device (D4 (6): "keeps its lowering, opcode table generated from `core.expr`'s enum"); the legacy file goes with the old path |
| 3 | D-catalog 2.2 item 6: "route `Library`'s three binders through `catalog/binder.zig`" | those binders (`bind.zig`, the vtable's `bind_model`/`bind_instance`) bind the OLD path's cards; changing them changes shipped numbers before the new path has an oracle | the new path binds only through `catalog/binder.zig` (`build`); the old binders stay until E15 (plan part 5). Item 6's measurements (`memoKey`, `proto_add_row`, the key table) stay with the old path |
| 4 | D-catalog 2.2 item 1: `bindModel` takes `Design.param[m.writes]` | E4 writes no model row (`Batch.model` all `.none`, E7) | `build` binds instances; `Design.models` is asserted empty; E7 adds `bindModel` and the `base` blob (about +15 lines) |
| 5 | D-catalog 2.2 item 2 (a), (b): text and list writes | E4 writes none (E4 correction 5) | asserted empty; E6 (lists: `pwl`, forms) and E7 (texts: data files) feed `Card.lists`, `Card.files` |
| 6 | (not said) | `Binder(Vt)` needs a `mark_given` entry (`binder.zig:144-149`); `abi.DeviceVtable` has none (D-catalog 2.2 item 3) | step 3 adds `DeviceVtable.mark_given`, `abi_version` 44 -> 45, filled in `vtable.zig` as `fakes.vtableOf` fills it. The other half of item 3 (a loaded module's parameter rows) stays open (E7) |
| 7 | "oracle: bound semantic hash" (E4, E5) | the semantic dump keeps row numbers (G-goldens A.4); the legacy pass numbers rows card by card in the letter-bucket order `vlifhwk...` (`net_builder.zig:383-391`), V cards first, a net's row where a pin first meets it, a card's internal unknowns right after its pins | `build` numbers rows the same way (D5: dump equality is required), so the circuits compare row for row; proven field by field on three decks (section 6) |
| 8 | (not said) | a non-PULSE source's `pulse_td` is parked at 1e30 by the legacy pass (`net_publish.zig:124-126`) | the oracle's designs write it; E6 must (section 9) |

## 2. The rules

### 2.1 Order and rows (the legacy pass's, so the dumps agree)

1. Batches are staged in the order of their device's legacy letter in `vlifhwkabcdegjmnopqrstuxyz` (the descriptor's
   `letter`, else its `level_letter`, else after `z`); ties keep the design's batch order. Within a batch, instance order.
2. A design node gets its row the first time a pin of a staged instance meets it, labelled with its name; ground is row 0.
   A node no pin connects has no row: `node_rows[i] = no_row`.
3. Per instance: its pins' rows; a pin `.none` (an optional pin left out, after every connected one) is ground, and the
   binder's `Card.pins` counts the connected ones (`port_connected__`); then the binder; then the vtable's `collapse`; then
   one new unlabelled row per internal unknown that does not collapse, in `U` order; then `proto_add`.
4. An instance whose owner is not 0 tags each of its pins' rows with its owner (`Builder.tagNodeInstance`), as
   `tagSubcircuitNodes` does; `compilePerm` orders the rows into blocks from those tags. `Design.node_owner` is not read.
5. After the freeze every `node_rows` entry is mapped through the block permutation.

### 2.2 Values and refusals

The binder (spec D 1.4 rule 6) binds instance k of a batch from `Design.param`, `Design.value` rows `first[k] ..
first[k + 1]`, with host fields `nom_temp_c = design.tnom_c` and `reltol abstol vntol gmin` from `tol`, then `derive`.
The first refusal stops `build`; everything is freed; `refusal` says:

| Binder `Fail.code` | `Refusal.code` (`core.diag`) | `Refusal.write` |
|---|---|---|
| `unknown_parameter`, `reserved_parameter` | `unknown_parameter` (5003) | `first[k] + Fail.index` |
| `non_finite` (NaN or infinity) | `not_a_number` (5005) | `first[k] + Fail.index` |
| `out_of_range` (does not fit the field) | `out_of_range` (6001) | `first[k] + Fail.index` |
| `too_many_pins`, `too_few_pins` | `port_count` (5002) | `no_write` |
| `prepare_refused` | `prepare_refused` (6002) | `first[k] + Fail.index` (no built-in has a `prepare` step today) |

No new code: 6001 and 6002 exist. A host value that is not finite is a caller bug (asserted), so a `non_finite` is always
a write's. `Refusal.batch` is the design's batch index, `instance` the instance in it.

## 3. Data shapes (`build.zig`; the staged file is the text)

Six questions. **What:** per design node its frozen row; per batch its stage rank; per batch two blobs (one Model, one
Instance) and two `n_u` columns reused by its instances. **How much:** `node_rows` = `design.node_names.len` (< 2^32 - 1);
batches at most one per built-in (`device < builtins.len` asserted); blobs `vt.model_size + vt.instance_size` per batch
(a delay line's Instance is about 2 MB). **Written:** once, by `build`; `Builder` owns rows and protos until the freeze.
**Read:** the binder reads the design's columns in place (no copy: step 2 makes `params.ParamId` the contract's type).
**Together:** an instance's pins, its write rows. **Lifetime:** scratch dies before the return; `node_rows` is the caller's.

| Capacity | Bound | At the bound |
|---|---|---|
| rows | 2^32 - 1 (`Builder.addNode`) | `error.TooManyNodes` |
| instances per device | 2^32 - 1 (`ProtoStore`) | `error.TooManyInstances` |
| batches | one per built-in device | the device index in range and no device twice, asserted (a second batch of one device would join the first's proto) |
| memory | `gpa`, `scratch` | `error.OutOfMemory`, all freed |

Loops: per batch (`design.batches.len`), per instance (`Batch.count()`), per pin (`pins_per`), per internal unknown
(`n_u - num_ports`); no recursion. One thread: 1 and N threads cannot differ.

## 4. Public surface (verbatim in the staged files, with every doc comment)

```zig
// device/Builder.zig (step 1): the old struct as a file; one change of visibility
pub fn computeBbd(self: *Builder) !?Bbd          // was private; frontend/Circuit.zig `test_access` names it
// frontend/Circuit.zig (step 1)
pub const Builder = device.Builder;
// device/catalog/params.zig (step 2)
pub const ParamId = core.design.ParamId;
// device/abi.zig (step 3), in `DeviceVtable`; `abi_version` 45
mark_given: ?*const fn (model: [*]u8, bit: u16) void = null,
// device/build.zig (step 3), re-exported by device/root.zig as `device.build`, `device.Refusal`
pub const no_row: u32 = std.math.maxInt(u32);
pub const no_write: u32 = std.math.maxInt(u32);
pub const Refusal = struct { code: core.diag.Code = .unknown_parameter, batch: u32 = 0, instance: u32 = 0, write: u32 = no_write };
pub const Error = error{ Refused, TooManyNodes } || Circuit.FreezeError;
pub fn build(gpa: Allocator, scratch: Allocator, lib: *const Library, design: *const core.Design, names: *const core.InternPool, tol: core.numerics.Tolerances, node_rows: []u32, refusal: *Refusal) Error!Circuit
```

| Function | Rule | Assertions | Loop bound |
|---|---|---|---|
| `build` | sort batches (2.1.1), `Builder.init`, `stage` each, `compilePerm`, map `node_rows` | `node_rows` parallel to `node_names`, ≥ 1; no models, texts, lists, tapes; finite host values; no device in two batches; ground stays row 0. On any error every `node_rows` entry is `no_row` (an `errdefer`) | batches²; nodes |
| `stage` | 2.1.3, 2.1.4, 2.2 | a built-in; `pins_per == pins_shown == num_ports`; no `systf_calls`; `n_u ≥ num_ports`; pins after the first `.none` are `.none` | instances × (pins + internals) |
| `rowOf` | 2.1.2 | not `.none`, in range; a new row is not ground | none |
| `refusalOf` | 2.2's table | a code; the write row fits u32 | none |
| `bucketFirst`, `bucket` | 2.1.1 | indices in range, distinct; a built-in | the 26 letters |

`Builder.zig` is the old text: fields, `init`, `deinit`, `tagNodeInstance`, `computeBbd`, `addNode`, `reserveNodes`,
`addDevice`, `addDeviceRow`, `countCard`, `protoOf`, `compile`, `compilePerm`, then `// ---- private ----` and
`deinitStorage` (the house order), dedented one level; `device.modelName` became `catalog.modelName`.

## 5. SIMD

No lane axis. Binding is per instance through the device's own object: the vtable's `init_model`, `init_instance`,
`derive`, `collapse` and `proto_add` are calls into a type-erased blob whose layout differs per device, and an instance
has a handful of writes. It runs once per circuit; the lane kernels are the batches' stamps, which the device module
already vectorizes. Nothing here is a hot loop.

## 6. Tests and their oracles

`src/device/tests/build.zig` (6 tests; the `device` root's total 39 -> 45):

| Test (full name) | Oracle |
|---|---|
| "a divider binds to the MNA stamps derived by hand, its rows numbered as the legacy pass numbers them" | MNA by hand: V1 numbers `in` 1 and its branch 2, R1 numbers `out` 3; pattern {0} {1 2 3} {1 2} {1 3}, so `col_ptr 0 1 4 6 8`, `row_idx 0 1 2 3 1 2 1 3`, `diag_slots 0 1 5 7`; row 2 a current; batches vsource then resistor; rows, values |
| "a parameter the design writes is given to the model's derive" | models/resistor.va `aliasparam tc1r = tc1`: `tc1` = 2e-3 only when `tc1r`'s given bit is set |
| "a value that is no number, an ordinal no parameter has, a value the field cannot hold and a pin left out are refused where they stand" | spec D 1.4 rules 6.1 and 7 with D 2.2 item 2 (c)'s codes; write rows by hand; after each refusal every `node_rows` entry is `no_row` (`build`'s doc) |
| "a node no pin connects has no row; two subcircuit instances order the rows into blocks" | `computeBbd` by hand: permutation 0 3 1 2, blocks at 1 and 2, coupling row 3 |
| "the host fields a model reads through $simparam are the caller's tolerances" | rule 6.4 by hand: a diode (its Model declares `reltol__`, `gmin__`) built with `reltol 2e-3, abstol 3e-12, vntol 4e-6, gmin 5e-12` holds 2e-3 and 5e-12 |
| "an allocation failure while a design builds is OutOfMemory, with nothing leaked" | `std.testing.checkAllAllocationFailures` (`core.testing.fixed_growth`) |

`src/frontend/tests/build_agree.zig` (3 tests; `frontend-Jobs` 121 -> 124). Each builds a legacy deck through
`prepare` and `build` (the shipped front end) and the hand-written `core.Design` of its language twin through
`device.build`, then compares every field `dumpBound` prints: `n nnz has_charge has_state_q linear needs_tran_op vpi`,
`current_row`, every node name, `col_ptr row_idx diag_slots ac_dyn_slots param_starts`, `bbd` (when present, its
`coupling_start`, `coupling_size` and `blocks`), `batch_types`, and per batch `count n_u has_charge has_const_jacobian
digital`, the scatter rows, every parameter field's bits; and that each design node's row carries its name. Beyond the
golden (whose layout, batch_params.zig `paramField`, skips non-f64 parameters, every `__` field and every Instance field
but `mfactor`), per instance (`expectSameRows`): its Model row (`model_of`, so the sharing), the bytes of every scalar
field of the catalog's table (`table.params`: `waveform`, `noisy`, `nom_temp__`, `temperature__`, `source_scale__`, the
Instance's own fields), and its Model's `$param_given` bits (`given__`, compared with its `eql`).

**NO-ORACLE** (compared by neither test): a Model's or Instance's non-scalar fields other than `given__` (VerA's `su`
setup cache, an Instance's `systf` pointer and state arrays); `port_connected__`, `reltol__`, `abstol__`, `vntol__` and
`gmin__` against the legacy path, because no device of the three decks declares them (resistor and capacitor declare
`nom_temp__ temperature__ given__`, vsource `source_scale__ temperature__`, vcvs `temperature__`): `reltol__` and
`gmin__` have the hand oracle of device test 5, `abstol__`, `vntol__` and `port_connected__` none. None of the three decks
has two subcircuit instances, so `bbd` is null on both sides there: subcircuit tagging and the block partition are
covered only by device test 4, by hand.

| Test | Deck | What it covers |
|---|---|---|
| "the docs example divider binds as the legacy path binds it" | docs/examples/divider.sp | V first, a branch row between nets |
| "the docs example rc_lowpass binds as the legacy path binds it" | rc_lowpass.sp | a PULSE source's writes, a capacitor staged before the resistor (bucket `c` before `r`) |
| "the docs example opamp_subckt binds as the legacy path binds it" | opamp_subckt.sp, R1 written `15.9k` | locals `x1.int x1.p1 x1.drv` and their names, two vcvs branch rows, five resistors in walk order (one subcircuit instance: no blocks) |

Numbers are written as the legacy reader reads them (`sp(mantissa, power)`, `Parse/spice_number.zig:143`), so the two
readers' number parsers are not under test; opamp_subckt's computed R1 is a plain number because evaluation is E4's.

`src/device/catalog/test_params.zig` (+1 test; `src/device/catalog/tests.zig` 67 -> 68): "a Design write is a binder
write: the ordinal is the contract's type" (spec A2, D 2.2 item 1).

**Probes** (run by the author once each, then restored; the implementer does not rerun them). Each text occurs once.

| # | Edit | Run | Printed |
|---|---|---|---|
| P1 | build.zig `"vlifhwkabcdegjmnopqrstuxyz"` -> `"lifhwkabcdegjmnopqrstuxyzv"` | with P2-P5, `q utest device`; alone, `q utest frontend-Jobs` | see below |
| P2 | build.zig `row.* = p[row.*];` -> `row.* = p[0] + row.*;` | with P1, P3-P5 | |
| P3 | build.zig `.write = if (pins) no_write else first + fail.index,` -> `.write = if (pins) no_write else fail.index,` | with P1, P2, P4, P5 | |
| P4 | vtable.zig `.mark_given = if (@hasDecl(D.Model, "given_params")) markGivenFn else null,` -> `.mark_given = null,` | with P1-P3, P5 | |
| P5 | build.zig `.reltol = tol.reltol, .abstol = tol.abstol` -> `.reltol = tol.abstol, .abstol = tol.reltol` | with P1-P4 | |

P1+P2+P3+P4+P5, `q utest device`: `run test 40 pass, 5 fail (45 total)`, failing "a divider binds to the MNA stamps
derived by hand, ...", "a parameter the design writes is given to the model's derive", "a value that is no number, ...
are refused where they stand", "a node no pin connects has no row; two subcircuit instances order the rows into
blocks", "the host fields a model reads through $simparam are the caller's tolerances". P1 alone, `q utest
frontend-Jobs`: `run test 121 pass, 3 fail (124 total)`, failing the three "the docs example ... binds as the legacy path
binds it". P5 cannot fail `build_agree`: no device of its decks has `reltol__` or `abstol__` (NO-ORACLE above), so device
test 5 is its oracle.

## 7. Steps

### Step 0: gates (no edit)

`git status --short` prints nothing; `git log --oneline -1` shows `aa13048 handoff: the spec of E4 (expand) ...`.
`$Q test file src/device/catalog/tests.zig`: `All 67 tests passed.` `loc src/device`: production 6798, test 5776;
`loc src/frontend`: production 25501, test 14639. Heavy baselines (printed at the base): `q utest device` `run test 39 pass
(39 total)`; `q utest frontend-Jobs` `run test 121 pass (121 total)`; `q utest analysis` `run test 404 pass, 5 skip (409
total)`; `q utest frontend-Circuit` `run test 3 pass (3 total)`. You do not rerun them; any other light result: stop.

### Step 1: `Builder` moves to the device module

1. `cp $SPEC/P4/step1/src/device/Builder.zig $SPEC/P4/step1/src/device/root.zig src/device/` and
   `cp $SPEC/P4/step1/src/frontend/Circuit.zig src/frontend/`. (A move: no RED. The proof is that every importer still
   compiles and the old roots' totals do not change.)
2. `$Q check device`, `$Q check frontend-Circuit`, `$Q check frontend-Jobs`, `$Q check analysis`: each `Q_EXIT=0`.
   (`check-frontend-Circuit` alone proves little: Zig analyses only what its tests reach; `frontend-Jobs` and `analysis`
   reach the alias. The author broke it on purpose, `device.BuilderX`, and both printed
   `src/frontend/Circuit.zig:68:27: error: root source file struct 'root' has no member named 'BuilderX'`.)
3. `$Q fmt` and `$Q style` on `src/device/Builder.zig src/device/root.zig src/frontend/Circuit.zig`: `Q_EXIT=0` each.
4. Commit (`git add src/device/Builder.zig src/device/root.zig src/frontend/Circuit.zig`), then `$Q utest frontend-Jobs`:
   `run test 121 pass (121 total)`, and `$Q utest analysis`: `run test 404 pass, 5 skip (409 total)` (both as at the base).
5. `loc`: `src/device` 6798 -> 7041 (`Builder.zig` 242, `root.zig` 14 -> 15); `src/frontend/Circuit.zig` 322 -> 91;
   `src/frontend` 25501 -> 25270. Net +12 (the new header and the alias).

```text
device: the Builder moves here from frontend/Circuit.zig, which keeps it as an alias

device.Builder (Builder.zig): the old struct's text as a file, dedented, in the house order
(pub fns, then deinitStorage); computeBbd is pub, because frontend/Circuit.zig's test_access
names it, and modelName comes from catalog.zig. frontend/Circuit.zig: pub const Builder =
device.Builder, so the card pass, Jobs and the analysis tests compile unchanged. The plan's
P4 (E-elaborator-plan.md part 4) and D-catalog 2.2: device.build writes into it next.
Proof: q check device, frontend-Circuit, frontend-Jobs, analysis; q utest frontend-Jobs
121 pass (121 total), q utest analysis 404 pass, 5 skip (409 total), as at aa13048.
loc: src/device 6798 -> 7041, src/frontend 25501 -> 25270.
```

### Step 2: the catalog's parameter ordinal is the contract's type

1. `cp $SPEC/P4/step2/src/device/catalog/test_params.zig src/device/catalog/`.
2. RED: `$Q test file src/device/catalog/tests.zig` does not compile:
   `src/device/catalog/test_params.zig:219:58: error: expected type '[]const params.ParamId', found '*const [2]design.ParamId'`.
3. `cp $SPEC/P4/step2/src/device/catalog/params.zig src/device/catalog/`. GREEN: `All 68 tests passed.` Then
   `$Q check device` and `$Q check device-catalog-tests`: `Q_EXIT=0` each.
4. `$Q fmt`, `$Q style` on `src/device/catalog/params.zig src/device/catalog/test_params.zig`. `loc`:
   `src/device/catalog/params.zig` 372 -> 370; `src/device` 7041 -> 7039, test 5776 -> 5783.

```text
device catalog: a parameter ordinal is core.design.ParamId, so a Design write is a binder write

params.ParamId = core.design.ParamId (spec A2; D-catalog 2.2 item 1): the same enum(u16) with
none at 65535, now one type, so Design.param rows reach binder.Card with no conversion.
Oracle: the contract's own declaration; the new test builds a Card from Design-typed rows.
Red: test_params.zig did not compile (expected '[]const params.ParamId', found
'*const [2]design.ParamId'). Green: $Q test file src/device/catalog/tests.zig, All 68 tests
passed; q check device. loc: params.zig 372 -> 370.
```

### Step 3: `device.build`

1. `cp $SPEC/P4/step3/src/device/tests/build.zig src/device/tests/`; `cp $SPEC/P4/step3/src/device/root.zig src/device/`;
   `cp $SPEC/P4/step3/src/frontend/tests/build_agree.zig src/frontend/tests/`; `cp $SPEC/P4/step3/src/frontend/Jobs.zig
   src/frontend/`.
2. RED 1: `$Q check device` and `$Q check frontend-Jobs` each print
   `src/device/build.zig:1:1: error: unable to load "build.zig": FileNotFound` (`note: file imported here` at
   `src/device/root.zig:21:30`).
3. `cp $SPEC/P4/step3/src/device/build.zig src/device/`. RED 2 (the vtable has no given bit to set): both checks print
   `src/device/catalog/binder.zig:148:40: error: binder: the vtable type has no entry 'mark_given'`.
4. `cp $SPEC/P4/step3/src/device/abi.zig $SPEC/P4/step3/src/device/vtable.zig src/device/`. `$Q check device`,
   `$Q check frontend-Jobs`, `$Q check analysis`, `$Q check main`, `$Q check frontend-Circuit`: `Q_EXIT=0` each (the ABI
   change recompiles every device object once). `$Q test file src/device/catalog/tests.zig`: `All 68 tests passed.`
5. `$Q fmt` and `$Q style` on `src/device/build.zig src/device/tests/build.zig src/device/abi.zig src/device/vtable.zig
   src/device/root.zig src/frontend/tests/build_agree.zig src/frontend/Jobs.zig`: `Q_EXIT=0` each. (`abi.zig` failed
   `q style` at the base: `sim_none` missing from its Contents; the staged file adds it to the `Batch` line.)
6. Commit (`git add` the seven files), then GREEN: `$Q utest device`: `run test 45 pass (45 total)`; `$Q utest
   frontend-Jobs`: `run test 124 pass (124 total)`.
7. `loc`: `src/device` 7039 -> 7193 (`build.zig` 144, `abi.zig` 414 -> 415, `vtable.zig` 131 -> 137, `root.zig` 15 -> 18),
   test 5783 -> 5969 (`tests/build.zig` 185); `src/frontend` production 25270, test 14639 -> 14856 (`build_agree.zig` 216).

```text
device: build binds a core.Design through the catalog's one binder and freezes the circuit

device.build: batches staged in the legacy pass's letter-bucket order, a node's row where a
pin first meets it, an instance's internal unknowns after its pins, subcircuit tags on the
rows its devices touch (net_builder.zig build, tagSubcircuitNodes), so the frozen circuit
equals the legacy path's row for row (D5). Each instance is bound by catalog/binder.zig from
its Design.param and Design.value rows, host fields from tol and tnom_c, then derive; the first
refusal stops it with core.diag's code, the batch, the instance and the write row
(D-catalog 2.2 items 1, 2 (c), 6); node_rows all no_row on any error; one batch per
device, asserted. DeviceVtable.mark_given (abi_version 45), filled in
vtable.zig: the binder sets a $param_given bit by number (D-catalog 2.2 item 3).
Oracles: the legacy path, every field of the bound golden, on the docs examples divider,
rc_lowpass and opamp_subckt, and per instance its Model row, every scalar table field and
its given bits (frontend/tests/build_agree.zig); a divider's MNA stamps, the BBD partition,
the refusal table and the host tolerances by hand, resistor.va's tc1r rule, a failing
allocator (device/tests/build.zig). Probes P1-P5: device 40 pass, 5 fail; P1 alone:
frontend-Jobs 121 pass, 3 fail. Red: build.zig missing; then binder.zig:148 "the vtable type has no
entry 'mark_given'". Green: q utest device 45 pass (45 total), q utest frontend-Jobs 124 pass
(124 total). loc: src/device 7039 -> 7193.
```

## 8. What P4 must NOT do (it belongs to the section named)

- Call `device.build` from `elaborate`, `Problem.zig` or `prepdump`; build a `frontend.Prepared`; name instances in
  `Builder.cards`; map a `Refusal` to a `core.Diag` with a statement offset: **E5**.
- Tapes (`Design.tapes`, the bsource lowering), list writes (`pwl`, `laplace pole table delay`), a source's wave defaults
  (`pulse_td` parked at 1e30, TSTEP/TSTOP fills): **E6**.
- `Design.models` (`bindModel`, the base blob, polarity), text writes (data files), runtime-loaded modules' descriptors,
  a letter bucket that holds two devices: **E7**.
- Shunts, the topology check, `needs_tran_op`: **E8**. Hidden pins (`cccs`, `ccvs` sense pairs) and `mutual`: risk 3.
- Change `bind.zig`, the vtable's `bind_model`/`bind_instance`, `NetBuilder` or any `frontend/Circuit/net_*.zig` file;
  delete anything (plan part 5: `Circuit/` goes after E4-E8).

## 9. Integration, not for the implementer

- **For E5.** Call `device.build(gpa, scratch, &lib, &expanded.design, &deck.names, plan_tol, node_rows, &refusal)` after
  `expand`, with `node_rows` sized `design.node_names.len`. `Refusal` -> `core.Diag`: `code` as given; `at` the statement
  of instance `refusal.instance` of batch `refusal.batch` (E5 needs that map: E4's `made`/walk knows it, the design does
  not); `arg` the key of `design.param[refusal.write]` when it is not `no_write`. A card table (`CardRef`) is instance k of
  the design batch of device t (one proto per device, add order); a batch whose `Hooks.original_ids` is not empty
  reordered its instances at the freeze, and E5 maps through it. Branch rows (`i(v1)`): the batch's scatter rows `[k * n_u + u]`. Then the bound
  semantic hash of `divider`, `rc_lowpass`, `opamp_subckt` through `tools/golden.sh pairs`.
- **For E6.** A source that is no PULSE gets `pulse_td = 1e30` (legacy `net_publish.zig:124-126`), a PULSE its `-1`
  times filled from `.tran` (`:129-132`); `Design.tapes` needs a lowering into the bsource opcodes in device (the legacy
  `bsrc_tape.zig` reads `netlist.expr`); lists feed `binder.Card.lists`.
- **For E7.** `Design.models`: `Bind.bindModel` per model row into a blob, passed as `base` to its instances. A legacy
  letter bucket with two devices (`m q d j z`) interleaves them in card order; the design keeps no order across batches, so
  `build` stages them batch by batch: E7 adds the column the dumps need, or accepts the reorder (owner, D5).
- **Facts only a run settles:** (1) the compile cost `catalog.builtins` adds to `main` once E5 references `build` (about
  24,000 parameter rows at comptime; D-catalog 2.2 item 5; `q check main` before and after); (2) the `.hdl` loader with
  `abi_version` 45 (corpus `hdl/*`, 35 decks); (3) the corpus and the goldens over the new path (E15).

## 10. Decisions taken here

1. `bsrc_tape.zig` stays (correction 2). 2. The old path's binders stay (correction 3). 3. Rows numbered as the legacy
pass numbers them (correction 7), at a cost of 13 code lines (`bucket_order`, `bucketFirst`, `bucket`). 4. Models, texts, lists, tapes
asserted absent, not half supported. 5. The first refusal stops `build`; a `Refusal` carries the write row, not a span.
6. `mark_given` with a default of null, so no other vtable literal changes. 7. `computeBbd` public. 8. `abi.zig`'s
Contents gains `sim_none` (a base style failure in a file the step edits). 9. `node_rows` is the caller's; `no_row` for a
node no pin meets. 10. A `.none` pin is ground (legacy `deviceNodes`). 11. `Design.node_owner` is not read: the blocks
come from the devices' owners, as in the legacy pass. 12. `Builder.cards` gets no names from `build` (E5 names).

## 11. Owner questions

None raised. The one choice that touches D5 (two devices in one legacy letter bucket) is E7's, recorded in section 9.

For the owner (facts, no decision asked): `abi_version` 44 -> 45 makes the loader refuse an `.hdl` `.so` built before
(loader.zig:702-703, `WrongAbiVersion`), so each `.hdl` model rebuilds once; the C API's `espice_abi_version` is
`records.abi_version` (c_api.zig:55, 81-82), a different number, unaffected; CHANGELOGS.md:165 (unreleased 0.20.0) already
says "Cached `.hdl` builds rebuild once (new device ABI)". `Builder.staging` is `std.testing.allocator` in tests
(Builder.zig, moved unchanged), so device test 6's failing allocator does not reach the Builder's own lists; making it
reach them needs an allocator field threaded through `init`, more than three lines: not done here.

## 12. Respellings in phase 2 (for the record)

`[_]T{.none} ** 8` does not parse on this toolchain (`@splat(.none)`); `Builtins.param` called at run time needs
`comptime`; the test files' private types go above `// ---- private ----`; `root.zig`'s two re-exports go after its
imports; `abi.zig`'s Contents. The first `q utest device` printed `run test 42 pass, 2 fail (44 total)`: the author
expected a ground pin's scatter row to read 0, and layout.zig `buildTapes` documents that ground goes to row `n`
(layout.zig:78, "Ground rows go to row `pv.n`", done at :95; since 1d22ee7, 2026-10-31). The two expectations were
corrected to `c.n` from that documented rule, and the second run printed `44 pass (44 total)`. After review: the
assertion of one batch per device and the `errdefer` on `node_rows` in `build.zig` (142 -> 144), device test 5 and the
`node_rows` line in test 3, and `expectSameRows` plus the block comparison in `build_agree.zig` (183 -> 216); then
`q utest device` 45 pass (45 total) and `q utest frontend-Jobs` 124 pass (124 total), first run each. Every other number of the first run (pattern, rows, values, refusals, blocks, the
failing allocator) passed unchanged.

## 13. Stop rules

A mismatch with this spec (a total, a RED message, a `loc` count), a test that fails, a compile error, anything unclear:
stop, report the file, the line, the command and its output, and wait. Never edit a test or an assertion to pass, never
skip a test, never run a heavy root twice for one step, never start section 8's work.

Final report (at most 15 lines): one line per step (commit hash, subject, tests N of N); `loc src/device src/frontend`;
every question asked and its answer; anything not done.
