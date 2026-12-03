# Spec E7: models and bins (E7a); modules handed to E7b

Read `RULES.md` in this directory first, then all of this file. Zig is 0.18.0-dev.349.

**Status: PHASE 1, design.** No Zig was run and nothing is staged. The public surface in section 4 is verbatim.
Phase 2 (the implementer) writes the bodies, stages each step's files under `$SPEC/E7a/stepN`, and fills every
**[measure]** in section 14. A count marked *projected* is an estimate. Phase 2 replaces it with `handoff/bin/loc`.

- **Section.** E7 of `E-elaborator-plan.md` part 4 (line 263, "E7 models, bins, modules (180)"), and TODO.md Part A §2
  item 4. That plan line is too small for its scope (section 1, correction 1). This spec splits E7 in two:
  - **E7a (this spec): models and bins.** Every `.model` becomes a `core.Design` model row, and every modelled
    instance names its row in `Batch.model`. `device.build` binds the rows.
  - **E7b (the next spec, named here): runtime modules and text values.** `.hdl` and `.verilog` modules, string and
    list values on a model (`TextWrite`, `ListWrite`), a current switch's `probe=`, the extra thermal pins, and a
    switch's `initial=`.
- **Base.** `dev/netlist-language` once **E6c and E6b-2 have both landed**. E6c's staged files under
  `handoff/spec/E6c/step2` are this spec's reading of the base (hashes in section 12). E6b-2 changes `template.zig`,
  `expand.zig`, `numbers.zig`, `root.zig`, `testing.zig` and `device/build.zig` as its spec says
  (`/home/user/ESpice-e6b2/handoff/spec/E6b2-tapes.md`, section 7). Step 0 rechecks every line cited here against
  the landed tree.
- **Worktree.** The implementer's own, named by the lead. Spec author: the agent that wrote this file
  (`E7` author). The implementer messages it.
- **Files owned (E7a).**
  - Step 1:
    - create `src/frontend/elab/settings.zig`;
    - replace `src/frontend/elab/template.zig`.
    - This step is a pure move.
  - Step 2:
    - replace `src/device/select.zig` (the `pins_required` column), `src/device/build.zig`,
      `src/device/tests/build.zig` and `src/frontend/tests/build_agree.zig`.
  - Step 3:
    - create `src/frontend/elab/models.zig`, `src/frontend/elab/variants.zig` and
      `src/frontend/elab/models_test.zig`;
    - replace `src/frontend/elab/{template,expand,numbers,declare,root,publish,testing,template_test,root_test}.zig`,
      `src/frontend/elab_tests.zig` and `src/frontend/Jobs.zig` (`prepareLanguage`'s refusal report).
  - Step 4:
    - replace `src/frontend/tests/elab_agree.zig` and `src/tests/lang_deck.zig`;
    - edit `docs/using/language.md` "Models" and "Options", `docs/using/diagnostics.md` and `CHANGELOGS.md`.
  - Nothing else. Specifically: no `models/*.va` file, no legacy `Netlist/`, `Circuit/` or `lang/` file, no new
    diagnostic code, and no change to the build system's `build.zig`.
- **What `espice` runs by default does not change.** Only `Options.language`, the tests and `prepdump --lang` take the
  language path.

## The first questions, answered

1. **Scope.**
   - A `.model` statement, at the top level or in a `.subckt` body, is read: its family, its `type=`, and its number
     keys.
   - A modelled instance's master resolves to a model, or to a set of bins.
   - A body-local model's values are evaluated per subcircuit instance and deduplicated into variants.
   - A binned instance's bin is chosen by its `l` and `w` (with `.option scale` and `wnflag`).
   - `Batch.model` is filled, `device.build` binds the model rows, and `card_models` is published.
   - The multiplier is fixed:
     - an instance's `m` goes to the multiplier ordinal, never to a diode's grading `m` or an HFET's or MESA's
       knee `m`;
     - a modelled device takes the product of the enclosing `X ... m=`s.
   - Not in E7a: everything E7b holds (above).
2. **Data.** Two new elaborator tables, `Templates.models` and `Templates.cands`, and two `TInst` columns. One
   transient table in the expansion: a local model's values per frame. No new `core.Design` column:
   `Design.models` and `Batch.model` exist already (design.zig:59, 84).
3. **The oracles, named before the code.**
   - **By hand, from the guide** (docs/using/language.md 382-457 "Models", options `scale` and `wnflag`), and from
     the legacy rules the guide takes (reader_models.zig `modelRow`, card_table.zig `binBounds`, netlist_view.zig
     `binHolds`, net_devices.zig `cardM`): models_test.
   - **A reference implementation**: `binder.polarityWrite` for the elaborator's `type=` write, over every catalog row.
   - **The legacy path**, every bound field and every deck field (elab_agree), and every bound model byte
     (build_agree).
   - **Operating points by hand**: diode, diode with `m=2`, `include_lib`, `bjt_bias`, `cmos_inverter` at mid-swing
     (lang_deck). Each derivation is in section 6. Python evaluated the hand equations to more digits. Python did
     not run the model, and no value was fitted to output.
   - **A metamorphic relation**: an instance with `m=k` draws k times the current of `m=1` (lang_deck). This is
     model-free, and catches a multiplier written to the wrong ordinal on every family.
4. **SIMD.** No new lane axis. A model's keys go through `numbers.eval` over the frames of its template, the same
   lanes an instance's keys use (`W == 1` the oracle; section 5).
5. **Twins.**
   - `diode_iv`, `bjt_bias`, `cmos_inverter` and `include_lib` elaborate.
   - Their full-twin hashes (golden.sh pairs) need `.dc` (E9) and `.meas` (E10). E7a proves them by an OP each
     (lead question 1).
   - `hdl_divider` is E7b's.

## 0. Hard facts

1. Only the wrapper runs Zig, one command at a time, from the top of the worktree, in the foreground (tool timeout
   600000 ms). `Q=handoff/bin/q`.
   - Light commands: `$Q test core`, `$Q test file src/frontend/elab_tests.zig`, `$Q fmt`, `$Q style`.
   - Heavy commands: `$Q check device|frontend-Jobs|tests-espice` and `$Q utest device|frontend-Jobs|tests-espice`.
     - Run one only with `free -g` showing 10 GB and `df -h /home/user` showing 15 GB available.
     - Run each heavy root at most once per step, plus one combined probe run per heavy root.
   - Never run `q corpus`, `zig build test`, `zig` or `nix`.
2. Costs, E6c's measured ones (its section 0.2):

   | Root | `check` | `utest` |
   |---|---|---|
   | device | 43 s | 169 s |
   | frontend-Jobs | 38-85 s | 68-152 s |
   | tests-espice | 42 s | 278-289 s |

   E7a has four steps, with heavy roots in steps 2 to 4. Budget: about 25 minutes of heavy runs.
3. One commit per step: the subject and body given here, then the attribution lines your session is told to end
   commits with.
4. Base counts: E6c's measured totals (elab_tests 89, core 162, device 45, frontend-Jobs 135, tests-espice 262 pass
   and 6 skip), plus E6b-2's step 4 totals. Step 0 records the landed numbers. Every expected count in section 7 is
   written as "base + n".

## 1. Plan corrections

**1. The size of E7.**
- *The plan said:* "E7 models, bins, modules (180)".
- *Fact (projected):*
  - E7a alone is ≈ 590 production lines (table below).
  - Runtime modules need the vtable to export a module's parameter rows, so that a `.hdl` descriptor can resolve
    keys (D-catalog 2.2 item 3, plan risk 9; not done). That is an ABI change of its own.
  - String and list model values need the driver to read files before binding (`Card.model_files`).
- *So:* E7 splits.
  - E7a: this spec.
  - E7b: modules, `TextWrite`/`ListWrite` from the language, `probe=`, `tj`/`tc` pins, `initial=`. It depends on the
    vtable export.

**2. template.zig has no room.** E6b-2 leaves it at ≈ 499 of 500 code lines (E6b2-tapes.md section 7, "Totals").
Step 1 therefore moves the settings functions out first, as a pure move. This is how E6c moved the values into
`numbers.zig`.

**3. A multiplier bug ships today, with no crash.**
- The bug: `Compiler.key` resolves an instance's `m` as "the device's own `m`, else `mfactor`" (template.zig:417).
  `expand` computes the multiplier ordinal the same way (expand.zig:486).
- Who it hits: on diode, diode_t, hfet1, hfet2 and mesa, `m` is a grading or knee coefficient (select.zig
  `card_m = "m"`). Their instance `m=2` would set the grading to 2: a wrong number with no crash. No deck reaches
  this yet, because a modelled instance is `unknown_master`. E7a opens the path, so E7a fixes the rule first.
