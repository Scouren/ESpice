# Spec E7a: models and bins (E7b, runtime modules, named here)

Read `RULES.md` in this directory first, then all of this file. Zig is 0.18.0-dev.349.

**Status: PHASE 1, design, revision 2.** This revision applies the review in `E7-review.md` (076737b), findings 1-30,
and the lead's decisions on revision 1's questions (section 11). Section 15 maps each finding to its change. No Zig
was run and nothing is staged. The public surface in section 4 is verbatim. Phase 2 (the implementer) writes the
bodies, stages each step's files under `$SPEC/E7a/stepN`, and fills every **[measure]** in section 14. A count marked
*projected* is an estimate, which `handoff/bin/loc` replaces.

- **Section.** E7 of `E-elaborator-plan.md` part 4 (line 263), TODO.md Part A §2 item 4. E7 splits in three:
  - **E7a-1 (steps 1-4): models.** `.model` rows, local variants, the multiplier and its product, binding. ≈ 488
    production lines.
  - **E7a-2 (steps 5-6): bins and `.option scale`** (geometry and bin choice), and `wnflag`. ≈ 165 lines.
  - **E7b (the next spec):**
    - runtime `.hdl`/`.verilog` modules;
    - string and list model values (`TextWrite`, `ListWrite`);
    - the `ltra` `cpl` `urc` `sparam` `wline` families;
    - a current switch's `probe=`, and a switch's `initial=`.

  E7a-1 and E7a-2 land in that order, each through its own pull request.
- **Base.** `dev/netlist-language` once **E6c and E6b-2 have both landed**.
  - E6c's staged files (`handoff/spec/E6c/step2`) are this spec's reading of the base (section 12).
  - E6b-2 changes `template.zig`, `expand.zig`, `numbers.zig`, `root.zig`, `testing.zig` and `device/build.zig`
    (E6b2-tapes.md section 7).
  - Step 0 rechecks every cited line.
- **Worktree.** The implementer's own, named by the lead. Spec author: the `E7` author.
- **Files owned.**
  - Step 1: create `src/frontend/elab/settings.zig`; replace `src/frontend/elab/template.zig`.
  - Step 2: replace `src/device/select.zig` (`pins_required`), `src/device/catalog/descriptor.zig` (`card_letter`),
    `src/device/build.zig`, `src/device/tests/build.zig` and `src/frontend/tests/build_agree.zig`.
  - Step 3:
    - create `src/frontend/elab/models.zig`, `variants.zig` and `models_test.zig`;
    - replace `src/frontend/elab/{template,expand,numbers,root,root_test,publish,testing,template_test}.zig` and
      `src/frontend/elab_tests.zig`;
    - replace `src/frontend/elab/sources.zig` (one doc sentence, one comptime assert);
    - replace the elaborator's module root `src/frontend/elab.zig` (one export);
    - replace `src/frontend/Jobs.zig` (the refusal report and `Batch.mult`).
  - Step 4:
    - replace `src/frontend/tests/elab_agree.zig` and `src/tests/lang_deck.zig`;
    - edit `docs/using/language.md` "Models" and "Instances" (the port table);
    - edit `docs/using/diagnostics.md` and `CHANGELOGS.md`;
    - edit `TODO.md` Part A and `handoff/spec/E-elaborator-plan.md` part 4 (the lines given in step 4).
  - Step 5: replace `src/frontend/elab/{models,variants,declare,root,models_test}.zig`.
  - Step 6:
    - replace `elab_agree.zig` and `lang_deck.zig`;
    - edit `language.md` "Models" (bins) and "Options", `diagnostics.md` and `CHANGELOGS.md`.
  - Nothing else:
    - no `models/*.va`;
    - no legacy `Netlist/`, `Circuit/` or `lang/` file;
    - no new diagnostic code;
    - no change to the build system;
    - no change to `src/core/design.zig`.
- **What `espice` runs by default does not change.** Only `Options.language`, the tests and `prepdump --lang` take the
  language path.

## The first questions, answered

1. **Scope.**
   - A `.model` statement is read, at the top level or in a `.subckt` body: its family, its `type=` and its number
     keys.
   - A modelled instance's master resolves to a model, or to bins.
   - A body-local model is evaluated per subcircuit instance and deduplicated into variants.
   - `Batch.model` is filled. `device.build` binds the rows, a mutual inductance's windings included. `card_models`
     is published.
   - An instance's `m` goes to the multiplier ordinal at all three sites (template, expand, Jobs), and every
     modelled device takes the product.
   - Then (E7a-2) bins, and `.option scale`, which scales a MOSFET's geometry and drives its bin choice, as the legacy
     does.
2. **Data.**
   - New elaborator tables: `Templates.models`, `Templates.model_diags` and `Templates.cands`, plus two `TInst`
     columns.
   - One transient expansion table: `model_values`.
   - One descriptor column: `card_letter`.
   - No new `core.Design` column.
3. **The oracles, named before the code.**
   - By hand, from the guide (language.md:382-457) and the legacy rules it takes: reader_models.zig `modelRow`,
     reader_finish.zig `modelBins`, netlist_view.zig `binHolds`, net_devices.zig `cardM`.
   - A reference implementation: `binder.polarityWrite`.
   - The legacy path: elab_agree and build_agree.
   - Operating points by hand (lang_deck). Python evaluated the stated equations; nothing was fitted.
   - Metamorphic relations, model-free:
     - `m=k` is k copies;
     - a model's `l` equals the instance's `l` under a mutual inductance.
4. **SIMD.** No new lane axis (section 5).
5. **Twins.**
   - `diode_iv`, `bjt_bias`, `cmos_inverter` and `include_lib` elaborate, each proven by an operating point.
   - Their full-twin hashes move to E9 (`.dc`) and E10 (`.meas`), by lead decision 1. Step 4 writes the TODO line.
   - `hdl_divider` is E7b's.

## 0. Hard facts

1. Only the wrapper runs Zig, one command at a time, from the top of the worktree, in the foreground (tool timeout
   600000 ms). `Q=handoff/bin/q`.
   - Light: `$Q test core`, `$Q test file src/frontend/elab_tests.zig`, `$Q fmt`, `$Q style`.
   - Heavy: `$Q check device|frontend-Jobs|tests-espice` and `$Q utest device|frontend-Jobs|tests-espice`.
     - Run one only with `free -g` showing 10 GB and `df -h /home/user` showing 15 GB available.
     - Each heavy root at most once per step, plus one combined probe run per heavy root.
   - Never `q corpus`, `zig build test`, `zig` or `nix`.
