# Review of spec E7a (models and bins), phase 1

Independent and read-only. Base: `e7-spec` at 7b93c6b, with E6c's staged files (`handoff/spec/E6c/step2`) laid over
it and E6b-2's spec (`/home/user/ESpice-e6b2/handoff/spec/E6b2-tapes.md`) read for what it changes. I ran no Zig.
Every number below comes from the source and was evaluated with Python. The sources: `models/diode.va`,
`gummel_poon.va`, `mos1.va`, `vdmos.va`, `hfet1.va`, `hfet2.va` and `mesa.va`, every `models/*.va` port list and `m`,
`mult`, `type` and `level` parameter, `src/device/select.zig`, `catalog/descriptor.zig` and `catalog/binder.zig`,
E6c's staged `build.zig`, `template.zig`, `expand.zig`, `publish.zig` and `Jobs.zig`, the legacy
`Netlist/reader_models.zig`, `reader_finish.zig`, `card_table.zig`, `netlist_view.zig` and `reader_directives.zig`,
`Circuit/net_devices.zig` and `net_cards.zig`, `lang/model.zig`, `Jobs/prepared_deck.zig`, `core/design.zig`,
`core/numerics.zig`, and the `docs/examples` twins.

`spec:N` is a line of `handoff/spec/E7-models.md`.

## Verdict

**Not ready for phase 2.** The spec has these defects:
- a lead decision taken on a false premise about the legacy (1);
- a rule that refuses valid decks the guide documents (2);
- a wrong number with no crash, opened by E7a (3);
- a test whose tolerance is tighter than its oracle and whose probe cannot go red (4);
- two more probes that cannot go red (5, 6);
- an assertion that a stated input reaches (7);
- two translator notes that would produce wrong numbers with no crash (9).

Findings 1 to 10 are required. Findings 11 to 30 are smaller and can be fixed in the same pass. Every hand value of
lang_deck re-derives to its tolerance (section "Hand values").

## Hand values (question 1)

Constants: `vt = 1.38064852e-23 / 1.6021766208e-19 · 300.15 = 0.0258649170071575 V`.
- diode.va:191 and gummel_poon.va:248 compute it as `k/q · tk`, the same value to 1 ulp.
- `tk = $temperature + dtemp`. `$temperature` is 300.15 K with no `.temp` (temper_slots.zig:53, 27 °C).
- `tnom = $simparam("tnom")` = 27 °C (declare.zig:51; binder `Host.nom_temp_c`). So `ratio = 1`, `is_t = is`,
  `bf_t = bf` and `kpt = kp` exactly.
- `gmin = 1e-12` (numerics.zig:121).

Each value was recomputed from the full model equations by bisection to 1e-15. Each converges within the stated
tolerance:

| Test | Spec | Recomputed | Notes |
|---|---|---|---|
| diode 1 mA | 0.6551178956 | 0.6551178956376 | `rs = 0` collapses `ai` (diode.va:488). `cjo = 0`. No `isr`, `ikf` or `bv`. |
| diode `m=2` | 0.6371897014 | **0.6371897013229** | The host scales every row by `$mfactor`, gmin included, so the equation is `2·(is·(e^{V/vt}−1) + gmin·V) = 1e-3`. The spec drops the shunt here (spec:707) but keeps it in test 1. The difference is 3.3e-11 V, a relative 5e-11, inside 1e-7. Fix the derivation line, not the tolerance. |
| include_lib slow `v(a)` | 0.7392790926 | 0.7392790926191 | `v(mid)` = 0.3696395463; the diode carries 0.963036045 mA. |
| include_lib typ (RED) | 0.6542576308 | 0.6542576308023 | |
| diode `n=1.1` (RED) | 0.7206 | 0.7206296852 | |
| bjt_bias `v(c)` | 4.406692529 | 4.40669252475 | Includes the substrate shunt, which the spec omits. With `s` grounded and `vert = 1`, `cdsub = m·gmin·vsub` (gummel_poon.va:401) draws gmin·v(c) = 4.4e-12 A into the collector. This moves v(c) by −4.4e-9, a relative 1e-9, inside 1e-6. |
| bjt_bias Ic | 0.5933 mA | 5.93307475e-4 (5.93307471e-4 without the substrate shunt) | |
| bjt_bias `i(vb)` | −3.780228173e-6 | −3.78022817326e-6 | |
| cmos `v(out)` at VIN = 0.9 | 0.2753077016 | 0.275307701625 with no junctions; **0.275307707688** with them | mos1 `jcur` puts gmin on each bulk junction, and gmin dominates the `is` term. The difference is a relative 2.2e-8, inside 1e-6. |
| cmos `v(out)` at VIN = 0 | 1.8 abs 1e-8 | 1.7999999984917 | Off by −1.5e-9. |