- The test that would have caught it: the metamorphic m test (section 6, lang_deck), which needs no model knowledge.

**4. `.option scale` and `wnflag` are dropped silently today.**
- `root.reads()` counts an `.option` statement as read unless it sets one of `xmu`, `delmax`, `tran_ceiling`,
  `runlvl`, `accurate` or `fast`. So `scale`, `wnflag`, `gshunt`, `cshunt`, `rshunt`, `seed`, `sampling_method`,
  `search`, `soalimits` and `vpi` pass as read while nothing reads them.
- Fix: E7a folds `scale` and `wnflag`.
- The rest go to the lead (question 6).

**5. `pins_required` is set by no row.** Every `select.zig` row requires all its shown pins. So the guide's
`Q1 (c b e) qnpn` on gummel_poon (4 ports: c b e s) and `M1 (d g s b)` on bsimbulk (5 ports) would be `port_count`.
Step 2 sets the column (section 2.6).

## 2. The rules

### 2.1 The `.model` statement (`models.compile`, once per statement)

`.model <name> <family> key=value ...`. Every row below cites the guide (language.md:382-457) and, where the guide
takes the legacy rule, the old lowering (lang/model.zig `lower`).

**Family.** The device row whose `family` equals the word (descriptor.zig:95, the same map as `byFamily`). Words
ignore case. When no row matches, the result is `unknown_family`, with the word as its argument.

**`type=`.** The value is a bare name (`type=n`, an `Expr` naming `n`) or a string (`type="n"`).
- The write is `typeWrite(row, word)`: +1 for `n`/`npn` and −1 for `p`/`pnp`, into `polarity_param`. This is
  binder.zig:129, read through the generic device row.
- Errors:

  | Case | Code | Argument |
  |---|---|---|
  | A family with a polarity and no `type` | `missing_key` | `type` |
  | A word that is not one of the family's two | `unknown_family` | the word |
  | `type` on a family with no polarity | `unknown_parameter` | `type` |

**`level=`.** `retired`, argument `level`, as in lang/model.zig:126. The family names the model.

**Any other key.** It resolves to an ordinal with `row.resolve(text)`. It is `unknown_parameter` when the row has
no such key.
- **The multiplier on a model.** A key whose ordinal is `multiplierOf(row)` is `unknown_parameter` on a `.model`.
  For gummel_poon or mos1 that means `m`, and `mfactor` everywhere. `m` is an instance's setting (guide, "Instances";
  decision 3). The legacy reader drops it silently (net_cards.zig:81-89 `read_by_builder`).
- **A diode's `m`.** Its ordinal is the grading coefficient, not the multiplier, so it is written.

**Values.**

| Value | What happens |
|---|---|
| A number or an expression | Goes through `Compiler.value`, as an instance's does. |
| `tol(nominal, ...)` | Writes its nominal (decision 5). |
| A list or a string (other than `type`) | `not_expressible` (E7b). |
| A live expression (reads a swept name or `temper`) | `not_expressible` (decision 6). |

**Bin bounds.** On a model whose name is a bin name (`base.N`, section 2.3), the keys `lmin`, `lmax`, `wmin` and
`wmax` are bin bounds:
- They are kept as the key rows `models.bound_base + {0, 1, 2, 3}`, which no device declares (the legacy reader
  reads them itself, net_cards.zig:81).
- They are never written to the device.
- A bin without all four is `missing_key`, with the first missing bound as its argument (decision 7).

**Where.**
- A top-level `.model` gets one `Templates.models` row with `template = 0`.
- A `.model` in a `.subckt` body gets one row with `template` = that template's row, and is that body's local model.
- A body is compiled once per template, so its local model rows are compiled once, whatever the instance count.

### 2.2 A modelled instance's master (`models.master`, in `Compiler.instance`)

Name `m` in template `t` resolves, in order (reader_models.zig:128-137, guide "a `.model` inside a `.subckt` is
local"):
1. a local `.model` of `t` named `m`;
2. the local bins of `t` with base `m`;
3. `declared.master[m]`: a `.subckt` (a template, as today) or a top-level `.model`;
4. the top-level bins with base `m`;
5. otherwise `unknown_master`, with `m` as its argument (as today).

Where it lands:
- A model or bins set gives `Master{.kind = .device, .ix = row}`, where `row` is its family's device row.
- The candidates (one model row, or the bins in declared order) are one run of `Templates.cands`.
- `TInst.model` and `n_models` name that run. Both are `rows.none` and 0 for a primitive or a template.

Checks:
- Bins of one base must share one family. Otherwise the result is `wrong_kind` at the instance, with the base as
  its argument.
- The pins check is the existing one against the row (`pins_required`..`pins_shown` → `port_count`).

Settings of a modelled instance (`prims.Modelled{off, params}`):
- `off` writes 1 to `resolve("off")`. It is `unknown_parameter` when the device has no `off`.
- Each `params` key goes through `Compiler.key`.
- A string value is `not_expressible` (E7b).

The memo: `(t, base)` maps to its run, so a bins set is searched once per scope and shared by its instances.

### 2.3 Bins (`variants.pick`, per expanded instance, after the values)

**Bin names.** A bin is a model whose name is `base.<digits>` (card_table.zig `isBinOf`). Names ignore case.
`nch.1` is a valid name (guide "Names").

**The instance's geometry.** It reads `l`, `w` and `nf` from its own writes: the ordinals `resolve("l")`,
`resolve("w")`, `resolve("nf")`, last write wins (design.zig:57).
- `L = l · scale`.
- `W = w · scale / nf` when `wnflag` is set, else `W = w · scale`. `nf` defaults to 1 when not written.
- This is reader_models.zig:138-144, with `scale` and `wnflag` from `Declared.options`.

**Which bin.**
- A bin holds when `lmin − 1e-9 ≤ L ≤ lmax + 1e-9` and `wmin − 1e-9 ≤ W ≤ wmax + 1e-9`. That is netlist_view.zig
  `binHolds`: inclusive, 1e-9 absolute.
- **The last declared bin that holds wins.** ngspice prepends its models (inpmkmod.c), as reader_models.zig:133
  notes.
- Bounds are read per frame. A local bin's bounds may read the subcircuit's parameters (`lmin=lmin_parm`,
  reader_models.zig:150-154).

**Refused**, each at the instance and with the base as argument:

| Case | Code |
|---|---|
| The instance writes no `l` or no `w` | `bin_not_found` |
| No bin holds | `bin_not_found` |
| A live `l`, `w` or `nf` (one that reads a swept name) | `not_expressible` (decision 6; the legacy `Live.bins` is not taken) |

**`.option scale` and `wnflag`** fold in `declare` into `Options.scale: f64 = 1` and `Options.wnflag: bool = false`.
- `scale` must be finite and > 0. Otherwise the result is `out_of_range` at the `.option`.
- The guide's meaning: "geometry scale for model binning". It scales the bin choice only, not the device's own `l`
  and `w` (lead question 4).

### 2.4 Variants (`variants.pick`, the model of each expanded instance)

**Top-level model rows.** `Design.models` rows `0..T-1` are the top-level `.model` statements in statement order,
every one of them, used or not.

**Local models.** A local model's keys are evaluated in each frame of its template: the `count[t]` instances of `t`,
as columns, by `numbers.eval`.
- Frame `i`'s values make a variant.
- Equal variants share one `Design.models` row. Equal means the same template model row and bit-identical values.
  The test is a hash of the bits, then a full compare on a hit, so a collision never merges two models.
- A variant gets its row the first time an instance picks it, in walk order (template, statement, frame), so the
  order is fixed.
- An unused local model gets no row and is never bound. The legacy reader is the same (`localRow` runs on use).

**`Batch.model[k]`** is the row of the model instance k picks: the exact model, or the chosen bin, in its frame.
It is `.none` for a primitive.

**The model writes.** A model row's writes are its key rows in key order, after its `type=` write, with bin bounds
skipped. They are appended to `Design.param` and `Design.value` after every instance's writes. `Model.writes` spans
them. `Model.name` is the `.model` statement's name (lead question 7 covers a local model's reported name).

### 2.5 The multiplier (`models.multiplierOf`, one function for both readers)

```
multiplierOf(row) = row.resolve("mfactor")  when row.card_m != .none and row.card_m == row.resolve("m")
                  = row.resolve("m") orelse row.resolve("mfactor")  otherwise
```

This is the legacy rule (net_devices.zig `addSingleDevice`): an instance `m` goes to `mfactor` when the card's `m`
is the model's own `m` (`cardM`).
- `vdmos`: its `card_m` is `mj`, so its `m` stays the multiplier.
- `Compiler.key` maps an instance's `m` to `multiplierOf(row)`.
- `expand`'s `mult_ord` is `multiplierOf(row)`.