2. Costs (E6c's measured):

   | Root | check | utest |
   |---|---|---|
   | device | 43 s | 169 s |
   | frontend-Jobs | 38-85 s | 68-152 s |
   | tests-espice | 42 s | 278-289 s |

   Heavy runs in steps 2, 3, 4 and 6 come to about 35 minutes.
3. One commit per step: the subject and body given, then the attribution lines your session is told to use.
4. Base counts:
   - E6c's measured: elab_tests 89, core 162, device 45, frontend-Jobs 135, tests-espice 262 pass and 6 skip;
   - plus E6b-2's.
   - Step 0 records the landed numbers. Every expected count is "base + n".

## 1. Plan corrections

1. **E7's size.**
   - The plan says "E7 models, bins, modules (180)".
   - *Projected:* E7a alone is ≈ 653 lines, more than 600, so it splits (E7a-1 and E7a-2).
   - Modules need the vtable to export each module's parameter rows (D-catalog 2.2 item 3, plan risk 9), an ABI
     change of its own: E7b.
2. **template.zig has no room.**
   - E6b-2 leaves it at ≈ 499 of 500 code lines.
   - Step 1 first moves the seven settings writers out: 122 code lines, staged template.zig:430-596. It is a pure
     move.
3. **A multiplier rule that would ship with E7a: a wrong number with no crash.**
   - The rule: `Compiler.key` resolves an instance's `m` as "own `m`, else `mfactor`" (template.zig:417). `expand`
     (expand.zig:486) and `Jobs` (Jobs.zig:271) compute it the same way.
   - The fault: on diode, diode_t, hfet1, hfet2 and mesa, `m` is a grading or knee coefficient (select.zig
     `card_m = "m"`).
   - It is latent while modelled instances are `unknown_master`. E7a opens the path, so E7a fixes the rule first.
4. **Options counted as read and never read.** `root.reads()` counts these as read: `scale`, `wnflag`, `gshunt`,
   `cshunt`, `rshunt`, `seed`, `sampling_method`, `search`, `soalimits` and `vpi`.
   - E7a-2 reads `scale` and `wnflag`.
   - The other eight become a TODO.md item (step 4; lead decision 6).
5. **`pins_required` is set by no row** (section 2.6).
6. **The legacy scales a MOSFET's geometry.**
   - Revision 1 said the legacy scales only the bin choice. That is false: reader_finish.zig:94-112 scales
     `l w pd ps sa sb sd` by `scale` and `ad as` by `scale²` on every M card, then chooses the bin from the scaled
     values.
   - E7a-2 does the same (lead decision 4, reversed).

## 2. The rules

### 2.1 The `.model` statement (`models.compile`, once per statement)

`.model <name> <family> key=value ...` (language.md:382-457).

**When a model's problems are reported.**
- A model's refusals (every row of this section) are kept with its `TModel` row, in `Templates.model_diags`.
- They are reported the first time an instance asks for the model (`models.master`): by its exact name, through a
  bins set it is a candidate of, or as a local fallback (2.2).
- A model no instance uses is never reported, never bound, and has no `Design.models` row.
- This is the legacy rule (`boundCard` checks a card on first use). It keeps running a PDK library whose unused
  models carry keys or families E7a does not take (decision 8; review findings 16 and 17).

**Family.**
- The device row whose `family` equals the word (descriptor.zig:153, as `byFamily`). Words ignore case.
- `ltra`, `cpl`, `urc`, `sparam`, `wline`, `opt` and `mosra` are documented by the guide and have no row
  (`models.later`): `not_expressible`, with the family as its argument.
  - The owners: E7b, except `opt` (the optimizer section) and `mosra` (E-reliability).
  - The reason it is not `unknown_family`: the guide names these families, so the message must say "not yet", not
    "no such family" (decision 11).
- Any other word is `unknown_family`, with the word as its argument.

**`type=` on a family with a polarity** (descriptor `polarity != .none`).
- The value is a bare name (`type=n`) or a string (`type="n"`). It writes `typeWrite(row, word)`.
- A missing `type` is `missing_key`, argument `type`.
- Any other value is `unknown_family`, with the value's text as its argument. That covers:
  - a word that is neither of the family's two;
  - a number (`type=-1`);
  - an expression.

  This is the old lowering's code for a non-word (lang/model.zig:107). The value never falls through to `value`.

**`type=` on a family with no polarity** is an ordinary key: `row.resolve("type")`, else `unknown_parameter`.
- mosvar's `type` and `typep` (doping; mosvar.va:748-749) and r3_cmc's `type` (body doping; r3_cmc.va:893) are numbers
  the guide documents. They are written.
- The diode has no `type`: `unknown_parameter`.

**`level=`.**
- On a row that declares `level`, it is the device's own key:
  - diode, levels 1 and 3 (diode.va:83: LEVEL 3 takes AREA and PJ from W and L);
  - mesa, levels 2, 3 and 4 (mesa.va:75).
  - The legacy binds it there (`applyKv`).
- On every other row it is `retired`, argument `level` (lang/model.zig:126).
- The guide's "`level=` is not a parameter" gains that exception (step 4).

**Reserved keys.** Each is kept as the key row `models.reserved_base + k`, where `k` is its index in
`models.reserved`, for the frontend's own reader. **Amended (lead, phase 2):** a reserved key the device row also
declares is written as well, as that row's own key, exactly as the legacy binds it; one the row does not declare is
never written (section 14, "Stop").
- `lmin lmax wmin wmax`, the bin bounds, read for the bin choice. `read_by_builder` (net_cards.zig:86-89) only
  silences the "ignored" warning for a key the device leaves unbound; bsim4va.va:748-763 declares the four (assigned,
  read by nothing), r2_cmc.va and r3_cmc.va declare them and warn when the drawn l or w is outside
  (r2_cmc.va:760-771).
- The SOA limits `vgs_max vgd_max vgb_max vds_max vbs_max vbd_max vbe_max vbc_max vce_max bv_max` (net_cards.zig:88-89).
  - They change no simulated number. Their one reader is the SOA check, which is E10's and unread until then, so a
    deck that asks for it is refused (`NotElaborated`).
  - Accepting them inert loses nothing. Refusing them would refuse every PDK that carries them (lead decision 9).

**The multiplier on a model.** A key whose ordinal is `multiplierOf(row)` is `unknown_parameter` (lead decision 3).
- That means `m` on gummel_poon or mos1, and `mfactor` on any row.
- A diode's `m` is its grading, so it is written.
- VDMOS: `multiplierOf(vdmos)` is its `m`, so `.model v vdmos m=0.3` is refused. The legacy card's `m` there is the
  grading `mj` (net_devices.zig:416-418), so the translator renames it (section 11, note 25).

**Other keys.** `row.resolve(text)`, else `unknown_parameter`. The argument is the key as the user wrote it.

**Values.**

| Value | Rule |
|---|---|
| A number or an expression | goes through `Compiler.value`, as an instance's does |
| `tol(nominal, ...)` | writes its nominal (decision 5) |
| A list, or a string other than a polarity `type` | `not_expressible`, with the key as argument (E7b) |
| A live expression (reads a swept name or `temper`) | `not_expressible` (lead decision 5: per-point rebinding is E11's) |

**Where.**
- A top-level `.model` is a `Templates.models` row with `template = 0`.
- A body's `.model` is a row of that template, compiled once per template.

### 2.2 A modelled instance's master (`models.master`, in `Compiler.instance`)

Name `m` in template `t` gives a run of `Templates.cands` in three tiers:
`TInst.tiers = .{ local bins, exact, global bins }`.

1. A local exact model of `t` named `m`: tiers `{0, 1, 0}`.
2. Otherwise (E7a-2), `t`'s local bins of base `m` (tier 0), then the legacy's fallbacks for when no local bin holds
   (`return picked orelse model_ids.get(name)`, then `modelBins`; review finding 13):
   - the top-level exact `m` (tier 1);
   - else the top-level bins of base `m` (tier 2; empty when tier 1 is not).
3. Otherwise, `declared.master[m]`, as today: a `.subckt` (a template), or a top-level model (`{0, 1, 0}`).
4. Otherwise, `unknown_master`, with `m` as its argument.

**Bins.**
- A model is a bin only when its name is `base.<digits>` (`isBinOf`, names ignoring case) **and** its row's
  `card_letter` is `'m'`. That is the legacy's M-card rule (reader_models.zig:136, reader_finish.zig:101; review
  finding 14). A `.model d.1 diode` is never a bin, and is reached by its own name.
- `card_letter` (descriptor, step 2) is the legacy card letter, the first that applies:
  - `letter`;
  - `level_letter`;
  - the letter of the `select.kinds` word naming the row (`vdmos` gives `'m'`);
  - 0.
- **[measure]** step 0 lists the rows with `card_letter == 'm'`. They must be the M-card rows: mos1-9, bsim1-4,
  bsimsoi, b3soifd, b3soidd, hisim2, hisimhv, bsimcmg, bsimbulk, bsimimg, l_utsoi, psp103 and vdmos.

**Checks.**
- Every row of every tier has one family. Otherwise `wrong_kind` at the instance, argument `m`.
- A bin candidate without all four bounds is `missing_key` at its `.model`, the first missing bound as argument. It
  is reported on the bins set's first use (decision 7; the legacy skips such a bin silently).
- The pins check is the existing one (`port_count`).

**The result.**
- `Master{.kind = .device, .ix = row}`, where `row` is the family's device row.
- `TInst.model` is the run's start, `rows.none` for a primitive or a template.
- A `(t, m) → run` memo searches each scope once.

**Settings** (`prims.Modelled{off, params}`).
- `off` writes 1 to `resolve("off")`, else `unknown_parameter`.
- Each `params` key goes through `Compiler.key`.
- A string value is `not_expressible`.
- No per-instance `wnflag` (lead decision 10): it is `unknown_parameter` unless the device declares it.

### 2.3 Scale and bins (`variants.pick`, E7a-2)

**Geometry first.** On every instance of a row with `card_letter == 'm'`, when `scale != 1`:
- each of its own written `l w pd ps sa sb sd` is multiplied by `scale`;
- each of its own written `ad as` is multiplied by `scale²`.
- A model's `l`, `w` or `ld` is not scaled, as in the legacy (reader_finish.zig:94-112; lead decision 4).
- A live geometry write under `scale != 1`, or a live `l`, `w` or `nf` on a binned instance, is `not_expressible`
  (lead decision 5).

**Which bin.**
- `L = l`, and `W = w / nf` with `wnflag`, else `W = w`.
  - These are the last written, already scaled values. `nf` defaults to 1.
  - As reader_finish.zig:116-118. A local set reads the same scaled values: the scaling is done once, before the
    choice.
- A bin holds when both of these hold (netlist_view.zig:296-298 verbatim, open with strict slack; review finding 12):
  - `|L − lmin| < 1e-9 or |L − lmax| < 1e-9 or lmin < L < lmax`;
  - the same for `W` against `wmin` and `wmax`.
- The choice, in order (reader_finish.zig:131-137):
  1. tier 0's last declared bin that holds;
  2. else tier 1's exact model;
  3. else tier 2's last declared bin that holds.
- No `l` or no `w` written, or nothing holds: `bin_not_found` at the instance, argument the base.
- Bounds are read per frame. A local bin's bounds may read the subcircuit's parameters (reader_models.zig:150-154).

**`.option scale` and `wnflag`** fold in `declare`.
- `Options.scale: f64 = 1`. It must be finite and > 0, else `out_of_range` at the `.option`.
- `Options.wnflag: bool = false`.
- `root.reads()` then counts them read, because they are.

### 2.4 Variants (`variants.pick`)

- **Evaluation.** Each used model's keys (reserved ones included) are evaluated in each frame of its template, the
  `count[t]` instances as columns, by `numbers.eval`. The top level is a template with one frame.
- **What a variant is.** A model row plus its frame's non-reserved value bits.
  - Equal variants share one `Design.models` row. Equality is found by a hash, then a full compare in the context's
    `eql`.
  - A row is made at its first pick, in walk order (template, statement, frame).
  - An unused model has no row.
- **`Batch.model[k]`** is the picked row, `.none` for a primitive. Every batch fills the column: design.zig:91
  asserts `model.len == names.len`, and expand.zig:518 fills it.
- **Writes.** A row's `type=` write, then its non-reserved key rows in key order, are appended to `Design.param` and
  `Design.value` after every instance's writes.
- **`Model.name`** is the `.model` statement's own name, a local model's included. This is lead decision 7; the
  legacy `localRow` → `readModel` reads the card's own name (reader_models.zig:239).

### 2.5 The multiplier (`models.multiplierOf`, at every site)

```
multiplierOf(row) = row.resolve("mfactor")               when row.card_m != .none and row.card_m == row.resolve("m")
                  = row.resolve("m") orelse row.resolve("mfactor")    otherwise
```

- This is the legacy `to_mfactor` (net_devices.zig:203-208) on every row.
- VDMOS's legacy `card_m` is `mj` because its *model card's* `m` is the grading. Its instance `m` stays the
  multiplicity.
- hfet1, hfet2 and mesa also have a `mult`. It is not the multiplier; the legacy writes `mfactor`.
- The three sites:
  - `Compiler.key` maps `m` to `multiplierOf(row)`;
  - `expand`'s `mult_ord` is `multiplierOf(row)`;
  - `Jobs.zig:271`'s `Batch.mult` is `multiplierOf(d) orelse .none` (lead decision 2; review finding 20).
- **The product.** `takesProduct(.modelled) = true` (lead decision 2; README decision 9). That is a superset of the
  legacy letters `d q j z m`.

### 2.6 `pins_required` (select.zig, step 2)

| Rows | Required | After the required pins |
|---|---|---|
| `gummel_poon`, `vbic13_4t`, `mextram` | 3 (`c b e`) | `s` |
| `mextram_t`, `hicumL2_va`, `hicumL0` | 3 | `s t` |
| `asmesd` | 3 | `dt` (thermal) |
| `bsimbulk`, `bsimimg`, `l_utsoi`, `psp103t`, `psp104t`, `mvsg`, `asmhemt` | 4 | the fifth |
| `bsimcmg`, `bsimsoi_va` | 4 (`d g s e`) | the rest |
| `hisimhv_va`, `hisimsoi` | 4 | the fifth and sixth |

A pin left out is ground: staged build.zig:270-273, and the legacy `deviceNodes` (net_devices.zig:272-278).

### 2.7 Binding (`device.build`, step 2)

- **Per batch.**
  - One `base` blob of `vt.model_size`, holding the model bound last.
  - For instance k with `batch.model[k] != .none` that differs from the model bound last,
    `Bind.bindModel(d, vt, writes, base)` runs. Then `bindInstance(d, vt, base, card, ...)`.
  - With `.none`, `bindInstance(..., null, ...)` runs, as today.
- **A model refusal.** `Refused` with `Refusal{.model = id, .write = j}`, at the first instance using the model.
  - `Jobs.prepareLanguage` reports it at `el.model_stmts[id]`, with the canonical name of the refused ordinal
    (`d.table.at(param).name`).
  - An alias the user wrote (`js=`) is reported by its canonical name (`is`): the ordinal carries no spelling
    (review finding 28).
- **A mutual inductance** (`couple`). Each winding's `l`, `tnom`, `temp`, `dtemp`, `tc1` and `tc2` come from the
  inductor instance's last write, else its model's last write (`Design.models[lb.model[i]].writes`), else the default
  (or `design.tnom_c`).
  - Without the model step, `.model lm inductor l=1u` under a `mutual` is coupled as 1 nH: a wrong number with no
    crash (review finding 3).
  - The other readers of per-instance writes need no change:
    - publish's `multiplier` is isource-only, and isource has no family;
    - `x.res` writes the expander's own resistors.
    - No `.sens`/`.mc` reader of the Design exists yet. A TODO line (step 4) says it must read model writes too.
- **Contracts, asserted.** The elaborator guarantees them; a test's hand Design is code that must meet them.
  - `Model.device == batch.device`.
  - `id < models.len`.
  - `design.models.len == 0` leaves the entry assert. `text_writes.len == 0` stays until E7b.

## 3. Data shapes (the six questions)

| Table | Writer / reader | Rows, bound | Widths | Lifetime |
|---|---|---|---|---|
| `Templates.models` (`TModel`, 24 B) | `compile` / `master`, `numbers`, `variants` | one per `.model` statement | u32 | elaboration |
| `Templates.model_diags` | `compile` / `master` (on first use) | ≤ the keys of all models | `core.Diag` | elaboration |
| `Templates.cands` | `master` / `pick` | one run per (scope, name) asked | u32 model rows | elaboration |
| `TInst.model`, `TInst.tiers` | `instance` / `pick` | one per instance statement | u32, `[3]u32` | elaboration |
| model key rows (in `Templates.keys`) | `compile` / `numbers.eval` | per model; reserved keys as `reserved_base + k` | `Key` 16 B | elaboration |
| `Expander.model_values` (`[][]f64`: per model row, `n_keys · count[t]`, key-major; empty if unused) | `numbers.values` / `pick` | Σ over used models of keys × frames | f64 | expansion arena |
| variant memo (`std.HashMapUnmanaged(Variant, ModelId, Ctx, 80)`, `Variant{row, frame}` 8 B) | `pick` | ≤ instances | the context reads `model_values` | expansion scratch |
| `Design.models`, `Batch.model` | `pick` / `build`, `publish` | ≤ instances < 2^32 − 1 (`rows_max`) | existing | the Design |
| `Elaborated.model_stmts` | `root` / `Jobs` | one per `Design.models` row | u32 | elaboration |
| build's `base` blob | `build` | one per batch | `vt.model_size`, 16-aligned | build scratch |

1. *What varies?* A model's family and keys; its values per frame; an instance's candidates and pick.
2. *How many?* Tens of models per deck, up to thousands of bins in a PDK. Frames are a template's instance count.
   Picks are one per modelled instance.
3. *Hot?*
   - Variant evaluation, Σ keys × frames over *used* models, runs on the instance keys' lanes.
   - The pick is ≤ Σ tiers bound tests per instance.
   - `build` adds one `bindModel` per model change: in the worst case one per instance, which doubles bind work
     (section 14 measures it).
4. *Widths:* u32 rows; `ModelId` enum(u32) with `.none`.
5. *Handles:* rows and `ModelId`, no pointers into growing tables.
6. *Existence:*
   - "modelled": `TInst.model != rows.none`;
   - "used": a non-empty `model_values` column;
   - tiers are counts.
   - No flag columns.

`TModel` is cold. `comptime assert(@sizeOf(TModel) == 24)`, and `@sizeOf(Variant) == 8`.

Rejected: keeping every bound model blob. That is variants × model_size: BSIM4's blob is several KB, about 100 MB at
10k variants.

## 4. Public surface (verbatim; phase 2 writes the doc comments as section 2 states each rule)

```zig
// src/frontend/elab/models.zig  (std, core, rows, template)
pub const reserved = [_][]const u8{ "lmin", "lmax", "wmin", "wmax", "vgs_max", "vgd_max", "vgb_max", "vds_max",
    "vbs_max", "vbd_max", "vbe_max", "vbc_max", "vce_max", "bv_max" };
pub const reserved_base: u32 = rows.none - 16;
pub const later = [_][]const u8{ "ltra", "cpl", "urc", "sparam", "wline", "opt", "mosra" };
pub const TModel = struct {
    stmt: u32,
    /// Its family's device row; `rows.none` when refused.
    dev: u32,
    template: u32,
    keys: u32,
    n_keys: u32,
    /// The first of its refusals in `Templates.model_diags`; they run to
    /// the next row's.
    diags: u32,
};
pub const TypeWrite = struct { param: core.design.ParamId, value: f64 };
pub const Found = struct { dev: u32, cands: u32, tiers: [3]u32 };
comptime {
    assert(@sizeOf(TModel) == 24);
    assert(reserved.len <= 16);
}
pub fn compile(c: *template.Compiler, devices: anytype, t: u32, stmts: []const u32) Allocator.Error!void;
pub fn master(c: *template.Compiler, devices: anytype, t: u32, name: u32, stmt: u32) Allocator.Error!?Found;
pub fn multiplierOf(row: anytype) ?core.design.ParamId;
/// `word` is compared lowercased: equal to `binder.polarityWrite` over
/// lowercase words.
pub fn typeWrite(row: anytype, word: []const u8) ?TypeWrite;
pub fn isBinOf(name: []const u8, base: []const u8) bool;

// src/frontend/elab/variants.zig  (std, core, rows, expand, numbers, models)
pub const Variant = struct { row: u32, frame: u32 };
pub const Ctx = struct {
    x: *const expand.Expander,
    pub fn hash(ctx: Ctx, v: Variant) u64;
    pub fn eql(ctx: Ctx, a: Variant, b: Variant) bool;
};
/// After `numbers.values`, before `refs.resolve`.
pub fn pick(x: *expand.Expander, devices: anytype) Allocator.Error!void;
/// `pick` over memo context `C`; a test passes one whose `hash` is constant.
pub fn pickWith(comptime C: type, x: *expand.Expander, devices: anytype) Allocator.Error!void;

// src/frontend/elab/settings.zig: step 1 moves these seven, `fn` → `pub fn` and
// `c: *Compiler` → `c: *template.Compiler`, nothing else (staged template.zig:436-596):
pub fn source(c: *template.Compiler, devices: anytype, dev: u32, stmt: u32, comptime p: Primitive, s: prims.SpecOf(p)) Allocator.Error!void;
pub fn filter(c: *template.Compiler, devices: anytype, dev: u32, stmt: u32, form: calls.Form) Allocator.Error!void;
pub fn pole(c: *template.Compiler, devices: anytype, dev: u32, stmt: u32, form: calls.Pole) Allocator.Error!void;
pub fn constant(c: *template.Compiler, stmt: u32, bits: u32) Allocator.Error!?f64;
pub fn array(c: *template.Compiler, devices: anytype, dev: u32, stmt: u32, comptime text: []const u8, list: anytype) Allocator.Error!void;
pub fn fixed(c: *template.Compiler, devices: anytype, dev: u32, stmt: u32, text: []const u8, bits: u32, absent: f64) Allocator.Error!void;
pub fn aux(c: *template.Compiler, stmt: u32, slot: u32, bits: u32, number: f64) Allocator.Error!void;
// `template.zig` makes `key` and `value` pub (E6b-2 makes `report`). A file-level helper that
// only these use (`typed`, `bitsIn`: step 0 checks) moves with them; one `instance()` also uses stays, pub.

// src/frontend/elab/template.zig: `TInst` gains, after `n_keys`:
    model: u32 = rows.none,
    tiers: [3]u32 = .{ 0, 0, 0 },
// `Templates` gains:
    models: std.MultiArrayList(models.TModel) = .empty,
    model_diags: std.ArrayList(core.Diag) = .empty,
    cands: std.ArrayList(u32) = .empty,

// src/frontend/elab/sources.zig: `aux_base`'s doc gains "and below `models.reserved_base`"; and
comptime {
    assert(aux_base + aux_fixed + 2 * pwl_cap + port_width < models.reserved_base);
}

// src/frontend/elab/declare.zig, `Options` (E7a-2)
    scale: f64 = 1,
    wnflag: bool = false,

// src/frontend/elab/root.zig, `Elaborated`
    model_stmts: []const u32 = &.{},

// src/frontend/elab/testing.zig, `Fake` gains five fields
    family: []const u8 = "",
    polarity: enum { none, np, bjt } = .none,
    polarity_param: core.design.ParamId = .none,
    card_m: core.design.ParamId = .none,
    card_letter: u8 = 0,

// src/device/catalog/descriptor.zig, `Descriptor` gains
    /// The legacy card letter (section 2.2), 0 for none.
    card_letter: u8,

// src/device/build.zig
pub const Refusal = struct {
    code: core.diag.Code = .unknown_parameter,
    batch: u32 = 0,
    instance: u32 = 0,
    write: u32 = no_write,
    /// The `Design.models` row refused, or `no_model`; when set, `batch`
    /// and `instance` are not read and `write` counts from `Model.writes.start`.
    model: u32 = no_model,
};
pub const no_model: u32 = std.math.maxInt(u32);
```

Notes on the surface:
- `typeWrite` repeats `binder.polarityWrite`'s six lines over `anytype`. It returns the one declared `TypeWrite`,
  which the reference test compares field by field with `descriptor.Write`.
- **[measure]** whether `Fake` can import `descriptor.Polarity` without the device module entering `elab_tests`. If
  it can, use it.

## 5. SIMD

No new lane axis.
- Model key rows are `Key`s. `numbers.values` evaluates them per template over its frames with
  `eval(x, W, stack, n_slots, key, out[0..n])`, on the lanes it already runs (`W == 1` is the oracle, E6a's probe).
- The pick and the memo are scalar walks.
- The bin test is four compares per candidate, and the result is the last match. Phase 2 measures it (section 14).

## 6. Tests and their oracles

Every RED line is a mutation phase 2 applies, and the test that must fail on it.

### Constants for every hand derivation

- `vt = 1.38064852e-23 · 300.15 / 1.6021766208e-19 = 0.0258649170071575 V`, the constants of diode.va:191 and
  gummel_poon.va:248.
- `$temperature = 300.15 K` and `tnom = 27 °C`, so `ratio = 1`: `is_t = is`, `bf_t = bf`, `kpt = kp`.
- `gmin = 1e-12 S` (numerics.zig:121).
- Python solved each equation by bisection to 1e-15. No simulator ran.

### Step 2: `src/device/tests/build.zig` (heavy, `utest device`): five tests

1. **"build binds a model row under each instance and rebinds on a change"**
   - A diode batch on models `[0, 1, 0]`, `is` 1e-14 and 2e-14.
   - Expected: each instance's Model `is` reads 1e-14, 2e-14, 1e-14.
   - Oracle: by hand.
   - RED: no rebind. Instance 1 reads 1e-14.
2. **"a model value is refused at the model"**
   - Model 0 `is=-1`, on one instance.
   - Expected: `Refused` with `Refusal{.code = .out_of_range, .model = 0, .write = 0}`.
   - Oracle: diode.va:59, `is from (0:inf)`.
   - RED: bind the model's writes as the instance's. `model == no_model`.
3. **"a three-pin bjt binds with its substrate at ground"**
   - Pins `c b e`, then `.none`.
   - Expected: `nodes[3] == GROUND`.
   - Oracle: the guide's port table.
   - RED: `pins_required` 4 on gummel_poon. The result is `Refused` with `.port_count` (`refusalOf` maps
     `too_few_pins`, build.zig:420).
4. **"a mutual inductance reads its modelled inductor's l"**
   - Design A:
     - L1 on model 0 (`l=1e-6`, `tc1=0.01`);
     - L2 with instance `l=4e-6`;
     - kinduc K1 `k=0.5` over (L1, L2).
   - Design B: the same, with `l=1e-6 tc1=0.01` on L1's instance and no model.
   - Expected:
     - K1's Instance bytes equal in A and B;
     - its coupling `0.5·sqrt(1e-6·4e-6) = 1e-6`;
     - its `l1tc1` 0.01.
   - Oracle: a metamorphic pair, plus the hand value.
   - RED: `couple` ignores model writes. A's coupling becomes `0.5·sqrt(1e-9·4e-6) = 3.162e-8`.
5. **"build frees its base blob when an allocation fails"**
   - `std.testing.FailingAllocator` on `scratch`, at each index in turn, over test 1's Design.
   - Expected: `OutOfMemory`, no leak (`testing.allocator`), and every `node_rows` entry `no_row`.
   - Oracle: the leak check.
   - RED: drop `defer scratch.free(base)`. A leak.

### Step 2: `src/frontend/tests/build_agree.zig` (heavy, `frontend-Jobs`): two pairs

- `models_bjt`: `docs/examples/bjt_bias.sp` cut to `.op`, against a hand Design with one model row (`type` +1, is, bf,
  vaf) and Q1 on three pins.
- `models_mos`: `cmos_inverter.sp` cut to `.op`, against two hand model rows (`type` +1 and −1).
- Oracle: the legacy path, every Model and Instance byte (build_agree.zig:162).
- RED: the hand pch model's `type` written as +1 (the effect of a wrong `typeWrite`). `models_mos` differs at M2's
  `type` byte (review finding 6).

### Step 3: `src/frontend/elab/models_test.zig` (new, light, `elab_tests.zig`)

`testing.fakes` gains six rows after E6b-2's last:

| Row | Family | Pins shown / required | Polarity (param) | Keys | `card_m` | `card_letter` |
|---|---|---|---|---|---|---|
| `fdiode` | `diode` | 2 / 2 | none | `is n m mfactor off level` | `m` | `d` |
| `fbjt` | `gummel_poon` | 4 / 3 | `bjt` (`type`) | `type is bf vaf m` | none | `q` |
| `fmos` | `mos1` | 4 / 4 | `np` (`type`) | `type vto kp l w nf ad as m` | none | `m` |
| `fhfet` | `hfet1` | 3 / 3 | `np` (`type`) | `type m mfactor` | `m` | `z` |
| `fvar` | `mosvar` | 3 / 3 | none | `type typep` | none | 0 |
| `find` | `inductor` | 2 / 2 | none | `l tc1 m` | none | `l` |

Expected diags are written `code@stmt:arg`. Every deck has an instance naming each model, because problems are
reported on use.

1. **"a .model row writes its type and keys in order"**
   - Deck: `.model q gummel_poon type=pnp is=2e-15 bf=50`, `Q1 (c b e) q`.
   - Expected:
     - `models.len == 1`, with writes `(type, −1), (is, 2e-15), (bf, 50)`;
     - Q1 on model 0, pins `c b e` then `.none`.
   - Oracle: the guide; binder.zig:129.
   - RED: `typeWrite` gives +1 for `pnp`.
2. **"type, level and family codes; numeric type passes on a family with no polarity"**
   - One deck per row:

     | Deck line | Expected |
     |---|---|
     | `.model q gummel_poon is=1` | `missing_key@{q}:type` |
     | `.model q gummel_poon type=n` | `unknown_family@{q}:n` |
     | `.model q gummel_poon type=-1` | `unknown_family@{q}:-1` |
     | `.model d diode type=n` | `unknown_parameter@{d}:type` |
     | `.model q gummel_poon type=npn level=1` | `retired@{q}:level` |
     | `.model d diode level=3` | writes `(level, 3)` |
     | `.model v mosvar type=-1 typep=1` | writes `(type, −1), (typep, 1)` |
     | `.model x nosuch` | `unknown_family@{x}:nosuch` |
     | `.model lt ltra r=0.1` | `not_expressible@{lt}:ltra` |

   - Oracle: lang/model.zig:95-126, the guide's family table (mosvar, r3_cmc), and diode.va:83.
   - RED:
     - (a) drop the `missing_key` branch. Row 1 has no diag.
     - (b) refuse `type` on every family with no polarity. The mosvar row is refused.
3. **"an unused model is never reported or made"**
   - Deck: `.model q gummel_poon is=1` (no type), `.model z nosuch`, `.model d diode is=1e-14 vgs_max=5`, `D1 (a 0) d`.
   - Expected:
     - no diag;
     - `models.len == 1`, with writes `(is, 1e-14)`: `vgs_max` is not written.
   - Oracle: the legacy `boundCard` on first use, `read_by_builder`, and lead decision 9.
   - RED: report model diags at compile. Then `missing_key@{q}:type` appears.
4. **"typeWrite agrees with polarityWrite on every catalog row"** (in `build_agree.zig`, which sees the catalog)
   - For each row and each lowercase word of `{n, p, npn, pnp, x}`, the fields are equal, and null is null.
   - Oracle: a reference implementation.
   - RED: `{npn, pnp}` for `np` rows. The mos1 row fails.
5. **"an instance's m is the multiplier, never a grading or a knee"**
   - Deck: `D1 (a 0) d m=2`, `N1 (a b 0) h m=3`, `Q1 (a b 0) q m=4`. The models are `d`, `h` (`type=n`) and `q`
     (`type=npn`).
   - Expected: D1 `(mfactor, 2)` and no `m`; N1 `(mfactor, 3)`; Q1 `(m, 4)`.
   - Oracle: net_devices.zig:203-208 and the guide.
   - RED: the old key rule. D1 writes `(m, 2)`.
6. **"a modelled device takes the product above it"**
   - Deck: `.subckt cell a` holding `D1 (a 0) d`, `Q1 (a a 0) q` and `M1 (a a 0 0) n w=1u l=1u`; then
     `X1 (p) cell m=3`. The models are test 5's, plus `.model n mos1 type=n`.
   - Expected: D1 `(mfactor, 3)`, Q1 `(m, 3)`, M1 `(m, 3)`.
   - Oracle: README decision 9.
   - RED: `takesProduct(.modelled) = false`. No multiplier write.
7. **"the multiplier on a .model is refused; a diode's grading m is written"**
   - Deck: `.model q gummel_poon type=npn m=2` and `.model d diode m=0.4`, each used.
   - Expected: `unknown_parameter@{q}:m`, and `d` writes `(m, 0.4)`.
   - Oracle: lead decision 3.
   - RED: drop the check. q writes `(m, 2)`.
8. **"a local model is one variant per distinct value set"**
   - Deck: `.subckt cell a is_p=1e-14` holding `.model dl diode is=is_p` and `D1 (a 0) dl`; then `X1 (p) cell`,
     `X2 (q) cell is_p=1e-15`, `X3 (r) cell is_p=1e-14`.
   - Expected:
     - `models.len == 2`: `(is, 1e-14)` and `(is, 1e-15)`;
     - the column `{0, 1, 0}`;
     - both named `dl`.
   - Oracle: reader_models.zig `localRow` and `readModel`.
   - RED:
     - (a) `Ctx.eql` compares `row` only. The column becomes `{0, 0, 0}`.
     - (b) no memo. `models.len` becomes 3.
   - Second test, "a hash collision never merges two variants": `pickWith` over a context whose `hash` returns 0.
     - Expected: `{0, 1, 0}` exactly.
     - RED: `eql` returns true. `{0, 0, 0}`.
9. **"elaborating models frees everything when an allocation fails"**
   - `std.testing.checkAllAllocationFailures` over `elaborate`. The deck has a top-level model, a local model in two
     variants, and (from step 5) two bins.
   - Oracle: the allocator check, as expand_test.zig:428.
   - RED: drop the memo's `errdefer` in `variants.pick`. A leak.

### Step 3: the KNOWN GAP (E7) rows go

- `template_test.zig:526`: `M1 (a a 0 0) nch` with `.model nch mos1 type=n` compiles, `tiers == .{0, 1, 0}`.
  Without the model it stays `unknown_master`, and moves to its own row.
- `template_test.zig:706`: the include_lib string loses `0:unknown_master@{D1}:dlib`. I1, R1 and R2 stay (the table
  `fakes[1..]` has no resistor or isource; step 0 confirms against E6b-2's rows).
- `root_test.zig:31`: the comment goes, and the include_lib code list is `&.{}`.
- Oracle: `include_lib.esp` and `models.esp.lib` section `slow`.
- RED: `models.master` returns null. The rows return.

### Step 4: `elab_agree.zig` (heavy, `frontend-Jobs`): five pairs

Each pair compares `prepare` + `build` of the legacy twin with `prepareLanguage`, by `expectSameCircuit` and
`expectSame(core.Deck)`, `card_models` included.

| Pair | `.esp` | Legacy twin |
|---|---|---|
| `diode_op` | diode_iv, `.dc` cut, `V1 dc=0.7` | `diode_iv.sp`, the same cut |
| `bjt_bias_op` | bjt_bias, `.dc` cut | `bjt_bias.sp`, the same cut |
| `cmos_op` | cmos_inverter, `.dc` and `.meas` cut, `.tran` kept | `cmos_inverter.sp`, the same cut |
| `include_lib` | as is | `include_lib.sp` |
| `local_model` | test 8's deck under `.op`, each `X` fed `1mA` | the same in SPICE, `.model` in the `.subckt` |

- Oracle: the legacy path.
- RED:
  - (a) `typeWrite` maps `p` to +1. `cmos_op` differs at M2's `type` byte.
  - (b) publish leaves `card_models` empty. Every pair differs.
  - (c) a local model named `x1.dl`. `local_model` differs at `card_models` (review finding 25).

### Step 4: `lang_deck.zig` (heavy, `tests-espice`): six tests

Each runs `.op` on the language path with `.option reltol=1e-9 abstol=1e-15 vntol=1e-12`.

Tolerances:
- Newton's last correction is below `vntol + reltol·|V|`, and after a quadratic step the error left is of the order of
  its square. Relative 1e-7 is the floor.
- Each stated tolerance is at least 10× the largest term its own derivation neglects.

1. **"one diode at 1 mA"**
   - Deck: `I1 (0 a) isource dc=1mA`, `D1 (a 0) d`, `.model d diode is=1e-14 n=1`.
   - Derivation: `1e-3 = 1e-14·(e^{V/vt} − 1) + gmin·V`.
     - `rs = 0` collapses `ai` (diode.va:488); `cjo = 0`.
     - `V = 0.6551178956376`. Without the shunt, `vt·ln(1e11 + 1) = 0.655117895655`.
   - Expected: `v(a) = 0.6551178956`, relative 1e-7.
   - RED: `n` written as 1.1. Then `v(a) = 0.7206296852`.
2. **"m=2 is two parallel copies"**
   - Deck: as 1, with `D1 ... m=2`.
   - Derivation: the host scales every row by `$mfactor`, gmin included:
     `2·(1e-14·(e^{V/vt} − 1) + gmin·V) = 1e-3`, so `V = 0.6371897013229`. That is test 1 less
     `vt·ln 2 = 0.017928194299`, to 3e-11.
   - Expected: `v(a) = 0.6371897013`, relative 1e-7.
   - RED: the old key rule writes the grading (diode.va:69 `from (0:inf)`, so it binds). `v(a)` stays 0.65512,
     because `cjo = 0` makes the grading inert at the OP.
3. **"include_lib at its slow corner"**
   - Derivation: `1e-3 = 5e-15·(e^{V/(1.1·vt)} − 1) + gmin·V + V/20000`.
     - `v(a) = 0.7392790926`;
     - `v(mid) = 0.3696395463`;
     - the diode carries 0.963036045 mA.
   - Expected: `v(a)` and `v(mid)`, relative 1e-7.
   - RED: section `typ`. Then `v(a) = 0.6542576308`.
4. **"bjt_bias by Gummel-Poon"**
   - Inputs (gummel_poon.va:395-456):
     - `VBE = 0.7`, `RC = 1k`, `VCC = 5`; `IS = 1e-15`, `BF = 150`, `VAF = 80`;
     - defaults: `BR = 1`, `IKF = 0` (so `qb = q1`), `VAR = 0`, `ise = isc = 0`.
   - Equations:
     - `cbe = IS·(e^{VBE/vt} − 1) = 5.670346771e-4`;
     - `cbc` takes `pnj`'s cubic tail at `vbc ≈ −3.7 < −3vt` (gummel_poon.va:180-182): `≈ −1.0e-15 A`;
     - `q1 = 1/(1 − VBC/VAF)`;
     - `Ic = (cbe − cbc)/qb − cbc/BR − gmin·VBC`, plus the substrate shunt `gmin·v(c)` (gummel_poon.va:401, `s`
       grounded);
     - `v(c) = VCC − RC·Ic`.
   - Solved: `v(c) = 4.406692525`, `Ic = 5.93307475e-4`, `i(vb) = −3.780228173e-6`.
   - Expected: `v(c)` and `i(vb)`, relative 1e-7.
   - RED: `type=npn` written −1. Then the BC junction conducts reverse-active, `v(c) = 1.4298` (the review's solution).
5. **"cmos_inverter at mid-swing, both polarities by the square law"**
   - Deck: VIN `dc=0.9`; `.dc`, `.tran` and `.meas` cut.
   - Equations (mos1.va:237-346):
     - `ld = 0`, so `leff = l`;
     - `von = vto`: at `vbs = 0`, `T = tnom`, `vbit = vto − type·γ√φ` and `von = type·vbit + γ√φ` cancel;
     - `β1 = 200e-6·1e-6/180e-9 = 1.1111e-3`, `β2 = 80e-6·2e-6/180e-9 = 8.8889e-4`;
     - M1 linear: `Id = β1(1 + 0.05Vo)·Vo·(0.45 − Vo/2)`;
     - M2 saturated: `Id = ½β2(1 + 0.05(1.8 − Vo))·0.45²`.
   - Solved, with each bulk junction's gmin (mos1 `jcur`): `Vo = 0.275307707688`. Without the junctions it is
     0.275307701625.
   - Expected: `v(out) = 0.2753077077`, relative 1e-7.
   - A second deck, VIN `dc=0`: `v(out) = 1.7999999985`, absolute 1e-10 (15× below the 1.5e-9 leakage term it checks). That is the leakage `gmin·1.8 + is` through
     M2's linear `1/(β2·1.35) ≈ 833 Ω`.
   - RED: `p` written +1. Then `v(out) = 1.2086` (the review's solution: M2 is a depletion NMOS in reverse, its bulk
     junction forward).
6. **"m=k is k parallel copies"** (metamorphic, model-free)
   - MOS deck: `VD (d 0) dc=1`, `VG (g 0) dc=1`, `M1 (d g 0 0) n w=1u l=1u`, `.model n mos1 type=n kp=1e-4 vto=0.5`.
     - The `m=1` deck writes **no `m`**. The other writes `m=3`.
     - mos1 puts an unscaled gmin on each bulk junction (mos1.va:107-115, 285-286), and `isatd` carries `m`.
     - So `−i(vd)(3) − gmin·VD = 3·(−i(vd)(1) − gmin·VD)` holds exactly. Relative 1e-7, the solve's floor.
     - For the record, `−i(vd)(1) = 1.25e-5 + 1e-14 + 1e-12`.
   - BJT deck: `VC (c 0) dc=5`, `VB (b 0) dc=0.7`, `Q1 (c b 0) qnpn`, qnpn as in bjt_bias.
     - There is no RC, so the bias does not move with `m`.
     - gummel_poon scales every gmin by `m` (gummel_poon.va:396-401), so `i(vc)(3) = 3·i(vc)(1)`, relative 1e-7.
   - Oracle: the guide ("`m=` is m parallel copies").
   - RED: `multiplierOf(mos1)` returns `resolve("w")`. The `m=1` deck writes no `m` and is unchanged. The `m=3` deck
     writes `w=3` (or keeps `w=1u` if written later), so the ratio is about 3e6 or 1, not 3.

### Step 5 (E7a-2): `models_test.zig`: four tests

10. **"a bin is chosen by l and w, with the legacy's slack, the last declared winning"**
    - Bins:
      - `nch.1 mos1 type=n lmin=0 lmax=1u wmin=0 wmax=10u kp=1e-4`;
      - `nch.2 mos1 type=n lmin=1u lmax=10u wmin=0 wmax=10u kp=2e-4`.
    - Deck A, M1 to M3 `(d g 0 0) nch w=1u`:

      | Instance | `l` | Picks | Why |
      |---|---|---|---|
      | M1 | 0.5u | `nch.1` | inside bin 1 |
      | M2 | 1u | `nch.2` | both hold, and the last declared wins |
      | M3 | 10u + 0.5n | `nch.2` | `|L − lmax| < 1e-9` |

      - Expected: the column `{0, 1, 1}`, names `nch.1` and `nch.2`, and no `lmin`..`wmax` write.
    - Deck B, `M4 ... l=10u+2n`: `bin_not_found@{M4}:nch` (its own deck; review finding 23).
    - Oracle: netlist_view.zig:296-298 and reader_finish.zig:131-137.
    - RED:
      - (a) drop the slack. M3 is `bin_not_found`.
      - (b) the first bin that holds wins. M2 picks `nch.1`.
11. **"scale scales the geometry; the bins see the scaled values"**
    - Deck: test 10's bins, `.option scale=1e-6 wnflag=1`, `M1 (d g 0 0) nch l=0.5 w=12 nf=2 ad=4 as=4`.
    - Expected:
      - M1 writes `l = 0.5e-6`, `w = 12e-6`, `ad = as = 4e-12`;
      - `W = 6e-6`, so `nch.1`.
    - Without `wnflag`, `W = 12e-6 > 10u`, so `bin_not_found` (a second deck).
    - Oracle: reader_finish.zig:94-118.
    - RED:
      - (a) `ad` scaled by `scale`. `ad = 4e-6`.
      - (b) `declare` ignores `scale`. No bin holds.
12. **"local bins fall through to the global model; a non-MOS x.N is no bin"**
    - Deck A:
      - `.subckt cell a` holding `.model nch.1 mos1 type=n lmin=0 lmax=1u wmin=0 wmax=10u` and
        `M1 (a a 0 0) nch l=5u w=1u`;
      - a top-level `.model nch mos1 type=n`;
      - `X1 (p) cell`.
      - Expected: M1 takes the top-level `nch`.
    - Deck B: `.model d.1 diode is=1e-14`, `D1 (a 0) d.1`. Expected: written, no `missing_key`.
    - Oracle: reader_models.zig:128-160 (`picked orelse model_ids.get(name)`, `letter != 'm'`).
    - RED:
      - (a) no fallback. Deck A is `bin_not_found`.
      - (b) bins on every row. Deck B is `missing_key@{d.1}:lmin`.
13. **"a binned instance without l, with a live l, or a bin missing a bound"**

    | Case | Expected |
    |---|---|
    | `M1 (d g 0 0) nch w=1u` | `bin_not_found@{M1}:nch` |
    | `.dc lx=...` and `M1 ... l=lx` | `not_expressible@{M1}` |
    | a bin missing `wmax` | `missing_key@{nch.2}:wmax` |

    - Oracle: 2.3, and decisions 6 and 7.
    - RED: a missing `l` read as 0. Case 1 picks `nch.1`.

### Step 6 (E7a-2): elab_agree, two pairs; lang_deck, one test

- **`bins`** (elab_agree): test 10's deck A under `.op`, against the SPICE twin (`.model nch.1 nmos level=1 ...`,
  `M1 d g 0 0 nch w=1u l=0.5u`).
  - RED: the first holding bin. M2's `kp` differs.
- **`scale_wnflag`** (elab_agree): `.option scale=1e-6 wnflag=1` and test 11's M1, against the same `.option` and
  card in SPICE.
  - RED: no geometry scaling. M1's Instance `l` differs (review finding 1).
- **lang_deck 7, "scale scales the channel: a hand drain current"**
  - Deck: `.option scale=1e-6`, `VD (d 0) dc=1`, `VG (g 0) dc=1`, `M1 (d g 0 0) n w=2 l=1`,
    `.model n mos1 type=n kp=1e-4 vto=0.5 ld=0.1u`.
  - Derivation:
    - `l = 1e-6`, `w = 2e-6`;
    - `leff = 1e-6 − 2·0.1e-6 = 0.8e-6` (mos1.va:237; the model's `ld`, unscaled);
    - `β = 1e-4·2e-6/0.8e-6 = 2.5e-4`;
    - saturated (`vgst = 0.5 ≤ vds = 1`, `λ = 0`): `Id = ½·2.5e-4·0.25 = 3.125e-5`;
    - the drain junction adds `is + gmin = 1.01e-12` (3.2e-8 relative).
  - Expected: `i(vd) = −3.125e-5`, relative 1e-6 (10× the neglected junction).
  - RED: geometry unscaled. Then `leff = 1 − 2e-7`, `β = 2.00000004e-4`, and `i(vd) = −2.5e-5`.

## 7. Steps

### Step 0: gates

1. `git log --oneline -1` shows E6c and E6b-2 both landed. Record it.
2. Check each section 12 fact: "same", or its new line. In particular:
   - `template.zig`'s count (≈ 499), with `Compiler` and `report` pub;
   - the seven writers' 122 code lines;
   - E6b-2's fake rows;
   - the `takesProduct` arms;
   - how a live instance key is refused (decision 6 mirrors it);
   - Jobs.zig's `.mult`;
   - the `card_letter == 'm'` rows (2.2).
3. `$Q test file src/frontend/elab_tests.zig` and `$Q test core`: the base counts.
4. Stop if `template.zig` is over 500 code lines, or `Compiler` is not pub.

### Step 1 (E7a-1): settings out of template.zig (pure move)

Move the seven functions of section 4, verbatim.

```sh
$Q fmt src/frontend/elab/settings.zig src/frontend/elab/template.zig ; $Q style src/frontend/elab/settings.zig src/frontend/elab/template.zig
$Q test file src/frontend/elab_tests.zig
$Q check frontend-Jobs
```

- Expected: elab_tests at base; `template.zig` ≈ 377 and `settings.zig` ≈ 130 code lines (record `loc`).
- Probe: `settings.source` swaps the `ac` and `acphase` slots. sources_test fails.

Subject: `elab: the settings writers move out of template.zig (pure move)`

```
template.zig was at its 500-line ceiling after E6b-2. The seven writers
of a source's and a filter's settings move, unchanged but for pub and
their receiver, to settings.zig, as E6c moved the values into numbers.zig.
No behaviour changes; the elaborator tests are the oracle.
```

### Step 2 (E7a-1): the device side binds models

- `select.zig`: `pins_required` (2.6).
- `descriptor.zig`: `card_letter`.
- `build.zig`:
  - the `base` blob and its rebind;
  - `Refusal.model`;
  - `couple` reads model writes;
  - the entry assert loses `models.len == 0`.
- Tests: device 1-5; build_agree `models_bjt` and `models_mos`.

```sh
$Q fmt src/device/select.zig src/device/catalog/descriptor.zig src/device/build.zig src/device/tests/build.zig src/frontend/tests/build_agree.zig
$Q style src/device/select.zig src/device/catalog/descriptor.zig src/device/build.zig
$Q check device ; $Q utest device
$Q check frontend-Jobs ; $Q utest frontend-Jobs
```

- Expected: device base + 5; frontend-Jobs base + 2. Then the step 2 probes, once.

Subject: `device: build binds model rows, a coupled inductor's included; BJT and MOSFET optional pins`

```
device.build binds each instance over a copy of its model, rebinding only
when the model changes, and names the model row when the binder refuses
it. A mutual inductance takes a winding's l, tnom, temp and tc from its
inductor's model when the instance writes none, so a modelled inductor
couples with its own inductance, not the 1 nH default. select.zig sets
pins_required from the guide's port table; a pin left out is ground.
Oracle: the legacy path (build_agree) and by hand.
```

### Step 3 (E7a-1): the elaborator reads models

- New:
  - `models.zig`, without the bins index and without tiers 0 and 2;
  - `variants.zig`, the exact tier only, with no scaling;
  - `models_test.zig`, tests 1-3 and 5-9 (test 4 goes in `build_agree.zig`).
- Edits:

  | File | Change | Lines |
  |---|---|---|
  | `template.zig` | `instance()` asks `models.master`; the top level and each body call `models.compile`; `key()` maps `m` to `multiplierOf` | +18 |
  | `expand.zig` | `mult_ord`, `takesProduct(.modelled)`, `model_values` in `size`, `variants.pick` after `numbers.values` | +30 |
  | `numbers.zig` | used models' keys | +12 |
  | `root.zig` | `model_stmts` | +4 |
  | `publish.zig` | `card_models` from `Batch.model` | +12 |
  | `Jobs.zig` | the model refusal report; `.mult = multiplierOf` | +10 |
  | `sources.zig` | the assert | +3 |
  | `elab.zig` | export `models` | +1 |
  | `testing.zig` | fields and rows (test code) | — |

- The KNOWN GAP rows go.

```sh
$Q fmt src/frontend/elab/*.zig src/frontend/Jobs.zig src/frontend/tests/build_agree.zig ; $Q style src/frontend/elab/*.zig src/frontend/Jobs.zig
$Q test file src/frontend/elab_tests.zig
$Q check frontend-Jobs ; $Q utest frontend-Jobs
```

- Expected: elab_tests base + 9, plus the changed `template_test` and `root_test` rows; frontend-Jobs base + 3.

Subject: `elab: .model rows and local variants; an instance's m is its multiplier`

```
A .model becomes a Design.models row on its first use: its family's
device row, type= as its polarity write, its keys as number writes, the
bin bounds and SOA limits kept for the frontend and written only to a
device that declares them (bsim4, r2_cmc, r3_cmc), as the legacy binds
them. A model nobody uses is neither refused nor bound, as the legacy
reader. A model in a
subcircuit body is evaluated per instance of it, equal value sets
sharing one row. An instance's m goes to its device's multiplier at all
three sites: mfactor where m is a diode's grading or an HFET's knee;
every modelled device takes the product of the X multipliers above it.
The KNOWN GAP (E7) rows go. Oracle: by hand from the guide and the
legacy reader's rules (models_test).
```

### Step 4 (E7a-1): end to end, the guide, the plan

- `elab_agree`: five pairs. `lang_deck`: tests 1-6.
- `language.md`:
  - "Models":
    - the `level=` exception (diode 1/3, mesa 2/3/4);
    - numeric `type` on mosvar and r3_cmc;
    - `m` refused on a `.model`;
    - the families not yet elaborated, with their sections;
    - "a model no instance uses is not checked".
  - "Instances": the diode's `tj` and VDMOS's `tj tc` pins leave the port table (lead decision 8; no row has them).
- `diagnostics.md`: `not_expressible` on a later family and on a string or live model value; `missing_key:type`.
- `CHANGELOGS.md`: one line per user-visible change, each citing its issue (the lead names the issues).
- `TODO.md` Part A, these lines verbatim:
  - `- E9/E10: the golden.sh hash pairs of diode_iv, bjt_bias (.dc, E9) and cmos_inverter (.dc E9, .meas E10), moved from E7a (lead decision 1).`
  - `- Options counted as read but unread: gshunt, cshunt, rshunt, seed, sampling_method, search, soalimits, vpi. Read each in its section or refuse it (found in E7a).`
  - `- A reader of Design writes (.sens, .mc) reads a model's writes after the instance's, as build.couple does (E7a).`
- `E-elaborator-plan.md` part 4:
  - E7's line gains "split E7a-1, E7a-2, E7b (E7-models.md)";
  - E9's and E10's lines gain "and the twin hashes moved from E7a".

```sh
$Q fmt src/frontend/tests/elab_agree.zig src/tests/lang_deck.zig ; $Q style src/frontend/tests/elab_agree.zig src/tests/lang_deck.zig
$Q check frontend-Jobs ; $Q check tests-espice
$Q utest frontend-Jobs
$Q utest tests-espice
```

- Expected: frontend-Jobs base + 3 + 5; tests-espice base + 6.

Subject: `tests: models against the legacy path, and operating points by hand`

```
elab_agree: diode_iv, bjt_bias and cmos_inverter cut to their operating
points, include_lib and a subcircuit-local model prepare as their legacy
twins, every bound field and deck field, card_models included. lang_deck:
a diode at 1 mA (0.6551179 V) and with m=2 (vt ln 2 lower), include_lib's
slow corner (0.7392791 V), bjt_bias by Gummel-Poon (v(c) 4.4066925 V),
the inverter at mid-swing (0.2753077 V), each derived by hand, and m=3
drawing three times m=1's current. The twin hashes move to E9 and E10.
```

### Step 5 (E7a-2): bins and scale

- `models.zig`: the bins index, tiers 0 and 2, and the bound check (+50).
- `variants.zig`: geometry scaling, the tiered pick, `binHolds` (+90).
- `declare.zig`: `scale` and `wnflag` (+14).
- `root.zig`: the read rule (+4).
- `models_test.zig`: tests 10-13; test 9's deck gains two bins.
- Commands: step 3's, plus a single `$Q check frontend-Jobs`.
- Expected: elab_tests base + 4.

Subject: `elab: model bins and .option scale, as the legacy M card`

```
On a MOSFET (the legacy M card), .option scale multiplies the instance's
l w pd ps sa sb sd, and ad as by its square; the bin is then the last
declared base.N whose bounds hold l and w (w per finger with wnflag),
each within the legacy's open 1e-9 slack. A subcircuit's bins that hold
nothing fall through to the global model, then the global bins. Oracle:
reader_finish.zig modelBins and netlist_view.zig binHolds, by hand.
```

### Step 6 (E7a-2): bins end to end

- elab_agree: `bins` and `scale_wnflag`. lang_deck: test 7.
- `language.md`:
  - "Models": the bin sentences: the M-card families, the slack, the last declared wins, all four bounds, `l` and `w`
    required, the fall-through.
  - "Options": `scale` becomes "the factor on a MOSFET's l, w, pd, ps, sa, sb, sd (and its square on ad, as), and so
    on its bin" (lead decision 4).
- `diagnostics.md`: `bin_not_found` (5014), and `missing_key` on a bin.
- `CHANGELOGS.md`.
- Commands: step 4's.
- Expected: frontend-Jobs base + 2; tests-espice base + 1.

Subject: `tests: bins and scale against the legacy path, and a scaled channel by hand`

### Totals (projected production lines; tests not counted)

| File | E7a-1 | E7a-2 |
|---|---|---|
| `elab/settings.zig` (new, moved) | 122 moved | |
| `elab/template.zig` (≈ 499 → 377 → 395) | +18 | |
| `device/select.zig`, `descriptor.zig` | +18, +8 | |
| `device/build.zig` (≈ 388 → ≈ 426) | +38 | |
| `elab/models.zig` (new) | ≈ 220 | +50 (≈ 270) |
| `elab/variants.zig` (new) | ≈ 115 | +90 (≈ 205) |
| `expand` +30, `numbers` +12, `root` +4/+4, `publish` +12, `Jobs` +10, `sources` +3, `elab` +1, `declare` +14 | +72 | +18 |
| **Total** | **≈ 489 new** (+122 moved) | **≈ 158** |

- Each part is under 600 lines, and every file stays under 500 code lines.
- Tests (*projected*):
  - E7a-1: models_test ≈ 300, device tests +130, build_agree +80, elab_agree +90, lang_deck +90;
  - E7a-2: models_test +140, elab_agree +40, lang_deck +15.

## 8. What E7a must NOT do

- Read a file, a string value or a list value. These are refused with `not_expressible`, never asserted.
- Assert on any input a deck can reach. Every rule of sections 2.1-2.3 is a coded refusal at a statement. The asserts
  are the elaborator-to-build contracts of 2.7 only.
- Report or bind a model no instance uses.
- Write a reserved key, or a `.model`'s multiplier, to a device.
- Change `models/*.va`, the legacy reader, the binder's rules, `core/design.zig` or any diagnostic code.

## 9. Integration, and facts only a run settles

- `Design.models` is in pick order. No compared field holds a model id: `expectSameCircuit` compares bytes per
  instance, and `card_models` compares by name.
- **[measure]** `utest device` timing with model rows, against the base.
- `NotElaborated` still fires for `.dc` (E9), `.meas` (E10) and `.hdl` (E7b). That is why the twins are cut copies.

## 10. Decisions taken here

1. **Split.** E7a-1 is models; E7a-2 is bins and scale; E7b is modules and text values.
2. **Product.** Every modelled device with a multiplier takes it (lead decision 2).
3. **`m=` on a `.model`** that is the multiplier is `unknown_parameter` (lead decision 3).
4. **One spine.** Every model value goes through `numbers.eval`; the top level is a one-frame template.
5. **`tol(...)` writes its nominal.** That is right outside `.monte`, and a `.monte` deck is unread until E12.
6. **Live model values and live bin geometry** are `not_expressible`. Rebinding is E11's (lead decision 5).
7. **A bin candidate needs all four bounds** (`missing_key`), reported on the set's first use. The legacy skips such a
   bin silently: a wrong bin with no message.
8. **A model is checked on first use**, as in the legacy.
   - A PDK library's unused models never refuse a deck.
   - The cost: a typo in an unused model is never reported. That moves no number.
9. **SOA limits are inert reserved keys** until E10 (lead decision 9, argued in 2.1). Amended: a reserved key a
   device declares is also written to it, as the legacy binds it (decision 15); no device declares an SOA limit.
10. **`scale` scales a MOSFET's geometry, and so its bin**, as the legacy and ngspice do (lead decision 4).
11. **The guide's families with no row are `not_expressible`, not supported in E7a.**
    - `cpl`, `sparam` and `wline` need list and string values.
    - `urc` is a legacy expansion into a ladder, not a row.
    - `ltra` has a row but no family, and its state is untested on this path.
    - `opt` and `mosra` are read by analyses that are themselves unread.
    - The guide keeps them, since it describes the language. `diagnostics.md` names the owner of each.
12. **Bins on M-card rows only** (`card_letter == 'm'`), as in the legacy.
13. **The legacy's open slack**, verbatim.
14. **Local bins fall through** to the global exact model, then the global bins, as in the legacy.
15. **Reserved bounds are written where the device declares them** (bsim4va.va:748-763, r2_cmc.va:760-771), as the
    legacy binds them (net_cards.zig:86-89); never on any other row. Amended in phase 2 by the lead: the original
    "never written on any model" rested on a false fact (section 14, "Stop"). Decision 9 is amended to match.

## 11. Lead answers, and the translator

The lead's final decisions on revision 1's questions:

| # | Decision | Where it lands |
|---|---|---|
| 1 | The twin hashes go to E9/E10 | step 4's TODO and plan lines |
| 2 | Every modelled multiplier takes the product, and Jobs.zig:271 is fixed | 2.5 |
| 3 | `m=` on a `.model` multiplier is refused | 2.1 |
| 4 | `scale` scales geometry (reversed by review finding 1) | 2.3, test 11, lang_deck 7 |
| 5 | Swept model values are refused; rebinding is E11's | 2.1, 2.3 |
| 6 | The 8 unread options become a TODO item | step 4 |
| 7 | A subcircuit's model reports its own name | 2.4 and the `local_model` pair |
| 8 | The guide drops the diode `tj` and VDMOS `tj tc` | step 4 |
| 9 | SOA keys are E10's and accepted inert | 2.1 |
| 10 | No per-instance `wnflag` | 2.2 |

No question is open.

### For the translator (SPRack)

24. **`LEVEL=` translates to the family name**, except where `level` selects physics within one family. A diode's
    `LEVEL=3` and a MESA's `LEVEL=3`/`4` stay `level=` on `diode`/`mesa` (diode.va:83, mesa.va:75). Dropping them
    would run level 1 or 2: a wrong number.
25. **An `M` or `Q` card's `m=` stays on the instance.** On a model card:
    - a MOSFET's or BJT's `m=` is dropped with a warning, as the legacy drops it (`read_by_builder`);
    - **a VDMOS model card's `m` is the grading: it becomes `mj=`**, never dropped (net_devices.zig:416-418);
    - on a diode, HFET or MESA it stays `m=` (the grading or the knee).
26. **Bins `name.N` and `.option scale` translate unchanged**: E7a-2 scales as the legacy does. A bin whose bounds
    the legacy skipped (non-numeric or missing) gets numeric bounds, or goes.

## 12. Facts relied on (81c4e0f plus E6c's staged files; recheck when E6c and E6b-2 land)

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
| src/frontend/Netlist/reader_finish.zig | 897b409e7491 | 144 |
| src/frontend/Netlist/card_table.zig | a577ab9850d1 | 219 |
| src/frontend/Netlist/netlist_view.zig | 23d55cf3e60e | 331 |
| src/frontend/Circuit/net_cards.zig | 2082918e6e35 | 424 |
| src/frontend/Circuit/net_devices.zig | 2f89322556df | 627 |
| models/diode.va, gummel_poon.va, mos1.va | fcac621d85a9, ba9a51be7284, 2d3f10f0f542 | 518, 539, 501 |
| docs/using/language.md | a282465a52f3 | 1093 |

| # | Fact | Where |
|---|---|---|
| 1 | `key` maps `m` to own `m`, else `mfactor` | template.zig:413-417 |
| 2 | `instance()` resolves `.modelled` through `declared.master` and requires a `.subckt` | template.zig:357-360 |
| 3 | the seven settings writers are 122 code lines | template.zig:436-596 |
| 4 | the body loop skips `.model` | template.zig:254-256 |
| 5 | `mult_ord = resolve("m") orelse resolve("mfactor")` | expand.zig:486 |
| 6 | `takesProduct` asserts `p != .modelled` | expand.zig:540-549 |
| 7 | batches have `.model = filled(.none)` | expand.zig:518 |
| 8 | `values` runs per template, columns over `count` frames | numbers.zig:41-72 |
| 9 | the entry assert; `bindInstance(..., null, ...)`; `couple`'s `lastWrite` | build.zig:134, 306, 336-370 |
| 10 | `refusalOf` maps `too_few_pins` to `port_count` | build.zig:410-420 |
| 11 | `bindModel`; `bindInstance` copies `base` | binder.zig:161, 188-206 |
| 12 | `polarityWrite`, with exact `eql` | binder.zig:129-140 |
| 13 | Descriptor `family`, `polarity`, `letter`, `level_letter`, `card_m` | descriptor.zig:153-179 |
| 14 | `Batch.count` asserts `model.len == names.len` | design.zig:91 |
| 15 | `card_models` published empty; Jobs's `.mult` | publish.zig:236; Jobs.zig:271 |
| 16 | the local bin choice and its fall-through | reader_models.zig:128-160 |
| 17 | `modelBins`: geometry scale, M cards only, the last bin wins | reader_finish.zig:62-137 |
| 18 | `binHolds` is open, with strict slack | netlist_view.zig:296-298 |
| 19 | `read_by_builder`: `m`, the bounds, `wnflag`, SOA | net_cards.zig:80-89 |
| 20 | `to_mfactor`; VDMOS's `cardM` is `mj` | net_devices.zig:203-208, 416-418 |
| 21 | `aux_base` is 1 << 16; `pwl_cap` is 64 | sources.zig:50, 67 |
| 22 | `vt`; GP's `pnj` tail and currents; mos1's `leff`, `jcur` and regions | diode.va:191; gummel_poon.va:180-182, 395-456; mos1.va:107-115, 237-346 |
| 23 | the KNOWN GAP (E7) rows | template_test.zig:526, 706; root_test.zig:31 |
| 24 | E6b-2 leaves `template.zig` at 499, with `report` pub | E6b2-tapes.md section 7 |
| 25 | only diode and mesa declare `level` | diode.va:83, mesa.va:75 |

## 13. Stop rules

Stop, report and wait on any of these:
- a mismatch with this spec: a total, a RED message, a probe that does not fail, a `loc` count, or a section 12 fact;
- a failing test or a compile error;
- a hand value outside its tolerance. Never refit it; report the deck, the run and the derivation line.
- anything unclear.

Never edit a test or an assertion to make it pass, never skip a test, and never run a heavy root twice for one step.

## 14. Phase 2 record (2026-12-03, base aaef0ab; logs /home/user/e7-logs/)

Staged files: `handoff/spec/E7/step1` to `step6`, each the files that step changes as they stand after it
(copy steps 1 to N in order onto aaef0ab for the tree after step N; step 4's TODO.md has no section 0 line). Every count below is a run of
the staged tree; every probe a run with one mutation, restored after (`pj/*.json`, `probes/*.log`).

**STOPPED at step 6** (section 13): two facts the spec relies on are false; see "Stop" at the end. Steps 1-5 are
staged and green; step 6's `scale_wnflag` pair is red as staged; nothing is implemented on the branch.

1. **Base and section 12.** aaef0ab, with E6c and E6b-2 landed. Corrections:
   - There is no `src/frontend/elab.zig`; the elaborator's root is `elab/root.zig` (the `elab +1` row of section 7
     is root.zig's).
   - `device/build.zig` is 468 code lines, not ≈ 388; `template.zig` 499; `Compiler` is pub.
   - `card_letter` reaches the descriptor through `Select.card_letter` (default 0, set on `vdmos`): descriptor.zig
     cannot import `select.kinds`.
   - `hisimsoi` has 4 ports, not 5.
   - `Fake` cannot carry `descriptor.Polarity` (item 8): `elab_tests` does not import the device module. It has
     its own `enum { none, np, bjt }`.
   - `template.compile` and `Compiler.deck` take `*Deck` (a diag's argument is interned: `missing_key:type`, a
     number's text).
   - `models.master` needs no `devices` in step 3 (a local or top-level exact name); it takes it again in step 5
     (bins read `card_letter`).
   - `variants.pick` is `expand.expandWith(W, C, ...)` calling `variants.pickWith(C, ...)`: the memo context is
     chosen where the Expander is made.
   - An expression `type=` keeps no text: its `unknown_family` has no argument.
   - Jobs reports a model's refusal at `Elaborated.model_stmts[id]`, its argument the key named as the `.model`
     wrote it (the key whose name equals the param's `field`, case ignored).
   - Item 9: nothing sets `globals.Scope.live` yet (E11), and `Problem.init` refuses `live_params` with
     `NotElaborated`. A live instance key never reaches the elaborator; models_test 13 sets `Scope.live` itself.
     The rule (decision 5) is in `settings.modelled`.
   - **False: mos1 has no `nf`** (models/mos1.va declares none), so the step-6 `scale_wnflag` pair as written is
     refused by the legacy (`UnknownParameter`). The `Fake` mos1 row keeps `nf` (test 11 reads it).
   - **False: "the legacy binds `lmin lmax wmin wmax` on no card"** (2.1, decision 9). `read_by_builder`
     (net_cards.zig:86-89) only silences the "ignored" warning for a key the device leaves unbound. A device that
     declares them binds them: bsim4va.va:748-763 (assigned, read by nothing), r2_cmc.va and r3_cmc.va (read:
     a warning when the drawn l or w is outside them, r2_cmc.va:760-771). See "Stop".
2. **Lines** (code lines, `loc.py`), against section 7:

   | Step | File | Before → after | Projected |
   |---|---|---|---|
   | 1 | template.zig / settings.zig (moved) | 499 → 376 / 133 | 377 / 122 |
   | 2 | select / descriptor / build | +5 / +3 / 468 → 491 (+23) | +18 / +8 / +38 |
   | 3 | models.zig, variants.zig (new) | 171, 80 | ≈ 220, ≈ 115 |
   | 3 | template, settings | 376 → 394 (+18), 133 → 146 (+13) | +18, — |
   | 3 | expand, numbers, root, publish, Jobs, sources, device/root | +18, +17, +3, +2, +7, +2, +3 | +30, +12, +4, +12, +10, +3, — |
   | 5 | models, variants, declare, settings | +51, +64, +4, +17 | +50, +90, +14, — |
   | 5 | root | +0 (`reads` already counts every option but six read) | +4 |

   E7a-1: 365 new production lines (+123 moved) against ≈ 489; E7a-2 (step 5): 136 against ≈ 158. No file over
   500; numbers.zig is +17 against +12 (the NaN check at the `.model`); settings.zig +17 in step 5 holds the live
   rule, which section 7 placed nowhere.
3. **Counts** (base: light 688 with elab 96, device 61, frontend-Jobs 152, tests-espice 287 pass 6 skip):
   - step 1: elab 96, light 688 (a pure move);
   - step 2: device 66 (+5), frontend-Jobs 154 (+2);
   - step 3: elab 105 (+9), light 697, frontend-Jobs 155 (+1: typeWrite);
   - step 4: frontend-Jobs 160 (+5 pairs), tests-espice 293 pass 6 skip (+6);
   - step 5: elab 109 (+4; RED first on the step-4 code: tests 10, 11, 13 and the allocation test red, 105 pass;
     test 12 green there, its probes red below);
   - step 6 (staged): tests-espice 294 pass 6 skip (+1); frontend-Jobs 161 pass 1 fail (`scale_wnflag`).
4. **Probes** (each red unless said; the test that failed):
   - P2-1 bind no model: device "binds a model row ... rebinds". P2-234: device refused-at-model, three-pin BJT,
     mutual over a modelled inductor. P2-5: device OOM test (and leaks). P2-6: build_agree cmos_inverter.
   - P3-1: test 1. P3-2a, 2b: test 2. P3-3 (model diags reported at compile): tests 2, 3 and 7. P3-4: build_agree
     typeWrite. P3-5: test 4 (m). P3-6: test 5 (product). P3-7: test 7. P3-KG (KNOWN GAP rows back): root_test
     include_lib, template_test's two, models tests.
   - P3-8a (hash only the row): only the collision test red (spec: test 8); P3-8b (no frame in the variant):
     tests 8, collision, 9 (models 4 vs 3); P3-8c: the collision test.
   - **P3-9, 9b, 9c, 9d (swallowed allocation failures in models/variants): green.** The model and variant tables
     live in the expansion arena, so `checkAllAllocationFailures` fails only the arena's node allocations and test 9
     cannot see this class; the `errdefer` probe of the spec has no `errdefer` to remove.
   - P4-a (`p` writes +1): build_agree typeWrite and elab_agree cmos_op. P4-b (no card_models): all five pairs.
     P4-c (a local model named `x1.dl`): local_model.
   - P4-1 (`n=1.1`): v(a) = 0.7206296851995 (spec 0.7206296852). P4-2 (the grading written): m=2's v(a) =
     0.6551178956376. P4-3 (section typ): 0.6542576308023. P4-4 (`npn` writes -1): bjt_bias v(c) = 1.42978051044
     and the m=3 test. P4-5 (`p` writes +1): v(out) = 1.20862857833. P4-6 (`m` writes `w`): m=3, ratio 1e6.
   - P5-10a (no slack), P5-10b (first holding bin): test 10. P5-11a (`ad` scaled once), P5-11b (scale unread):
     test 11. P5-12a (no fallback), P5-12b (bins on every row): test 12. P5-13 (no `l` read as 0), P5-13b (no
     live check), P5-13c (no bound check): test 13.
   - Not covered by any test: `wrong_kind` on a bins set across two families (2.2 "Checks").
5. **lang_deck values as run** (`.option reltol=1e-9 abstol=1e-15 vntol=1e-12`; relative error to the hand value):

   | Test | Value | Relative error |
   |---|---|---|
   | 1, v(a) | 0.6551178956376125 | 1.9e-14 |
   | 2, v(a) | 0.6371897013229257 | 4.0e-14 |
   | 3, v(a) / v(mid) | 0.739279092619096 / 0.369639546309548 | 2.6e-11 |
   | 4, v(c) / i(vb) | 4.406692524754345 / -3.7802281732557e-6 | -5.6e-11 / 6.8e-11 |
   | 5, VIN 0.9 / 0 | 0.27530770768810814 / 1.7999999984916668 | 3.9e-13 / abs 8e-12 |
   | 7, i(vd) | -3.125000101e-5 | 3.2e-8 (the junction's 1.01e-12) |
6. **`card_letter == 'm'` rows** (read off select.zig, not printed by a run): b3soidd b3soifd bsim1 bsim2 bsim3
   bsim4va bsimbulk bsimcmg bsimimg bsimsoi_va hisim2_va hisimhv_va l_utsoi mos1 mos2 mos3 mos6 mos9 psp103, and
   vdmos by `Select.card_letter`: 2.2's list.
7. **Not measured**: the 1,000-bin, 10,000-instance bench (no bench deck written; the pick is four compares per
   candidate, last first). `utest device`: 66 tests in 9 s against the base's 61 in 9 s.
8. See 1 (no).
9. See 1.

**Stop.** Step 6's `scale_wnflag` pair, moved to bsim4 (its instances take `nf`), differs at
`bsim4va[0].lmax`: the legacy binds 1e-6, the elaborator leaves the default 1, because 2.1 keeps every bin bound
reserved. No simulated number moves on bsim4 (BSIM4Lmax is assigned and never read); on r2_cmc and r3_cmc the
bounds decide a warning. Options for the lead:
- (a) A reserved key the row declares is also written, as the legacy binds it: `ordinalOf` returns both rows
  (about +5 lines in models.zig); `Ctx.hash` then sees it as an ordinary write. Steps 3 and 5 change; the pair goes
  green on bsim4.
- (b) Keep decision 9 and accept the difference: `scale_wnflag` moves to a family whose instances take `nf` and
  that declares no bounds (bsimbulk, bsimcmg, bsimsoi), and a TODO line records the bsim4/CMC binding gap.
- (c) Either, and test 11's Fake keeps `nf` on mos1 or moves to a bsim4-like row.

## 15. Review findings applied (E7-review.md, 076737b)

| # | Finding | Change |
|---|---|---|
| 1 | the legacy scales geometry | 1.6, 2.3, test 11, lang_deck 7, the `scale_wnflag` pair, note 26, decision 10 |
| 2 | numeric `type` | 2.1: an ordinary key on a family with no polarity; a number on a polarity family is `unknown_family`; test 2 |
| 3 | a mutual over a modelled inductor | 2.7 `couple`, device test 4, the TODO line for later readers |
| 4 | lang_deck 6 | the gmin-corrected relation; the BJT with no RC; `m=1` writes no `m` |
| 5 | the memo probe | the probe is on `eql`; the constant-hash test via `pickWith` |
| 6 | the build_agree probe | a hand +1 `type`; the `typeWrite` probe moved to `cmos_op` |
| 7 | `model.len == 0` hits an assert | the sentence is deleted; every Design fills `model` |
| 8 | the files the decisions need | step 4 owns TODO.md, the plan and the guide's Instances table; sections 9 and 11 rewritten |
| 9 | translator notes 24 and 25 | `level` kept on diode and mesa (2.1, test 2); VDMOS `m` becomes `mj` |
| 10 | allocation failures | device test 5, models_test 9 |
| 11 | RED values in the text | the solved values (1.4298, 1.2086) stated |
| 12 | the strict slack | 2.3 verbatim; decision 13 |
| 13 | the local fall-through | tiers (2.2), test 12, decision 14 |
| 14 | `x.N` on any family | M-card rows only (`card_letter`), test 12, decision 12 |
| 15 | bounds on a non-bin model | written only where the device declares them (amended), decision 15 |
| 16 | unused models refuse PDK decks | first-use reporting (2.1), test 3, decision 8 |
| 17 | guide families with no row | `not_expressible` with owners, test 2, decision 11 |
| 18 | the settings signatures | verbatim from the base (section 4) |
| 19 | the template projection | 122 lines moved; ≈ 377 / 395; totals redone |
| 20 | Jobs.zig:271 | 2.5, step 3 |
| 21 | the three-pin RED code | `port_count` |
| 22 | the `is` range citation | `from (0:inf)`, diode.va:59 |
| 23 | test 8 mixes a refusal and a column | M4 has its own deck (test 10) |
| 24 | the key band | `reserved_base` named in `aux_base`'s doc; the comptime assert |
| 25 | no local-model `card_models` pair | the `local_model` pair |
| 26 | `Fake`'s field count; the anonymous return | five fields; `TypeWrite` declared once |
| 27 | the case domain | lowercase, stated on `typeWrite` |
| 28 | an alias in a report | the canonical name (2.7) |
| 29 | wording | correction 3 retitled; VDMOS's `card_m` explained (2.5) |
| 30 | pin labels | 2.6 by pin names |

The review's hand values are taken, each with its extra term:

| Test | Value | The term the review added |
|---|---|---|
| lang_deck 2 | 0.6371897013 | the shunt |
| lang_deck 4, `v(c)` | 4.406692525 | the substrate shunt |
| lang_deck 5, VIN = 0.9 | 0.2753077077 | the junctions |
| lang_deck 5, VIN = 0 | 1.7999999985 | the leakage through M2 |

Derivations 4 and 5 also carry the cubic tail and the body-term cancellation.

### Disagreements with the review, argued from the source

- **Finding 16.** The review offered "tell the lead; perhaps a KNOWN GAP marker". This spec instead takes the legacy
  first-use rule (`boundCard`), which removes the gap: an unused model is never checked. Revision 1's pre-pass that
  validated every top-level model goes with it.
- **Finding 3's alternative**, refusing a model on a coupled inductor, is not taken. It would refuse a deck the legacy
  runs correctly, and the fix is six lines in `couple`.
- **Finding 4's relative 1e-6** is not needed. Corrected by `gmin·VD`, the relation is exact, so the solve's floor of
  1e-7 holds.