Two parts of the derivations are wrong in text, though they move no number:
- spec:728, "`cbc ≈ e^−143 ≈ 0`": `pnj` at `vbc = −3.7 V < −3·vt` takes the cubic tail (gummel_poon.va:180-182). So
  `cbc = −IS·(1 + (3vt/(e·v))³) ≈ −1.0e-15 A`, the reverse saturation current, not e^−143. It adds about 2e-15 A to
  Ic.
- For cmos, `von = vto` holds because the body terms cancel exactly at `vbs = 0` and `T = tnom`. The cause is not
  `gamma`: `vbit = vto − type·γ√φ`, and `von = type·vbit + γ√φ`.

## Findings

### Required

1. **Lead decision 4 rests on a false fact: the legacy scales the device's geometry, not only the bin choice**
   (spec:1003-1004, spec:236-238, decision 10).
   - The spec says "The legacy scales the bin choice only (reader_models.zig:143)". That is false.
     `reader_finish.zig:94-112` (`modelBins`) runs over every `m` card, top level and flattened subcircuits alike. It
     multiplies `l w pd ps sa sb sd` by `scale` and `ad as` by `scale²`, writing the result into the card's value
     (`if (scale != 1) item.value.num *= factor;`, line 111), and records `slot_scale` for swept ones. That is
     ngspice's meaning. `reader_models.zig:143` is only the local-bin choice, made before that pass.
   - The consequence if "bin choice only" stays: a translated SPICE deck with `.option scale=1e-6` and `l=0.18` runs
     with an 0.18 m channel. That is a wrong number with no crash.
   - A translator that scales the geometry itself must also drop `.option scale`. Otherwise E7a scales the bin
     choice a second time (`L = l·scale` with `l` already scaled), so the deck gets the wrong bin or
     `bin_not_found`.
   - No test sees this. The `bins` pair has no `scale`, and models_test 9 has no legacy twin.
   - Fix: return question 4 to the lead with the corrected fact. With either answer:
     - add an elab_agree pair that has `.option scale` (and `wnflag`), so the agreement oracle covers it;
     - rewrite translator note 26 or add one.
   - If the guide keeps "bin choice only", the translator note must say: scale `l w pd ps sa sb sd` by `scale` and
     `ad as` by `scale²`, then drop `.option scale`.

2. **`type=` on a family with no polarity is refused, but mosvar's and r3_cmc's `type` is a number** (spec:161, the
   `type=` table).
   - `mosvar.va:748-749` declares `TYPE` and `TYPEP` (`MPIty`, doping −1/+1), and `r3_cmc.va:893` declares `type`
     (body doping). Both rows have `polarity = .none` (select.zig).
   - The guide says so in the families table: "its `type` and `typep` are doping, numbers"; "R3_CMC's `type` is its
     body doping, a number".
   - The old lowering also passes `type=` through on a family with no polarity (lang/model.zig:95: only
     `f.polarity != .none` takes the word path).
   - So the row "`type` on a family with no polarity → `unknown_parameter`" refuses valid, documented decks.
   - Fix: on a family with no polarity, `type` is an ordinary key: `row.resolve("type")`, and `unknown_parameter`
     only when the row has none. That is still the diode's case, so models_test 2, case 3 keeps its expected diag.
   - Also state what a *number* does on a polarity family (`.model n mos1 type=-1`). The spec covers only a bare name
     and a string. Make it a coded refusal (`unknown_family` with the text, as the old lowering does for any
     non-word), never a fall-through to `value`.