**The product.**
- `takesProduct` returns true for `.modelled`, for every device with a multiplier (decision 9 of handoff/README.md;
  decision 2 here).
- The set this spec must hold at least is the legacy letters `d q j z m`.
- Rows with no multiplier ordinal take nothing (`mult_ord == rows.none`), as today.

### 2.6 `pins_required` (select.zig, step 2)

From the guide's port table ("Instances"): a BJT is `c b e`, then `s` when given; a MOSFET is `d g s b`.

| Rows | `pins_required` |
|---|---|
| `gummel_poon`, `vbic13_4t`, `mextram`, `mextram_t`, `hicumL2_va`, `hicumL0`, `asmesd` | 3 |
| `bsimbulk`, `bsimcmg`, `bsimimg`, `bsimsoi_va`, `hisimhv_va`, `hisimsoi`, `l_utsoi`, `psp103t`, `psp104t`, `mvsg`, `asmhemt` | 4 |

A pin left out is ground (build.zig `deviceNodes`, as legacy `refuseDroppedTerminals`). This matches the legacy
card, which grounds a BJT's substrate and a MOSFET's extra terminals.

### 2.7 Binding (`device.build`, step 2)

**Validation first.** Before any batch, each `Design.models` row is bound once with
`Bind.bindModel(d, vt, writes, blob)`, in row order, where `d` is the descriptor of `Model.device`.
- A refusal returns `Refused` with `Refusal{.model = m, .write = j}`.
- So a bad model value (for example `is=-1` against diode.va's `from [0:inf)`) is reported at its `.model`
  statement, even when no instance uses it. It never reaches an assertion.

**Per batch.**
- One `base` blob of `vt.model_size`, holding the model bound last.
- For instance k with `batch.model[k] != .none`:
  - `bindModel` runs into `base` when the model differs from the one bound last;
  - then `bindInstance(d, vt, base, card, ...)`.
- With `.none`, `bindInstance(..., null, ...)` runs as today.
- `batch.model.len` is 0 (a hand Design) or `count`. Both are accepted.

**Contracts** (asserted; the expansion guarantees them, and a hand Design in a test is code, not input):
- `Model.device == batch.device`;
- `m < models.len`.

The removed and kept asserts:
- `design.models.len == 0` goes.
- `text_writes.len == 0` stays until E7b.

**Reporting.** `Jobs.prepareLanguage` reports a refusal with `.model != no_model` at `el.model_stmts[model]`,
argument the write's key (section 4). The other refusals are reported as today.

## 3. Data shapes (the six questions)

| Table | Writer / reader | Rows, bound | Widths | Lifetime |
|---|---|---|---|---|
| `Templates.models` (`TModel{stmt u32, dev u32, template u32, keys u32, n_keys u32}`, 20 B) | `models.compile` / `variants`, `numbers` | one per `.model` statement, ≤ statements < 2^32 − 1 | u32 rows; `dev` a device-table row | the elaboration |
| `Templates.cands` (`ArrayList(u32)`) | `models.master` / `variants.pick` | one run per distinct (scope, name) asked; ≤ models per run | u32 model rows | the elaboration |
| `TInst.model`, `TInst.n_models` | `Compiler.instance` / `variants.pick` | one per instance statement | u32, u32; `rows.none`/0 = no model | the elaboration |
| model keys (rows of `Templates.keys`) | `models.compile` / `numbers.eval` | per model, its keys; bounds as `bound_base + 0..3` | `Key` unchanged (16 B) | the elaboration |
| `Expander.model_values` (`[][]f64`: per model row, `n_keys · count[t]`, key-major) | `numbers.values` / `variants.pick` | Σ over local models of n_keys × frames; top-level: n_keys × 1 | f64 | the expansion's arena |
| variant memo (`std.HashMapUnmanaged(Variant, ModelId, Ctx, 80)`, `Variant{row u32, frame u32}`, 8 B) | `variants.pick` | ≤ instances | the context hashes and compares the value column, so no stored copy | the expansion's scratch |
| `Design.models`, `Batch.model` | `variants.pick` / `device.build`, `publish` | ≤ T + instances < 2^32 − 1 (`rows_max` bounds the instances already) | existing (16 B, u32) | the Design |
| `Elaborated.model_stmts` | `root` / `Jobs.prepareLanguage` | one per `Design.models` row | u32 statement rows | the elaboration |
| `build`'s `base` blob | `build` | one per batch | `vt.model_size` bytes, 16-aligned | build's scratch |

1. *What varies?*
   - A model's family, its keys, and its values per frame.
   - An instance's model (one row, or a bins run) and its chosen bin.
2. *How many?*
   - Models: tens per deck, up to thousands of bins in a PDK.
   - Frames: the instance count of the template.
   - The memo grows with the picks, not with the frames.
3. *Hot?*
   - The hot cost is evaluating local models: Σ keys × frames, the same lanes as instance keys.
   - The pick is one pass over instances, with ≤ `n_models` bound tests each.
   - `build` adds one `bindModel` per model change. The worst case is one per instance, which doubles bind work
     (phase 2 measures it, section 14).
4. *Widths:* u32 rows and handles. `ModelId` is the existing enum(u32) with `.none`.
5. *Handles:* model rows (u32) and `ModelId`. No pointers into growing tables.
6. *Existence:*
   - "has a model" is `TInst.n_models > 0`, or `Batch.model[k] != .none`.
   - "is a bin" is membership in a cands run of more than one row, or a name with a numeric suffix. It is not a
     flag column.

Hot/cold: `TModel` is cold (read once per model and frame). `comptime assert(@sizeOf(TModel) == 20)`, and
`@sizeOf(Variant) == 8`.

Rejected alternative: bind every model blob once and keep them all. That costs `models × model_size` bytes:
bsim4's blob is several KB, so a 10k-variant PDK would need about 100 MB. The rebind-on-change approach keeps one
blob per batch.

## 4. Public surface (verbatim; phase 2 writes the doc comments as section 2 states each rule)

```zig
// src/frontend/elab/models.zig  (std, core, rows, template, settings)
/// The key rows of a bin's bounds `lmin`, `lmax`, `wmin`, `wmax`:
/// `bound_base + 0 .. 3`, never a device's ordinal.
pub const bound_base: u32 = rows.none - 4;
/// One `.model` statement, compiled once (section 2.1).
pub const TModel = struct {
    stmt: u32,
    dev: u32,
    template: u32,
    keys: u32,
    n_keys: u32,
};
comptime {
    assert(@sizeOf(TModel) == 20);
}
/// Every `.model` statement of `t`'s body (or the top level when `t` is 0)
/// into `Templates.models`; refusals into `c.out.diags`.
pub fn compile(c: *template.Compiler, devices: anytype, t: u32, stmts: []const u32) Allocator.Error!void;
/// The device row and the candidates of modelled master `name` in template
/// `t` (section 2.2); null when it names no model (the caller then tries a
/// template). Refusals into `c.out.diags` with `stmt`.
pub fn master(c: *template.Compiler, t: u32, name: u32, stmt: u32) Allocator.Error!?Found;
pub const Found = struct { dev: u32, cands: u32, n_cands: u32 };
/// The ordinal an instance's `m` is written to on device row `row`
/// (section 2.5); null with no multiplier.
pub fn multiplierOf(row: anytype) ?core.design.ParamId;
/// The write a `type=` word makes on device row `row`: its polarity
/// parameter, +1 or -1; null when `row` has no polarity or `word` is
/// neither of its words. Words ignore case.
pub fn typeWrite(row: anytype, word: []const u8) ?struct { param: core.design.ParamId, value: f64 };
/// Whether model name `name` is a bin of `base`: `base.` then one or more
/// digits, ignoring case.
pub fn isBinOf(name: []const u8, base: []const u8) bool;

// src/frontend/elab/variants.zig  (std, core, rows, expand, numbers)
/// Fills `x.design`'s `models` and every batch's `model` column, and
/// appends the models' writes; refusals (section 2.3) into `x.diags`.
/// Runs after `numbers.values`, before `refs.resolve`.
pub fn pick(x: *expand.Expander, devices: anytype) Allocator.Error!void;

// src/frontend/elab/settings.zig  (step 1: moved verbatim from template.zig)
pub fn source(c: *template.Compiler, devices: anytype, dev: u32, stmt: u32, comptime p: rows.Prim, s: anytype) Allocator.Error!void;
pub fn filter(c: *template.Compiler, devices: anytype, dev: u32, stmt: u32, form: u32) Allocator.Error!void;
// ... and fixed, aux, pole, array, constant, each with the signature it has in template.zig at the base,
// `fn` → `pub fn`, `c: *Compiler` → `c: *template.Compiler`. Step 0 records the list (section 12, fact 3).

// src/frontend/elab/template.zig: additions
pub const TInst = struct {
    stmt: u32,
    master: Master,
    pins: u32,
    n_pins: u16,
    keys: u32,
    n_keys: u32,
    /// Its model candidates: `Templates.cands[model..][0..n_models]`;
    /// `rows.none` and 0 for a primitive and a template.
    model: u32 = rows.none,
    n_models: u32 = 0,
};
// in `Templates`:
    /// Every `.model` statement: the top level's first, then each
    /// template's body in template order.
    models: std.MultiArrayList(models.TModel) = .empty,
    /// The model rows each modelled instance may take, one run per
    /// (scope, name) asked.
    cands: std.ArrayList(u32) = .empty,

// src/frontend/elab/declare.zig, in `Options`
    /// `.option scale`: the factor on `l` and `w` when choosing a bin.
    scale: f64 = 1,
    /// `.option wnflag`: a bin is chosen by `w / nf`.
    wnflag: bool = false,

// src/frontend/elab/root.zig, in `Elaborated`
    /// Per `design.models` row, its `.model` statement: where binding's
    /// refusal of the model is reported.
    model_stmts: []const u32 = &.{},

// src/frontend/elab/testing.zig, in `Fake`: three fields the generic readers use
    family: []const u8 = "",
    polarity: enum { none, np, bjt } = .none,
    polarity_param: core.design.ParamId = .none,
    card_m: core.design.ParamId = .none,

// src/device/build.zig, `Refusal`
pub const Refusal = struct {
    code: core.diag.Code = .unknown_parameter,
    batch: u32 = 0,
    instance: u32 = 0,
    write: u32 = no_write,
    /// The `Design.models` row binding refused, or `no_model`; when set,
    /// `batch` and `instance` are not read and `write` counts from
    /// `Model.writes.start`.
    model: u32 = no_model,
};
pub const no_model: u32 = std.math.maxInt(u32);
```

Notes on the surface:
- `typeWrite` duplicates `binder.polarityWrite`'s six lines over `anytype` so that `Fake` rows work. The models_test
  reference test holds the two equal on every catalog row.
- `Descriptor` already has `family`, `polarity`, `polarity_param` and `card_m` (descriptor.zig:153-179).
- `Fake`'s `polarity` enum must have the same tag names as `descriptor.Polarity` (`none`, `np`, `bjt`).
- **[measure]** whether `Fake` can import `descriptor.Polarity` without pulling the device module into
  `elab_tests`. If it can, use it.

## 5. SIMD

No new lane axis. A model's key rows are `Key`s like an instance's. `numbers.values` evaluates them per template
over its frames with `eval(x, W, stack, n_slots, key, out[0..n])`, the lanes it already runs. `W == 1` is the
scalar oracle, E6a's probe. Picking and deduplicating are scalar walks over u32 and f64 bits, not kernels.

The bin test is four compares per candidate. It is not vectorized: the candidates of one instance are few (tens),
and the result is the last match, a branch the predictor learns. Phase 2 measures the pick on a 1,000-bin,
10,000-instance deck (section 14).

## 6. Tests and their oracles

Every RED line names the mutation phase 2 applies, and what must fail. A probe that cannot fail is a review finding.
Each probe below changes the value under test, not its absence.

### Constants for every hand derivation

- `vt = k·T/q = 1.38064852e-23 · 300.15 / 1.6021766208e-19 = 0.025864917007157 V`. These are diode.va:191's and
  gummel_poon.va:248's constants at 27 °C = `tnom`, so `is_t = is`.
- The junction shunt is `gmin = 1e-12 S` (`$simparam("gmin")`).
- Every number below was evaluated with Python from the equations shown. No simulator ran.

### Step 2: `src/device/tests/build.zig` (heavy, `utest device`): three tests

**"build binds a model row under each instance and rebinds on a change"**
- A hand Design:
  - one diode batch of three instances on models `[0, 1, 0]`;
  - model 0 `is=1e-14`, model 1 `is=2e-14`.
- Expected:
  - each proto instance's Model blob `is` field reads 1e-14, 2e-14, 1e-14;
  - the instance count is 3.
- Oracle: by hand (the writes are the values).
- RED: build skips the rebind on a change (binds model 0 once). Instance 1 then reads 1e-14.

**"build refuses a model value at the model"**
- A hand Design with model 0 `is=-1`, used by no instance.
- Expected: `error.Refused`, with `Refusal{.code = .out_of_range, .model = 0, .write = 0}`.
- Oracle: diode.va `is from [0:inf)`; the spec rule in section 2.7.
- RED: drop the validation pre-pass. `build` then succeeds.

**"a three-pin bjt binds with its substrate at ground"**
- A gummel_poon batch, pins `c b e` plus `.none`, card pins 3.
- Expected: bound, with `nodes[3] == GROUND`.
- Oracle: the guide's port table.
- RED: `pins_required` 4 on gummel_poon. The test is refused with `too_few_pins`.

### Step 2: `src/frontend/tests/build_agree.zig` (heavy, `frontend-Jobs`): two pairs

- `models_bjt`:
  - the legacy twin of bjt_bias's `.op` (`docs/examples/bjt_bias.sp` cut to `.op`);
  - against it, a hand Design with one model row (`type=npn` → `type`=+1, is, bf, vaf) and Q1 on it, three pins.
- `models_mos`: the cmos_inverter legacy twin cut to `.op`, with two model rows (n and p).
- Oracle: the legacy path, every instance's Model and Instance bytes (build_agree.zig:162).
- RED:
  - (a) negate `typeWrite`'s value. The `type` byte of the pch model differs.
  - (b) bind with `null` base. Every model field differs from the default.

### Step 3: `src/frontend/elab/models_test.zig` (new, light, `elab_tests.zig`)

The fakes: `testing.fakes` gains four rows after E6b-2's last.

| Row | Primitive | Family | Pins shown / required | Polarity | Keys | `card_m` | Like |
|---|---|---|---|---|---|---|---|
| `fdiode` | modelled | `diode` | 2 / 2 | none | `is n m mfactor off` | `m` | diode |
| `fbjt` | modelled | `gummel_poon` | 4 / 3 | `bjt`, param `type` | `type is bf vaf m` | none | gummel_poon |
| `fmos` | modelled | `mos1` | 4 / 4 | `np`, param `type` | `type vto kp l w nf m` | none | mos1 |
| `fhfet` | modelled | `hfet1` | 3 / 3 | `np`, param `type` | `type m mfactor` | `m` | hfet1 knee |

Each test names its deck, the expected `Design` columns or diags, the oracle, and RED.

1. **"a .model row writes its type and keys in order"**
   - Deck: `.model q gummel_poon type=pnp is=2e-15 bf=50`, then `Q1 (c b e) q`.
   - Expected:
     - `models.len == 1`;
     - model 0's writes `(type, −1), (is, 2e-15), (bf, 50)`;
     - `batches[fbjt].model == {0}`;
     - Q1's pins `c b e`, then `.none`.
   - Oracle: the guide; binder.zig:129.
   - RED: `typeWrite` returns +1 for `pnp`. The first write's value becomes +1.
2. **"type= words and families are refused with their codes"**
   - Cases, each giving `diag code@stmt:arg`:

     | Deck line | Expected |
     |---|---|
     | `.model q gummel_poon is=1` | `missing_key:type` |
     | `.model q gummel_poon type=n` | `unknown_family:n` |
     | `.model d diode type=n` | `unknown_parameter:type` |
     | `.model d diode level=3` | `retired:level` |
     | `.model x nosuch` | `unknown_family:nosuch` |

   - Oracle: lang/model.zig:95-126 (the old lowering's codes) and the guide.
   - RED: drop the `missing_key` branch. Case 1 then has no diag.
3. **"typeWrite agrees with the binder's polarityWrite on every catalog row"** (in `build_agree.zig`, which can see
   the catalog)
   - For each catalog row and each word in `{n, p, npn, pnp, x}`: `typeWrite(row, w)` equals
     `binder.polarityWrite(row, w)`.
   - Oracle: a reference implementation.
   - RED: `typeWrite` maps `np` rows to `{npn, pnp}`. The mos1 row then fails.
4. **"an instance's m is the multiplier, never a grading or a knee"**
   - Deck: `D1 (a 0) d m=2`, `N1 (a b 0) h m=3`, `Q1 (a b 0) q m=4`, with models `d` (fdiode), `h` (fhfet, `type=n`)
     and `q` (fbjt).
   - Expected:
     - D1 writes `(mfactor, 2)` and no write of `m`;
     - N1 writes `(mfactor, 3)`;
     - Q1 writes `(m, 4)`.
   - Oracle: net_devices.zig `cardM` and `addSingleDevice` (the legacy rule), and the guide ("`m`: parallel copies").
   - RED: revert `Compiler.key` to "own `m`, else `mfactor`". D1 then writes `(m, 2)`.
5. **"a modelled device takes the product of the multipliers above it"**
   - Deck: `.subckt cell a` holding `D1 (a 0) d`, `Q1 (a a 0) q` and `M1 (a a 0 0) n w=1u l=1u`; then
     `X1 (p) cell m=3`. The models are test 4's, plus `.model n mos1 type=n` (the `fmos` row).
   - Expected: D1 writes `(mfactor, 3)`, Q1 `(m, 3)`, M1 `(m, 3)`.
   - Oracle: decision 9 of handoff/README.md, and the legacy letters `d q j z m` (reader_card.zig).
   - RED: `takesProduct(.modelled)` returns false. No multiplier write appears.
6. **"the multiplier on a .model is refused; a diode's grading m is written"**
   - Deck: `.model q gummel_poon type=npn m=2` and `.model d diode m=0.4`.
   - Expected:
     - `unknown_parameter@{q}:m`;
     - model `d` writes `(m, 0.4)`.
   - Oracle: the guide ("Instances": `m` is an instance setting) and decision 3.
   - RED: drop the check. Model `q` writes `(m, 2)` and no diag.
7. **"a local model is one variant per distinct value set"**
   - Deck: `.subckt cell a is_p=1e-14` holding `.model dl diode is=is_p` and `D1 (a 0) dl`; then
     `X1 (p) cell`, `X2 (q) cell is_p=1e-15`, `X3 (r) cell is_p=1e-14`.
   - Expected:
     - `models.len == 2`, with model 0 `(is, 1e-14)` and model 1 `(is, 1e-15)`;
     - `batches[fdiode].model == {0, 1, 0}`.
   - Oracle: by hand, and reader_models.zig `localRow` (dedup by `sameValues`).
   - RED, two probes:
     - (a) the memo context hashes `row` only. The column becomes `{0, 0, 0}`.
     - (b) no memo. `models.len` becomes 3.
8. **"a bin is chosen by l and w, inclusive, the last declared winning"**
   - Models: `nch.1 mos1 type=n lmin=0 lmax=1u wmin=0 wmax=10u kp=1e-4` and
     `nch.2 mos1 type=n lmin=1u lmax=10u wmin=0 wmax=10u kp=2e-4`.
   - Instances, all `(d g 0 0) nch w=1u`:

     | Instance | `l` | Expected model | Why |
     |---|---|---|---|
     | M1 | 0.5u | `nch.1` | inside bin 1 |
     | M2 | 1u | `nch.2` | the boundary: both hold, the last declared wins |
     | M3 | 10u + 0.5n | `nch.2` | within 1e-9 above bin 2's `lmax` |
     | M4 | 10u + 2n | refused | outside by more than 1e-9 |

   - Expected:
     - the model column `{0, 1, 1}` for M1..M3;
     - M4 gives `bin_not_found@{M4}:nch`;
     - no `lmin`..`wmax` write in either model's writes.
   - Oracle: netlist_view.zig `binHolds` and reader_models.zig:133 ("the last matching bin wins").
   - RED, two probes:
     - (a) drop the 1e-9 slack. M3 is then `bin_not_found`.
     - (b) the first-holding bin wins. M2 then picks `nch.1`.
9. **"scale and wnflag change the geometry the bins see"**
   - Deck: test 8's bins, with `.option scale=1e-6 wnflag=1` and `M1 (d g 0 0) nch l=0.5 w=12 nf=2`.
   - Expected: `L = 0.5e-6`, and `W = 12e-6 / 2 = 6e-6` ≤ 10u, so `nch.1` (model 0).
   - Without `wnflag`, `W = 12e-6` > 10u: `bin_not_found`. This is a second deck in the same test.
   - Oracle: reader_models.zig:138-144, and the guide's options table.
   - RED: `declare` ignores `scale`. `L = 0.5` then holds no bin.
10. **"bins without l, or with a live l, are refused"**
    - Cases:

      | Case | Expected |
      |---|---|
      | `M1 (d g 0 0) nch w=1u` | `bin_not_found@{M1}:nch` |
      | `.param lx=1u` swept by `.dc lx=...` and `M1 ... l=lx` | `not_expressible@{M1}` |
      | A bin missing `wmax` | `missing_key@{nch.2}:wmax` |

    - Oracle: section 2.3, and decisions 6 and 7.
    - RED: no-`l` gives `L = 0`. Case 1 then picks `nch.1`, so there is no diag.
11. **"string and list model values wait for E7b"**
    - Deck: `.model s gummel_poon type=npn is="x"` (the `fbjt` row).
    - Expected: `not_expressible@{s}:is`.
    - Oracle: section 2.1.
    - RED: the string arm falls through to `value`. That hits `Compiler.value`'s assertion, or writes NaN. Either is
      the review's "input reaching an assertion".

### Step 3: `template_test.zig` and `root_test.zig`: the KNOWN GAP (E7) rows go

- **`template_test.zig:526`.**
  - Today: `M1 (a a 0 0) nch` is `unknown_master:nch` (KNOWN GAP E7).
  - After: with `.model nch mos1 type=n` it compiles, `TInst.n_models == 1`. Without the model it stays
    `unknown_master`, and that case moves to the row's own test.
- **`template_test.zig:706` (include_lib).**
  - The expected string loses `0:unknown_master@{D1}:dlib`.
  - `I1`, `R1` and `R2` stay: the table is `fakes[1..]`, with no resistor and no isource. Step 0 confirms against
    E6b-2's fake rows.
- **`root_test.zig:31`.**
  - The KNOWN GAP comment goes.
  - The include_lib twin's code list becomes `&.{}` (it elaborates).
- Oracle: `include_lib.esp` and its `models.esp.lib` (section `slow`).
- RED: revert `models.master` to null. The two rows return.

### Step 4: `src/frontend/tests/elab_agree.zig` (heavy, `frontend-Jobs`): five pairs

Each pair compares `prepare` + `build` of the legacy twin with `prepareLanguage` of the `.esp`, with
`expectSameCircuit` and `expectSame(core.Deck)`. `card_models` is included.

| Pair | `.esp` | Legacy twin |
|---|---|---|
| `diode_op` | diode_iv cut to `.op`, `V1 dc=0.7` | docs/examples/diode_iv.sp cut the same |
| `bjt_bias_op` | bjt_bias without `.dc` | its `.sp` without `.dc` |
| `cmos_op` | cmos_inverter without `.dc`, `.meas`; `.tran` kept | its `.sp` the same |
| `include_lib` | as is | include_lib.sp |
| `bins` | test 8's two bins and M1, M2 under `.op` | the same deck in SPICE (`M1 d g 0 0 nch w=1u l=0.5u`, `.model nch.1 nmos level=1 ...`) |

- Oracle: the legacy path.
- RED:
  - (a) `variants.pick` writes the first bin that holds. `bins` then differs at M2's Model bytes (`kp`).
  - (b) publish leaves `card_models` empty. Every pair then differs at `card_models`.
- **[measure]** whether the legacy twin of `bins` reports `card_models` "nch.2" for M2 (prepared_deck.zig:153: "A
  binned card's is its bin's").

### Step 4: `src/tests/lang_deck.zig` (heavy, `tests-espice`): six tests

All six run the `.esp` deck's `.op` on the language path, with `.option reltol=1e-9 abstol=1e-15 vntol=1e-12`.

The tolerance argument: Newton converges quadratically. The last step's correction is below `vntol` + `reltol·|V|`,
so the residual error is of order `reltol²`. A relative tolerance of 1e-7 is then two decades looser than the solve
and four decades tighter than any probe's shift.

1. **"one diode at 1 mA"**
   - Deck: `I1 (0 a) isource dc=1mA`, `D1 (a 0) d`, `.model d diode is=1e-14 n=1`.
   - Derivation: `1e-3 = 1e-14·(exp(V/vt) − 1) + 1e-12·V`. Without the shunt, `V = vt·ln(1e11 + 1) = 0.655117895655`.
     The shunt draws 6.6e-13 A and shifts V by −1.7e-11. Solved with it: `V = 0.6551178956376`.
   - Expected: `v(a) = 0.6551178956`, relative 1e-7.
   - RED: `n` written as 1.1. Then `v(a) = 0.7206`.
2. **"m=2 halves each copy's current: v drops by vt·ln 2"**
   - Deck: as 1, with `D1 ... m=2`.
   - Derivation (metamorphic): two copies carry 0.5 mA each, so
     `V = vt·ln(0.5e-3/1e-14 + 1) = 0.655117895655 − vt·ln 2 = 0.655117895655 − 0.017928194299 = 0.637189701356`.
   - Expected: `v(a) = 0.6371897014`, relative 1e-7.
   - RED: the old key rule writes `m=2` to the grading `m` (diode.va:69, `from (0:inf)`, so it binds). Then `v(a)`
     stays 0.65512: the grading only shapes the depletion charge, so the OP doesn't move. That makes this the test
     that catches correction 3.
3. **"include_lib at its slow corner"**
   - Derivation: `1e-3 = 5e-15·(exp(V/(1.1·vt)) − 1) + 1e-12·V + V/20000`, solved by bisection to 1e-15 on the
     equation:
     - `v(a) = 0.7392790926`;
     - `v(mid) = v(a)/2 = 0.3696395463` (two 10k resistors);
     - the diode carries 0.9630360454 mA.
   - Expected: `v(a)` and `v(mid)`, relative 1e-7.
   - RED: read section `typ` in place of `slow`. Then `v(a) = 0.6542576308`.
4. **"bjt_bias's operating point by Gummel-Poon"**
   - Inputs: `VBE = 0.7` (forced), `RC = 1k`, `VCC = 5`, `IS = 1e-15`, `BF = 150`, `VAF = 80`. Defaults: `BR = 1`,
     `NF = NR = 1`, `IKF = 0` (so `q2 = 0`, `qb = q1`), `VAR = 0`, ise = isc = 0.
   - Equations (gummel_poon.va:395-456):
     - `cbe = IS·(exp(VBE/vt) − 1) = 5.670346771e-4`;
     - `q1 = 1/(1 − VBC/VAF)`;
     - `Ic = (cbe − cbc)/qb − cbc/BR − gmin·VBC`;
     - `VC = VCC − RC·Ic`, `VBC = VBE − VC`.
   - Closed form with `cbc ≈ e^−143 ≈ 0`: `Ic = cbe·(1 + 4.3/80)/(1 + 12.5·cbe) = 5.933074672e-4`.
   - Bisection on the full equations: `Ic = 5.933074709e-4`, `v(c) = 4.406692529`.
   - The base current: `Ib = cbe/BF + gmin·VBE + cbc/BR + gmin·VBC = 3.780228173e-6`.
   - Expected: `v(c) = 4.406692529` and `i(vb) = −3.780228173e-6`, relative 1e-6. The relative tolerance is 1e-6
     because the closed form and the full equations differ at 6e-9.
   - RED: `type=npn` written as −1. Then `v(c) ≈ 5` (a PNP at VBE = +0.7 is off).
5. **"cmos_inverter at mid-swing: the polarity of each model by the square law"**
   - Deck: VIN `dc=0.9`, the capacitor kept, the `.dc`, `.tran` and `.meas` cut.
   - Equations (mos1.va:237-346). `ld = 0`, so `leff = l`. `vbs = 0` on both, so `von = vto`.
     - `β1 = 200e-6·1e-6/180e-9 = 1.1111e-3`; `β2 = 80e-6·2e-6/180e-9 = 8.8889e-4`.
     - M1 is linear (`vgst = 0.45 > vds`): `Id = β1·(1 + 0.05·Vo)·Vo·(0.45 − Vo/2)`.
     - M2 is saturated (`vsd = 1.8 − Vo > 0.45`): `Id = ½·β2·(1 + 0.05·(1.8 − Vo))·0.45²`.
     - Solved: `Vo = 0.2753077016`, `Id = 96.86111534 µA`.
     - Bulk junction leakage (is = 1e-14) is 1e-8 relative to Id. It is inside the tolerance.
   - Expected: `v(out) = 0.2753077016`, relative 1e-6.
   - Second deck: VIN `dc=0`, expected `v(out) = 1.8`, absolute 1e-8. The leakage through M2 (`gmin·1.8 + is`,
     about 1.8e-12 A) over M2's linear resistance (`1/(β2·1.35) ≈ 833 Ω`) drops about 1.5e-9 V.
     A 1e-9 tolerance would be tighter than the oracle.
   - RED: `typeWrite` maps `p` to +1. Then M2 is an NMOS with `vgs = −0.9`, it is off, and `v(out) → 0`.
6. **"m=k on a MOSFET and a BJT is k parallel copies" (metamorphic, model-free)**
   - Deck: `VD (d 0) dc=1`, `VG (g 0) dc=1`, `M1 (d g 0 0) n w=1u l=1u` with `m=1`, and a second deck with `m=3`.
     The same pair is run for Q1 of bjt_bias.
   - Expected: `i(vd)` with `m=3` equals 3 × `i(vd)` with `m=1`, relative 1e-9 (a linear scaling of one stamp).
   - Oracle: the guide ("`m=` is m parallel copies").
   - RED: `multiplierOf` returns `resolve("w")` for mos1. Then `m=3` sets `w=3` and the ratio is about 3e6, not 3.

### Step 4: what the corpus says

- Nothing in `tests/VERDICTS.tsv` moves: the corpus does not run the language path.
- `prepdump --lang` of the four twins prints elaborated decks. **[measure]** their diff against the legacy `prepdump`
  of the `.sp` twins (expected: identical bound sections).

## 7. Steps

### Step 0: gates

1. `git log --oneline -1` shows the commit where E6c and E6b-2 have both landed. Record the hash.
2. For each fact in section 12, check the cited line in the landed tree. Record each as "same" or as the new line.
   The facts most likely to have moved are:
   - `template.zig`'s code-line count (expected ≈ 499) and `Compiler`'s `pub`;
   - E6b-2's fake rows;
   - the `takesProduct` arms;
   - how a live instance key is refused (decision 6 mirrors it).
3. `$Q test file src/frontend/elab_tests.zig` and `$Q test core` give the base counts.
4. Stop, report and wait if `template.zig` is over 500 code lines or `Compiler` is not `pub`.

### Step 1: settings out of template.zig (pure move)

- Move `source`, `fixed`, `aux`, `filter`, `pole`, `array` and `constant` (the setting writers of sources and filters)
  to `settings.zig`.
- They become free functions over `*template.Compiler`. Bodies are byte-identical except for `c.` access to
  formerly private helpers, which become `pub` in `template.zig` (`value`, `report`, `key`).
- `instance()` calls `settings.source(c, ...)` and `settings.filter(c, ...)`.

```sh
$Q fmt src/frontend/elab/settings.zig src/frontend/elab/template.zig ; $Q style src/frontend/elab/settings.zig src/frontend/elab/template.zig
$Q test file src/frontend/elab_tests.zig
$Q check frontend-Jobs
```

- Expected:
  - elab_tests at base, all pass;
  - `template.zig` ≈ 300 code lines and `settings.zig` ≈ 200 (*projected*; record `loc`).
- No test is added: this is a pure move, and the base tests are its oracle.
- Probe: in `settings.source`, swap `ac` and `acphase` plan slots. sources_test fails, which proves the moved code is
  the code under test.

Subject: `elab: the settings writers move out of template.zig (pure move)`

Body:

```
template.zig was at its 500-line ceiling after E6b-2. The writers of a
source's and a filter's settings move, unchanged, to settings.zig as free
functions over the compiler, as E6c moved the values into numbers.zig.
No behaviour changes; the elaborator tests are the oracle.
```

### Step 2: the device side binds models

- `select.zig`: the `pins_required` column (section 2.6).
- `build.zig`:
  - the validation pass, the per-batch `base` blob and its rebind on a change;
  - `Refusal.model` and `no_model`;
  - drop the `models.len == 0` assert.
- Tests: `device/tests/build.zig` +3, `build_agree.zig` +2 pairs, + the `typeWrite` reference test (it lands in
  step 3, when `typeWrite` exists; see the note below).

```sh
$Q fmt src/device/select.zig src/device/build.zig src/device/tests/build.zig src/frontend/tests/build_agree.zig
$Q style src/device/select.zig src/device/build.zig
$Q check device ; $Q utest device
$Q check frontend-Jobs ; $Q utest frontend-Jobs
```

- Expected: `utest device` base + 3, `utest frontend-Jobs` base + 2. Then each combined probe of section 6 for step 2,
  once.
- Note: build_agree's two pairs use hand Designs. The elaborator does not yet make model rows, so these pairs are the
  device side's own oracle before step 3.

Subject: `device: build binds model rows; a BJT and a MOSFET leave their extra pins to ground`

Body:

```
device.build binds every Design.models row once, in order, so a bad
model value is refused at its .model, and binds each instance over a
copy of its model, rebinding only when the model changes. A refusal
names the model row. select.zig sets pins_required: a BJT needs c b e,
a four-terminal-plus MOSFET d g s b, as the guide's port table says;
a pin left out is ground, as the legacy card. Oracle: the legacy path
(build_agree), every Model and Instance byte, and by hand.
```

### Step 3: the elaborator reads models and bins

- New: `models.zig`, `variants.zig` and `models_test.zig` (tests 1, 2 and 4-11; test 3 goes into
  `build_agree.zig`).
- `template.zig`:
  - `instance()` asks `models.master` before `declared.master`, and fills `TInst.model`/`n_models`;
  - the top level and each body call `models.compile` over their `.model` statements;
  - `key()` maps `m` to `multiplierOf`.
  - About +18 lines.
- `expand.zig`:
  - `mult_ord = multiplierOf(row)`;
  - `takesProduct(.modelled) = true`;
  - `model_values` sized in `size`;
  - `variants.pick` after `numbers.values`;
  - About +30 lines.
- `numbers.zig`: evaluate each template's model keys into `model_values` (+12).
- `declare.zig`: fold `scale` and `wnflag` (+14).
- `root.zig`:
  - `model_stmts`;
  - the `.option` read rule counts `scale`/`wnflag` as read because now they are (+8).
- `publish.zig`: `card_models` from `Batch.model` (+12).
- `Jobs.zig`: a model refusal is reported at its statement (+8).
- `testing.zig`: the `Fake` fields and four rows (+30, test code).
- `template_test`, `root_test`: the KNOWN GAP rows go.

```sh
$Q fmt src/frontend/elab/*.zig src/frontend/Jobs.zig ; $Q style src/frontend/elab/*.zig src/frontend/Jobs.zig
$Q test file src/frontend/elab_tests.zig
$Q check frontend-Jobs ; $Q utest frontend-Jobs
```

- Expected:
  - elab_tests base + 10 (the 10 tests of `models_test`) and the changed rows of `template_test` and `root_test`;
  - `frontend-Jobs` base + 3 (the step 2 pairs and the `typeWrite` reference).
- Then each probe of section 6 for step 3, combined where they touch distinct files.

Subject: `elab: .model rows, local variants and bins; an instance's m is its multiplier`

Body:

```
A .model becomes a Design.models row: its family's device row, type= as
its polarity write, its keys as number writes. A model in a subcircuit
body is evaluated per instance of it, equal value sets sharing one row.
A name with bins base.N picks, per instance, the last declared bin whose
bounds hold l*scale and w*scale (per finger with wnflag), within 1e-9.
An instance's m goes to its device's multiplier: mfactor where m is a
diode's grading or an HFET's knee, so D m=2 no longer sets the grading;
every modelled device takes the product of the X multipliers above it.
.option scale and wnflag are read. The KNOWN GAP (E7) rows go.
Oracle: by hand from the guide and the legacy reader's rules (models_test).
```

### Step 4: end to end, and the guide

- `elab_agree.zig`: five pairs. `lang_deck.zig`: six tests.
- `docs/using/language.md`:
  - "Models": the bin rule sentences (inclusive within 1e-9, last declared wins, all four bounds required,
    `l` and `w` required, `m` refused on a `.model`);
  - the "Options" rows for `scale` and `wnflag` as section 2.3.
- `docs/using/diagnostics.md`: rows for `bin_not_found` (5014), `missing_key` on a bin, and `not_expressible` on a
  string or live model value.
- `CHANGELOGS.md`: one line per user-visible change, each citing its issue (the lead names the issues).

```sh
$Q fmt src/frontend/tests/elab_agree.zig src/tests/lang_deck.zig ; $Q style src/frontend/tests/elab_agree.zig src/tests/lang_deck.zig
$Q check frontend-Jobs ; $Q check tests-espice
$Q utest frontend-Jobs
$Q utest tests-espice
```

- Expected: `frontend-Jobs` base + 3 + 5; `tests-espice` base + 6. Then each heavy combined probe, once.

Subject: `tests: models against the legacy path, and four operating points by hand`

Body:

```
elab_agree: diode_iv, bjt_bias and cmos_inverter cut to their operating
points, include_lib, and a two-bin deck prepare as their legacy twins,
every bound field and deck field, card_models included. lang_deck: a
diode at 1 mA (0.6551179 V), the same with m=2 (vt*ln 2 lower), the
include_lib slow corner (0.7392791 V), bjt_bias by Gummel-Poon
(v(c) 4.4066925 V) and the inverter at mid-swing (0.2753077 V), each
derived by hand; and m=3 draws three times m=1's current.
```

### Totals (projected production lines; tests not counted)

| File | Lines | Step |
|---|---|---|
| `elab/settings.zig` (new; moved) | ≈ 200 moved, 0 new | 1 |
| `elab/template.zig` | −200 moved, +18 | 1, 3 |
| `device/select.zig` (18 cells) | +18 | 2 |
| `device/build.zig` (≈ 388 → ≈ 428) | +40 | 2 |
| `elab/models.zig` (new: compile, master, bins index, multiplierOf, typeWrite, isBinOf) | ≈ 240 | 3 |
| `elab/variants.zig` (new: model values per frame, the memo, bins pick, Batch.model, the writes) | ≈ 180 | 3 |
| `expand` +30, `numbers` +12, `declare` +14, `root` +8, `publish` +12, `Jobs` +8 | +84 | 3 |
| **E7a** | **≈ 580 new (plus 200 moved)** | |

- Under 600, so no further split. If phase 2 measures E7a over 600 new lines, it splits at the step boundary:
  - **E7a-1** = steps 1, 2 and step 3 without bins (top-level and local models, the multiplier, the product);
  - **E7a-2** = bins (`variants.pick`'s bin half, `declare`'s options, tests 8-10, the `bins` pair).
  - The bin half of `variants.zig` is ≈ 70 lines and is self-contained.
- Every file stays under 500 code lines: models 240, variants 180, template ≈ 320, build ≈ 428.
- Tests (*projected*): models_test ≈ 330, build tests +90, build_agree +80, elab_agree +90, lang_deck +80,
  testing +30, template_test/root_test ≈ 0 net. Total **≈ 700**.

## 8. What E7a must NOT do

- **Read a file, a string value or a list value.** That is E7b. It refuses them with `not_expressible`, a code. It
  never asserts.
- **Assert on any input a deck can reach.** Every row of sections 2.1-2.3 is a refusal with a code at a statement.
  The asserts are on contracts between the elaborator and `device.build` only (section 2.7).
- **Change `models/*.va`, the legacy reader, or the binder's rules.** `typeWrite` mirrors `polarityWrite`; it does
  not replace it.
- **Write a bin bound to a device**, or write `m` from a `.model` card to the multiplier.
- **Bind an unused local model.** Bind every top-level one.
- **Change an existing diagnostic code or add one.** `bin_not_found` (5014) exists.

## 9. Integration, and facts only a run settles

- `Design.models` order:
  - the top-level models, in statement order;
  - then the local variants, in pick order.
  - `publish` and `build_agree` read it. The legacy's model order differs, but no compared field holds a model id:
    `expectSameCircuit` compares bytes per instance, and `card_models` compares by name.
- **[measure]** the legacy's reported model name for a local model (prepared_deck.zig `cardModels`, `dev.model.name`).
  If it is mangled (`x1.dl`), E7a mirrors it in `publish` and lead question 7 is moot.
- **[measure]** whether a build with model rows changes `utest device`'s timing beyond noise.
- `prepareLanguage`'s `NotElaborated` still fires for decks with `.dc` (E9), `.meas` (E10) and `.hdl` (E7b). That is
  why the twins run cut-down copies.

## 10. Decisions taken here

1. **E7 splits**: E7a is models and bins; E7b is modules and text values (correction 1).
2. **The product applies to every modelled device with a multiplier** (`takesProduct(.modelled) = true`). The legacy
   letters `d q j z m` are a subset. Switches, txl and N-letter modules also take it, which the legacy does not do
   for N cards. The guide's decision 9 wins over the legacy letter set. *Lead question 2.*
3. **The multiplier on a `.model` is refused** (`unknown_parameter`). The legacy drops it silently, and the guide
   makes `m` an instance setting. *Lead question 3.*
4. **One spine for model values.** Top-level and local models both go through `numbers.eval`. The top level is the
   template with one frame. There is no second evaluator.
5. **`tol(...)` writes its nominal.** Outside `.monte` the nominal is the right number. A `.monte` deck stays unread
   until E12, so no variation is silently dropped.
6. **A live model value, or live bin geometry, is `not_expressible`.** The legacy's `Live.bins` (per-point bin choice)
   is not taken. Model tapes would need an owner in `Design.tapes`, which E6b-2 gives to instances only. *Lead
   question 5.*
7. **A bin needs all four bounds** (`missing_key`). The legacy skips such a bin silently. A skipped bin is a wrong bin
   with no message.
8. **Every top-level model is validated, used or not.** Local variants are bound on use only, as legacy.
9. **One model blob per batch, rebound on change** (section 3, rejected alternative). Phase 2 measures the worst case.
10. **`scale` scales the bin choice only**, as the guide says. *Lead question 4.*

## 11. Lead questions, and the translator

1. **The twins' hashes.** diode_iv, bjt_bias and cmos_inverter need `.dc` (E9) and `.meas` (E10) for golden.sh to
   pair them. E7a proves each by an OP (elab_agree + lang_deck). Move the hash pairs to E9/E10?
2. **The product's set.** Every modelled device with a multiplier (recommended, decision 9), or the legacy letters
   `d q j z m` only, with N-letter modules excluded?
3. **`m=` on a `.model`.** Refuse (recommended), or drop silently as legacy does?
4. **`scale`.** ngspice multiplies every instance's geometry by `scale`. The guide says "geometry scale for model
   binning". The legacy scales the bin choice only (reader_models.zig:143). Keep the guide's sentence as is, or make
   `scale` scale `l` and `w`? The latter would be a guide change with its CHANGELOGS line.
5. **Live model values.** A `.dc` or `.step` over a parameter a model reads (common in PDK corner sweeps), and a swept
   `l` on a binned MOSFET, are refused in E7a. Which section owns per-point model rebinds: E6b-2's successor, or E9?
6. **The other silently read options**: `gshunt`, `cshunt`, `rshunt`, `seed`, `sampling_method`, `search`,
   `soalimits`, `vpi`. Each should be read or refused. Which sections own them? (They are unrelated to models, but
   found here.)
7. **A local model's reported name** in `card_models`. Is it the `.model` statement's own name, or the legacy
   mangled one? This is settled by measurement in section 9.
8. **The guide's ports.** The guide's diode `tj` and VDMOS `tj tc` pins exist only on `diode_t` and on no VDMOS row.
   E7b, or a guide fix?
9. **SOA keys on a model** (`vgs_max` .. `bv_max`, legacy `read_by_builder`). They are `unknown_parameter` in E7a.
   Which section reads them into the SOA report?
10. **A per-instance `wnflag=`.** The legacy reads it from the card. It is `unknown_parameter` in E7a unless the
    device declares it. Keep it, or add an instance-level override?

### For the translator (SPRack)

24. A SPICE `.model` with `LEVEL=` translates to its family name, never to `level=`, which is retired.
25. An `M` card's `m=` stays on the instance. A `.model ... m=` on a MOSFET or BJT card is dropped with a warning
    (the legacy dropped it).
26. Bins `name.N` translate unchanged. Bounds the legacy skipped (non-numeric) must become numbers, or the bin must go.

## 12. Facts relied on (81c4e0f plus E6c's staged files; recheck when E6c and E6b-2 land)

Hashes (first 12 hex digits of sha256):

| File | Hash | Lines |
|---|---|---|
| handoff/spec/E6c/step2/src/frontend/elab/template.zig | 2d79ac6e9775 | 751 |
| handoff/spec/E6c/step2/src/frontend/elab/expand.zig | cd1e1f5b85c9 | 560 |
| handoff/spec/E6c/step2/src/frontend/elab/publish.zig | c6e0ce50a9ba | 327 |
| handoff/spec/E6c/step2/src/frontend/elab/root.zig | 904b37be9b8f | 171 |
| handoff/spec/E6c/step2/src/frontend/elab/testing.zig | 54f2ccd42a21 | 126 |
| handoff/spec/E6c/step2/src/frontend/elab/root_test.zig | ae2bc98b6422 | 248 |
| handoff/spec/E6c/step2/src/device/build.zig | 4cf8364c4f03 | 449 |
| src/frontend/elab/template_test.zig | ce0510173ede | 754 |
| src/device/catalog/binder.zig | 953f8f520854 | 424 |
| src/device/catalog/descriptor.zig | 2d2261e42f7c | 523 |
| src/device/select.zig | 0495bb7f6d12 | 179 |
| src/core/design.zig | 5d0ed21d0138 | 190 |
| src/frontend/lang/model.zig | 24d073330db1 | 162 |
| src/frontend/Netlist/reader_models.zig | fa4d9f95becd | 363 |
| src/frontend/Netlist/card_table.zig | a577ab9850d1 | 219 |
| src/frontend/Netlist/netlist_view.zig | 23d55cf3e60e | 331 |
| src/frontend/Circuit/net_cards.zig | 2082918e6e35 | 424 |
| src/frontend/Circuit/net_devices.zig | 2f89322556df | 627 |
| models/diode.va | fcac621d85a9 | 518 |
| models/gummel_poon.va | ba9a51be7284 | 539 |
| models/mos1.va | 2d3f10f0f542 | 501 |
| docs/using/language.md | a282465a52f3 | 1093 |

| # | Fact | Where |
|---|---|---|
| 1 | `Compiler.key` maps `m` to own `m`, else `mfactor` | template.zig:413-417 |
| 2 | `instance()` resolves `.modelled` through `declared.master`, requiring a `.subckt` | template.zig:357-360 |
| 3 | the body loop skips `.model`: "read by the pass that reads models" | template.zig:254-256 |
| 4 | `mult_ord = resolve("m") orelse resolve("mfactor")` | expand.zig:486 |
| 5 | `takesProduct` asserts `p != .modelled` | expand.zig:540-549 |
| 6 | batches built with `.model = filled(.none)` | expand.zig:518 |
| 7 | `values` evaluates per template, columns over its `count` frames | numbers.zig:41-72 |
| 8 | build asserts `models.len == 0 and text_writes.len == 0`; binds with `null` base | build.zig:134, 306 |
| 9 | `bindInstance` copies `base` into the model blob, else `init_model` | binder.zig:188-206 |
| 10 | `bindModel(d, vt, param, value, model, prov, fail)` | binder.zig:161 |
| 11 | `polarityWrite`: n/npn +1, p/pnp −1 into `polarity_param` | binder.zig:129-140 |
| 12 | Descriptor `family`, `polarity`, `polarity_param`, `pins_required`, `card_m` | descriptor.zig:153-179 |
| 13 | `Model{name, device, writes}`; `ModelId` enum(u32) `.none` | design.zig:43, 59 |
| 14 | `card_models` published empty | publish.zig:236 |
| 15 | legacy bin choice: scale, wnflag, last wins, local bounds | reader_models.zig:128-160 |
| 16 | `binBounds`: all four numbers or null | card_table.zig:132-136 |
| 17 | model-card keys the legacy reads itself (`m`, `lmin`..`wmax`, `wnflag`, SOA) | net_cards.zig:80-89 |
| 18 | `vt` constants; `is_t` at `tnom` | diode.va:191; gummel_poon.va:248 |
| 19 | GP currents, `q1`, `qb` | gummel_poon.va:395-456 |
| 20 | mos1 `beta = kp·m·w/leff`, regions | mos1.va:237-346 |
| 21 | the KNOWN GAP (E7) rows | template_test.zig:526, 706; root_test.zig:31 |
| 22 | E6b-2: `template.zig` at 499 after it; `Compiler`, `netOf`, `report` pub | E6b2-tapes.md section 7 |

## 13. Stop rules

Stop, report and wait on any of these:
- a mismatch with this spec: a total, a RED message, a probe that does not fail, a `loc` count, a fact of section 12;
- a failing test;
- a compile error;
- a hand value that disagrees with the run by more than its tolerance. Never refit the value. Report the deck, the
  run's number, and the derivation's line.
- anything unclear.

Report the file, the line, the command and its output. Never edit a test or an assertion to make it pass, never skip a
test, and never run a heavy root twice for one step.

## 14. Phase 2 record (to be filled)

Phase 2 must measure and record:

1. The landed base hash, and each section 12 fact (same, or its new line).
2. `loc` per file after each step, against section 7's totals. Record `template.zig`'s count after step 1 and after
   step 3, and the E7a total. If the E7a total is over 600, split as section 7 says.
3. Every test count per step, against "base + n".
4. Every RED probe, the test it failed and the message.
5. The six lang_deck values as run, against the hand values, with the relative error.
6. The legacy `card_models` for the `bins` pair and for a local-model deck (section 9; lead question 7).
7. Build cost:
   - a 1,000-bin, 10,000-instance MOS deck (`elab_bench.zig`, ReleaseFast): elaboration time and `device.build`
     time, against the same deck with one model;
   - the count of `bindModel` calls;
   - whether variant evaluation stays under 2× the instance keys' time.
8. Whether `Fake` can carry `descriptor.Polarity` (section 4 note).
9. How E6b-2 landed the refusal of a live instance key (decision 6 mirrors it).