3. **A mutual inductance over a modelled inductor reads the wrong inductance: a wrong number with no crash, newly
   reachable** (spec:2.2 "a model gives `Master{.kind = .device, .ix = row}`").
   - `inductor` has a family (select.zig), so `.model lm inductor l=1u` and `L1 (a b) lm` put L1 in the inductor
     batch with `l` on its *model* row.
   - `refs.target` (refs.zig:69) accepts it, because the batch's kind is `inductor`.
   - E6c's `build.couple` (staged build.zig:356-359) takes each winding's `l`, `tnom`, `temp`, `dtemp`, `tc1` and
     `tc2` from `lastWrite` over the *instance's* writes only, `orelse` the inductor's default (`l = 1e-9`).
   - So `K = k·sqrt(L1·L2)` is computed with 1 nH: the wrong coupling, and no message.
   - Fix (pick one, then test it):
     - `couple` reads the instance's writes, then the model row's (`Model.writes`), then the default;
     - or E7a refuses a model on a coupled inductor.
   - Add a lang_deck or build test with a modelled inductor under a `mutual`, against the same deck with `l=` on the
     instance (a metamorphic pair). Its probe: `couple` ignores the model's writes.
   - Check the same thing for every other reader of per-instance writes that a model row now bypasses:
     - publish's `multiplier` is isource-only, so it is safe;
     - `x.res` is the expander's own port resistors, so it is safe;
     - any `.sens` or `.mc` reader of "the principal parameter" (resistor.va:32-35) must be checked.

4. **lang_deck test 6 (m=k on a MOSFET) is tighter than its oracle, and its MOS probe cannot go red** (spec:747-753).
   - *Tolerance.*
     - mos1 puts gmin on each bulk junction unscaled by `m` (`jcur(..., gmin)`, mos1.va:107-115, 285-286; only
       `isatd`/`isats` carry `m`, mos1.va:258-263).
     - At `VD = 1`, the drain junction draws `gmin·1 + m·is`. So `i(m=3) − 3·i(m=1) = −2·gmin·VD = −2e-12 A`.
       That is a relative −6.7e-8 on the default `mos1` (`kp = 2e-5`, `Id = 1e-5`) and −2.1e-8 on bjt_bias's `nch`
       (`Id = 3.18e-5`).
     - Both fail "relative 1e-9" although the multiplier is right: a red on correct code.
     - Fix: compare `i(m=3) − gmin·VD` with `3·(i(m=1) − gmin·VD)`, or use relative 1e-6. Also name the model the
       deck uses (spec:748 names none).
   - *BJT.* "The same pair is run for Q1 of bjt_bias" is not a metamorphic pair. Through `RC = 1k`, `m=3` gives
     Ic = 1.7552 mA against 3 × 0.5933 = 1.7799 mA, 1.4 % off.
     - Drive the collector with a voltage source (`VC (c 0) dc=5`, no RC). gummel_poon scales every gmin by `m`
       (gummel_poon.va:396-401), so that pair is exact.
   - *Probe.* "`multiplierOf` returns `resolve("w")` for mos1; the ratio is about 3e6". That holds only if the `m=1`
     deck writes no `m`.
     - With `m=1` written, as spec:748 reads, the mutated rule sets `w=1` in one deck and `w=3` in the other (the
       last write wins over `w=1u`). The ratio is then exactly 3, and the probe stays green.
     - Fix: the `m=1` deck omits `m`, and the spec says so.

5. **models_test 7, probe (a) cannot go red** (spec:608).
   - The memo "hashes the bits, then a full compare on a hit, so a collision never merges two models" (spec:250).
   - With that design, a context that hashes `row` only still compares the values in `eql`, so X1 and X2 stay
     distinct and the column stays `{0, 1, 0}`. The full compare is exactly what defeats this mutation.
   - Fix: mutate `eql` to compare `row` only (the column becomes `{0, 0, 0}`). To exercise the collision path, add
     a test with a context whose hash is forced constant: the column must stay `{0, 1, 0}`.

6. **build_agree, probe (a) cannot go red** (spec:537-539).
   - Both pairs (`models_bjt`, `models_mos`) are *hand Designs* whose `type` write is typed by hand, and they land in
     step 2, before `typeWrite` exists (step 3). Negating `typeWrite` touches neither.
   - Fix: write the `type` value of the hand pch model as +1 (the bug's effect) and show that the pair goes red, or
     move the probe to step 4's `cmos_op` elab_agree pair, where `typeWrite` is on the path.

7. **"`batch.model.len` is 0 (a hand Design) or `count`" reaches an assertion** (spec:318).
   - `core.design.Batch.count` asserts `b.model.len == b.names.len` (design.zig:91), and `build` calls `count()` on
     every batch. A Batch with `model.len == 0` and instances panics before E7a's code runs.
   - Fix: delete the sentence (every Design fills `model`, as expand.zig:518 does), or relax `count()` in
     design.zig. That file is not in E7a's owned list.

8. **The lead's decisions need files that the spec forbids itself** (spec:23-40, "Nothing else").
   - Decision 8 (drop the diode `tj` and VDMOS `tj tc` pins) edits the guide's "Instances" port table. Step 4 owns
     only "Models" and "Options".
   - Decision 6 (the 8 counted-but-unread options) is a `TODO.md` item.
   - Decision 1 (twin hashes to E9/E10) needs a line in `E-elaborator-plan.md` or `TODO.md`, so that the twins are
     not lost.
   - Fix: add those files and sections to "Files owned", step 4.
   - Rewrite the sections that predate the decisions: section 11 questions 1-10, and section 9's "[measure] ... if
     it is mangled, E7a mirrors it", which contradicts decision 7.

9. **Translator notes 24 and 25 would produce wrong numbers with no crash** (spec:1022-1026).
   - *24.* "`LEVEL=` translates to its family name, never `level=`". `level` is a physics selector on two rows that
     own several LEVELs:
     - the diode: `levels = {1, 3}`, and diode.va:83 `level` 3 = AREA and PJ from W and L, plus the plate caps;
     - mesa: `levels = {2, 3, 4}`, and mesa.va:75 = single layer, delta doped, ....
     - The legacy binds the card's `level` into these models (`applyKv` binds every key the model declares).
     - Translated by note 24, `D LEVEL=3` runs at level 1 and `NMF LEVEL=3` at level 2.
     - Fix: on those two rows, `level` is the device's own parameter, written like any key (`retired` only where the
       family alone selects the model). Otherwise note 24 must refuse such a card, and the guide must say that
       diode LEVEL=3 and MESA LEVEL=3/4 cannot be expressed.
   - *25.* "A `.model ... m=` on a MOSFET or BJT card is dropped". On VDMOS (an `M` card), the legacy maps the model
     card's `m` to the grading `mj` (`cardM`, net_devices.zig:416-418; vdmos.va:83). Dropping it changes the body
     diode's capacitance.
     - In the language, `.model v vdmos m=0.3` is `unknown_parameter`, because `multiplierOf(vdmos)` is vdmos's
       `m`. So the translator must rename it to `mj=`, never drop it.

10. **No allocation-failure coverage** (section 6). `models.compile`, `models.master` (the bins index and the memo),
    `variants.pick` (the memo, `model_values`) and build's new `base` blob all allocate. Section 6 has no
    `checkAllAllocationFailures` test, as expand_test.zig:428 and globals_test.zig:418 have.
    - Add one in models_test over a deck with a local model, a variant and two bins.
    - Name build's `base` free path in step 2's test (an allocator that fails on the `base` allocation).

### Smaller

11. **RED values in the text are wrong numbers. Each probe still goes red.**
    - spec:733, `type=npn` written as −1: "`v(c) ≈ 5` (a PNP ... is off)". As a PNP, the BC junction is forward
      biased (`V(c) > V(b)`), so it conducts as reverse-active. Solved, `v(c) = 1.4298 V` and 3.57 mA through RC.
    - spec:746, `p` written as +1: "M2 ... is off, and `v(out) → 0`". As an NMOS, M2 has `vto = −0.45` (depletion),
      runs in reverse mode with its source at `out`, and has its bulk-drain junction forward biased (`b = vdd`).
      Solved, `v(out) = 1.2086 V`: channel 34 µA, junction 85 µA, against M1 in saturation at 119 µA.
    - State the solved values, or say only "far from 0.2753".
12. **The bin slack is strict in the legacy.** `binHolds` is `|l − b| < 1e-9 or b0 < l < b1` (netlist_view.zig:297),
    an open interval. The spec says "inclusive, ≤" (spec:233). No test sits within an ulp of `±1e-9`, but the spec
    calls it "that is binHolds". Say `<`, or record the deliberate change.
13. **A local bins set that holds no bin.**
    - Legacy `modelRow` falls through to the global exact model, and then the top-level bins (`return picked orelse
      model_ids.get(name)`, and `modelBins` after).
    - Spec 2.2 stops at the local bins, so the result is `bin_not_found`. Record the difference as a decision, with a
      models_test row.
14. **Any model named `x.N` is a bin and needs all four bounds** (spec:180-182).
    - `.model d.1 diode is=1e-14`, used directly as a master, is `missing_key:lmin`.
    - The legacy treats `base.N` as a bin only for `m` cards (`letter != 'm'`, reader_models.zig:136; `kind != 'm'`,
      reader_finish.zig:101), and leaves a bound-less one usable by its own name.
    - Fix: apply the bound check only to a model that some instance reaches as a bin candidate, or only on families
      with `l` and `w`.
15. **`lmin`..`wmax` on a non-bin model** resolve as device keys and are written (bsim4va.va:748-763 declares
    them). The legacy never binds them on any card (`read_by_builder`, net_cards.zig:86-89). No pair has one, so
    the difference is invisible. Record it, or skip them on every model, as the legacy does.
16. **Every top-level model is validated (decision 8), and SOA keys are `unknown_parameter` (decision 9).** Together
    they mean a PDK library with `vgs_max` etc. in *any* model, used or not, refuses the whole deck. The legacy
    checks a model's keys only on first use (`boundCard`, `first`). Tell the lead before E10. A KNOWN GAP marker on
    the corpus side may be needed.
17. **The guide documents families that E7a refuses as `unknown_family`.** `ltra`, `cpl`, `urc`, `sparam`, `wline`,
    `opt` and `mosra` (language.md:394-440, including the guide's own example `.model lt ltra ...`) have no select
    row with that family. Name them in section 1 as E7b's, or as a KNOWN GAP with the code they get. Add one
    models_test row that fixes the code.
18. **The settings surface is not verbatim** (spec:415-418).
    - The base is `source(c, devices, dev, stmt, comptime p: Primitive, s: prims.SpecOf(p))` and
      `filter(..., form: calls.Form)` (staged template.zig:436, 495).
    - The spec writes `rows.Prim`, `s: anytype` and `form: u32`, while also saying "moved verbatim".
    - Copy the base signatures exactly. The pure move then changes only `fn` → `pub fn` and the receiver.
19. **The `template.zig` projection** (spec:790, the totals).
    - The seven moved functions are 122 code lines at the base (staged template.zig:430-596, by `loc`'s rule), not
      200. So template.zig is ≈ 377 after step 1 and ≈ 395 after step 3, and settings.zig ≈ 130.
    - Still under 500. Fix the numbers and the "≈ 580 new (plus 200 moved)" line.
20. **A third multiplier site keeps the old rule.** `Jobs.zig:271` (staged) computes publish's
    `.mult = resolve("m") orelse resolve("mfactor")`. Today only isource reads it, so no number moves, but "one
    function for both readers" (2.5) is not true until it calls `multiplierOf`. Add it to step 3's `Jobs.zig` edit.
21. **Step 2's three-pin test RED message.** `refusalOf` maps `too_few_pins` to `.port_count` (staged
    build.zig:420), so the probe's refusal code is `port_count`, not `too_few_pins` (spec:524).
22. **A citation.** diode.va:59 is `is ... from (0:inf)`, open at 0, not `[0:inf)` (spec:517). `is = −1` is refused
    either way.
23. **models_test 8 mixes a refusal with a model column.** It asserts the model column `{0, 1, 1}` and M4's
    `bin_not_found` from one deck. If the expansion stops on an error diag, there is no column to read. Put M4 in a
    second deck, as test 9 does for `wnflag`.
24. **The key band.** `bound_base = rows.none − 4` lies inside the plan-value band `[sources.aux_base, multiplier)`
    (sources.zig:43-50, staged template.zig:59). No collision is reachable (plan values are bounded by `pwl_cap`),
    but `Key.key`'s doc and `aux_base`'s doc ("below `template.multiplier`") must name the new band. Add a
    `comptime assert` that the aux band ends below `bound_base`.
25. **A local model's `card_models` name is not covered by any agreement pair.** All five elab_agree pairs use
    top-level models. Decision 7 says the model reports its own name. The legacy reads the card's own name too
    (`localRow` → `readModel`, reader_models.zig:239), so add a local-model deck to elab_agree (or publish_test) to
    hold it.
26. **The `Fake` note says "three fields" and lists four** (spec:452). `typeWrite`'s anonymous return struct is a
    distinct type per `anytype` instantiation, so the reference test compares fields, not values. Say so, or return
    `?binder.Write`-shaped `struct` declared once in models.zig.
27. **`typeWrite` "ignores case", `polarityWrite` does not** (binder.zig:137-138, exact `eql`). The reference test
    feeds lowercase words only, so it holds, but "equal on every catalog row" is true only for lowercase. Either
    lowercase the word before both calls, or state the domain.
28. **Report text for an alias.** Jobs reports a model refusal with "the write's key" from an ordinal. A user who
    wrote an alias (`js=` for `is`, `mj=` for diode `m`) sees the canonical name. Say which one is reported.
29. **Wording.** Correction 3's heading, "A multiplier bug ships today", contradicts its own "No deck reaches this
    yet". The rule is latent until E7a opens modelled masters: say "would ship with E7a". `vdmos`'s legacy `card_m`
    is `mj` because the *model* card's `m` is its grading. Say that next to 2.5's vdmos line, since the language
    refuses that spelling (see 9).
30. **The `pins_required` comment.** On `asmesd` (c, b, e, dt) the optional fourth pin is a thermal node, not `s`. On
    `bsimcmg` and `bsimsoi_va` the fourth required pin is `e`, not `b`. The values are right. Only the guide's labels
    differ.

## Confirmed (re-derived as the spec states)

- **The multiplier (question 2).**
  - `m` is a shape on exactly the five `card_m = "m"` rows: diode, diode_t, hfet1, hfet2 and mesa (diode.va:69
    grading; hfet1.va:68, hfet2.va:80 and mesa.va:89 knee). On vdmos `card_m = "mj"` and `m` is the multiplicity
    (vdmos.va:123).
  - Every other row with an `m` uses it as a multiplicity: gummel_poon, jfet, jfet2, mes, mos1-9, bsim1-3, b3soidd
    and b3soifd, plus the primitives vccs and cccs. Every Instance has `mfactor` (params.zig:189-198).
  - Today's rule (staged template.zig:417, expand.zig:486) would write a diode instance's `m=2` to the grading.
    `cjo = 0` by default, so the OP does not move: a wrong number with no crash. The metamorphic test 2 catches it.
  - `multiplierOf` reproduces the legacy `to_mfactor` (net_devices.zig:203-208) on every row.
  - hfet1, hfet2 and mesa also carry their own `mult` parameter. The legacy sends an instance's `m` to `mfactor`,
    not to `mult`, and so does `multiplierOf`.
  - The fix is complete for the elaborator once finding 20 is applied.
- **The bin choice (question 3).**
  - `L = l·scale` and `W = w·scale/nf` with `wnflag`, `nf` defaulting to 1 (reader_models.zig:138-144;
    reader_finish.zig:116-118).
  - The last declared bin that holds wins: `modelBins` chains each name to the earlier bins and walks from the last
    (reader_finish.zig:87-91, 131-137); `modelRow` walks `locals` backwards.
  - The order "exact model before bins" matches the legacy (reader_finish.zig:89, 129).
  - `isBinOf` matches card_table.zig:126-130, except that `parseInt` also takes a leading `+`.
  - Not taken: per-card `wnflag` (decision 10) and the open interval (finding 12).
- **`pins_required` (question 4).**
  - The seven BJT rows are exactly the `.bjt` polarity rows. Each shows 4 or 5 pins: gummel_poon, vbic13_4t and
    mextram (c b e s); mextram_t, hicumL2 and hicumL0 (c b e s t); asmesd (c b e dt).
  - The eleven MOSFET rows are every row with more than 4 shown pins: bsimbulk, bsimcmg, bsimimg, l_utsoi, psp103t,
    psp104t, mvsg and asmhemt (5); bsimsoi_va, hisimhv and hisimsoi (6; hisimsoi builds its 6-port module).
  - `selectError` accepts each value (descriptor.zig:292). The staged build grounds trailing `.none` pins
    (build.zig:270-273). The legacy `deviceNodes` grounds every missing pin (net_devices.zig:272-278).
- **The agreement pairs (like with like).**
  - The legacy `setPolarity` marks the polarity field given (net_devices.zig:556), as `bindModel` marks each write,
    so the `type` bytes, given bit included, compare equal.
  - The legacy never binds `lmin`..`wmax`, and the language never writes them on a bin.
  - The legacy reports a binned card's model as its bin's name (prepared_deck.zig:152-161), as `Model.name` does.
- **Each probe other than those in findings 4-6** changes the value under test and goes red: test 1 `n`, test 3
  `typ`, the bins probes (a) and (b), the scale probe, the no-`l` probe, the `takesProduct` probe, the `m`-on-model
  probe, and build's rebind and pre-pass probes.
- **Section 12's facts** hold at the cited lines in the staged files: 1, 4-6, 8, 11, 13-14, 18-20.
