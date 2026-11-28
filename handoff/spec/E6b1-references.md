# Spec E6b-1: instance references, current-controlled sources, mutual inductance, laplace, pole and delay filters

Read `RULES.md` in this directory first, then all of this file. Zig is 0.18.0-dev.349.

**Status: PHASE 2, measured** (base f710dc9, E6a landed). Every number in sections 6 and 7 was printed by a run of
the staged files. The record is in sections 15 to 18; where an earlier round's number differs, section 18 is current.

- **Section.** E6b-1 of `E-elaborator-plan.md` part 4. The lead split E6b on 2026-11-28 into E6b-1 (this spec), E6c
  (ports) and E6b-2 (behavioural tapes). E6b-1 settles plan risk 3 for `probe=` and `inductors=`, and defines the id
  that `i()` in a tape will use (E6b-2).
- **Base.** `dev/netlist-language` with E6a landed. The staged files are built on E6a's staged copies, as committed in
  3d90ddc under `handoff/spec/E6a/`. Their hashes, unchanged since this draft copied them, are in section 13. Recheck
  them when E6a lands; a changed base is re-merged by the author first.
- **Staged files.** `$SPEC` = this directory. `$SPEC/E6b1/step1` and `step2` hold each step's byte-exact files at their
  tree paths, plus a `.diff` for each file they replace (to read, not to apply).
- **Files owned.**
  - Created in step 1: `src/frontend/elab/{refs,refs_test,filters,filters_test}.zig`.
  - Replaced in step 1:
    - `src/core/design.zig`, `src/core/tests/contract.zig`
    - `src/device/select.zig`, `src/device/build.zig`
    - `src/frontend/Jobs.zig` (`prepareLanguage`'s batch table and one private fn only)
    - `src/frontend/elab/{template,root,publish,testing,root_test}.zig`, `src/frontend/elab_tests.zig`
    - `docs/using/language.md` (two guide sentences, 2.7)
  - Replaced in step 2: `src/frontend/tests/elab_agree.zig`, `src/tests/lang_deck.zig`, and P4's
    `src/frontend/tests/build_agree.zig` (`expectSameRows` only; section 17).
  - Nothing else: no `models/*.va`, no legacy `Netlist/`/`Circuit/` file, no `expand.zig`, no `sources.zig`, no
    diagnostic code.
- **What `espice` runs by default does not change.** Only `Options.language`, the tests and `prepdump --lang` take the
  new path (E5). The legacy `prepare` never calls `prepareLanguage`.

## The first questions, answered

1. **Scope.**
   - A `cccs`'s and a `ccvs`'s `probe=` and a `mutual`'s `inductors=`, resolved to a device id. `device.build` turns
     them into the hidden pins, the 0 V sense chain and M = k·√(L1·L2).
   - Their typed settings.
   - A `bsource` whose value is a `laplace`, `pole` or `delay` form, as an instance of `vcvs_`/`vccs_` ×
     `laplace`/`delay`. A `pole` is multiplied out into laplace coefficients (lead).
   - A laplace transfer's properness, per instance.
   - The probes of a ccvs and of a voltage-output filter.
   - The guide sentences for `inductors=` and `pole`.
   - Not in E6b-1: ports (E6c), `table`, expressions, `i()` in a tape (E6b-2).
2. **Data.** One typed id, `core.design.DeviceId`, and two columns on `core.design.Batch`: `refs_per: u8` and
   `refs: []const DeviceId`, laid out like `pins`. Filter coefficients are number writes to the array's element
   ordinals.
3. **The oracles, named before the code.**
   - By hand, from the guide and the device models' equations: refs_test, filters_test, lang_deck. The pole's
     coefficients, DC gain and pole are derived by hand for one root, two roots and a complex pair.
   - The legacy path: a differential over every bound field and the deck (elab_agree) for references, F, H, K,
     `laplace` and `delay`.
   - **The legacy differential does not apply to `pole`.** The legacy pass binds `vcvs_pole` with roots; this path
     binds `vcvs_laplace` with coefficients, a different device. Its oracle is the hand derivation and lang_deck's
     operating point.
4. **SIMD.** No new lane axis (section 5).
5. **Twins.** `controlled` waits for E6b-2 (its `B1` is an expression); its F1 and H1 now elaborate.

## 0. Hard facts

1. Only the wrapper runs Zig, one command at a time, from the top of the worktree (E6a section 0).
   - Light: `$Q test core`, `$Q test file src/frontend/elab_tests.zig`, `$Q test file src/frontend/esp/tests.zig`,
     `$Q fmt`, `$Q style`.
   - Heavy: `$Q check device|frontend-Jobs|tests-espice|main` and `$Q utest device|frontend-Jobs|tests-espice`. Run
     one only with `free -g` ≥ 10 GB and `df -h /home/user` ≥ 15 GB available.
   - Never `q corpus`, `zig build test`, `zig` or `nix`.
2. Costs, E6a's: `check device` 96 s, `frontend-Jobs` 42 s, `tests-espice` 45 s; `utest frontend-Jobs` 71 to 178 s,
   `tests-espice` 317 to 386 s, `device` 86 s. This section's own (measured):

   | Command | Time |
   |---|---|
   | `check device` | 99 s |
   | `check frontend-Jobs` | 43 s |
   | `check tests-espice` | 45 s |
   | `check main` | 4 s |
   | `utest device` | 181 s |
   | `utest frontend-Jobs` | 67 to 91 s |
   | `utest tests-espice` | 280 to 300 s |
3. One commit per step: the subject and body given here, then the attribution lines your session is told to end commits
   with.

## 1. Plan corrections

**1. Risk 3, a column for instance references.**
- *The plan says:* "No column for instance references"; "`Design` stores no id as a number (design.zig:6-7, A2 rule 3)".
- *Fact:* A2 rule 3 keeps ids out of `Design.value`, the numbers. It does not keep them out of a column of ids: `pins`
  already holds `NodeId`s.
- *This spec:* `DeviceId` in `Batch.refs`, an id column (lead). `refs.resolve` writes it after the expansion;
  `device.build` reads it (section 3).

**2. F, H and K.**
- *The plan says:* E4 "replaces net_passive (minus K/F/H)".
- *Fact:* F, H and K need the ids and the hidden pins.
- *This spec:* done here. `select.zig` gives `cccs`, `ccvs` and `kinduc` `pins_hidden = 2`, the field the catalog
  documents for "a current-controlled source's sense pair" (descriptor.zig:101-103).

**3. Filter coefficients.**
- *The plan says:* filters "as `ListWrite`".
- *Fact:* an array's elements are consecutive ordinals (params.zig `build`), at most 9 coefficients a side
  (vcvs_laplace.va:44-45).
- *This spec:* number writes at `ordinal("num") + k`, each evaluated per instance like any value.

**4. `pole`.**
- *The plan says:* `pole` with `rootProduct` on `vcvs_pole`.
- *Fact:* the binder refuses every non-finite write (params.zig:238, :280), but vcvs_pole.va pads unused roots with
  `inf` (vcvs_laplace.va:37-43). A pad of 0 is no way out: in VAMS `laplace_zp` a root of 0 contributes the factor s.
- *This spec (lead, option (a)):* the elaborator multiplies the roots out into `vcvs_laplace`/`vccs_laplace`
  coefficients (`filters.multiply`) in HSPICE's a/b gain form. `vcvs_laplace.va` is untouched and `rootProduct` is not
  needed.

**5. Ports.**
- *The plan says:* E6b-1 `port`, `z0`, `hblin_*`.
- *Fact:* a port needs one more resistor device (`<name>#res`, r = z0, `noisy = 0`) and one more node per port source
  (net_card.zig:107-120), each counted in `expand.size`, placed in `walk` and written in `values`. `expand.zig` is at
  478 of 500 code lines.
- *This spec (lead):* **moved to E6c** ("E6c inherits"). `port=`, `z0=` and `hblin_*` stay unread (refused).

**6. Laplace checks.**
- *Fact:* the legacy check is per value: trailing zeros trimmed, then `num.len > den.len` or an empty denominator
  (net_filters.zig `addLaplace`).
- *This spec (lead):* a per-instance check in `refs.resolve`, after the values (`filters.proper`). The static check keeps
  only the capacity (9), which guards the ordinals.

## 2. The rules

### 2.1 A reference (refs.zig `resolve`, after `expand`)

This replaces the old pass's net_passive.zig `addBranchRef` and `addKinduc`.

1. A `cccs` or `ccvs` names one device (`probe=`), a `mutual` two (`inductors=`), any other none (`refsOf`).
2. A device's id is its place over the batches in design order. In refs_test's flat deck the batches are resistor [R1],
   vsource [V1, V2], inductor [L1, L2], cccs [F1], ccvs [H1] and mutual [K1]. Their ids are 0; 1, 2; 3, 4; 5; 6; 7.
3. The lookup is the referring instance's path (its flattened name less its own) followed by the name, with no fallback
   to the top level (reader_subst.zig:140-146). So `probe=V1` inside `s`, with a top-level V1, is `undefined_name`
   (5004).
4. The sources of a pwl tail share one name (E6a expand.zig:297). The last of them is the device named, so the sense
   chain hangs after the whole series chain.
5. `probe=` must name a `vsource` and `inductors=` an `inductor`, by the target batch's primitive. Anything else is
   `wrong_kind` (3008), with the name as the argument.
6. A `mutual` with other than two names is `arity` (3009), argument 0.
7. Each problem is reported once per statement.

### 2.2 The typed settings (template.zig `typed`)

| Primitive | Language key | Device parameter |
|---|---|---|
| `mutual` | `k` | `k` |
| `cccs` | `gain` | `gain` |
| `ccvs` | `r` | `gain` (ccvs.va's transresistance) |

A `cccs`'s `m` goes to cccs.va's own `m`. The product of multipliers above follows E4's `takesProduct`: the cccs takes
it; the ccvs and the mutual do not.

### 2.3 A filter form (`filters.filterOf`; template.zig `instance`, `filter`, `array`, `pole`, `constant`)

1. **Device.**

   | Form | `v=` | `i=` |
   |---|---|---|
   | `laplace`, `pole` | `vcvs_laplace` | `vccs_laplace` |
   | `delay` | `vcvs_delay` | `vccs_delay` |

   Any other value gives null: an expression, or `table` (E6b-2). The device is found by the device table's `name`
   (`filters.filter_models`); a table without names refuses the form as `unknown_master`. The device is chosen
   **before** the pin count, and the two control pins count toward it (see E6b-2 inherits).
2. **Pins.** The statement's two, then the control pair `v(a, b)`; `v(a)` is `v(a, 0)`.
3. **`laplace`.** Element k of `num` is written at `ordinal("num") + k`, likewise `den`. For example
   `num=[2], den=[1, 1m]` gives ordinal 1 = 2, 10 = 1, 11 = 1e-3. A side longer than 9 is `out_of_range`, once.
4. **`pole`** (`filters.multiply`, `template.pole`).
   - The transfer is `gain`·Π(s − z) / Π(s − p), each root s = −α + j2πf. This is HSPICE's a(s − z)…/(b(s − p)…) with
     `gain` = a/b, the form the legacy reads (net_filters.zig `addPole`: `v[0] / v[nk]`).
   - The roots are multiplied in **the order written**, each as (s − r)·c from the highest coefficient down, in complex
     arithmetic. That fixed order is the determinism rule.
   - The real part is kept. Every complex root needs its conjugate (α, −f) as often as itself, exactly; otherwise
     `out_of_range`. Imaginary rounding left by two or more pairs is dropped.
   - Up to 8 poles make a degree-8 polynomial, nine coefficients, which fill `den`. More than 8 poles, or more zeros
     than poles, is `out_of_range`.
   - `gain` and the roots must be numbers when the template is compiled. One that reads a subcircuit parameter, a swept
     name or `temper` is `not_expressible` (4003): see decision 6.
   - Example: `pole(v(i), 2, poles=[(1k, 0)])` gives num = [2] and den = [1000, 1]: DC gain 0.002, pole −1000.
5. **`delay`.** `td` is written at `td`. A `td` ≤ 0 is refused by the binder through the model's `from (0:inf)`
   (vcvs_delay.va:21).
6. **What is not written.**
   - `gain` stays at the model default, 1; that is the legacy `cardScale` with no SCALE.
   - `m` goes through `c.key` (`m`, else `mfactor`).
   - `tc1` and `tc2` are `unknown_parameter`.
7. **Properness, per instance** (`refs.resolve`, `filters.proper`).
   - For each laplace instance, `num` and `den` are read back from its writes. An element not written takes the model
     default: `den[0]` 1, the rest 0.
   - Trailing zeros are dropped. An empty denominator, or a numerator longer than the denominator, is `out_of_range` at
     the instance's statement, once.
   - Examples: `num=[1, 0], den=[1]` is proper; `num=[1, 2], den=[1]` is not. A subcircuit's `den=[k]` is refused only
     through its instance with k = 0.

### 2.4 `device.build` (build.zig `stage`, `couple`, `sensing`)

1. **Kinds.** A batch's kind is the catalog's device type, `catalog.Builtins.deviceType(.cccs/.ccvs/.kinduc)`, compiled
   from select.zig's rows. It never comes from the deck's text.
   - Every batch has `pins_per` = shown pins.
   - A hidden pair exists only on a sensor (`cccs`/`ccvs`, `refs_per` 1) or a coupling (`kinduc`, `refs_per` 2).
2. **Counting.** Before staging, each voltage source's sensors are counted (`Links.left`).
3. **A sensed source** (net_card.zig:120-128). Its pins' rows come first. Then its n- row is kept as `end` and replaced
   by a new **tap** row. Its internal unknowns follow.
4. **A sensor** (net_passive.zig `addBranchRef`). Its cp is the source's tap. Its cn is a new row, made **before** its
   own p, n rows; for the last sensor, cn is `end` instead. The tap then moves to cn.
5. **A coupling.** Its ports are its inductors' first internal rows (`Links.inner`). The inductors stage first: bucket
   `l` comes before `k`.
6. **The coupling's writes** (`couple`; net_passive.zig `addKinduc`, `winding`).
   - Its own writes, with `k` times `@sqrt(L1 * L2)`. Each L is its inductor's last `l` write, else the inductor's
     default.
   - Per winding: `l?tnom` is the inductor's `tnom` write, else `design.tnom_c`.
   - `l?temp`, `l?dtemp`, `l?tc1` and `l?tc2` are written only where the inductor writes them.
7. **Probes** (Jobs.zig `probed`, `publish.Batch.branch`). A ccvs and a voltage-output filter are probed at their
   `flow(p,n)` unknown. The order is V, L, the E cards (bucket e), then the deferred H cards, as in the legacy `br` table.
8. **Legacy row order** (phase 2, section 16). An F, H, W or K batch's pins are numbered at its bucket, and the batch is
   staged after every other, in the order f, h, w, k (`deferred`). A filter device stages in the bucket of its card
   letter, e or g (`filter_letters`). Subcircuit tags go on the pins' own rows, never on a tap.

### 2.5 Reads (root.zig `reads`)

`cccs`, `ccvs` and `mutual` are read. A `bsource` is read when `filters.filterOf` is not null. A `tline` stays unread.

### 2.6 Where the old pass contradicts the guide

None that reaches a differential. A `pole` is the guide's transfer in the legacy's a/b gain form; only the device
differs. The legacy K card takes the first two names, as ngspice does.

### 2.7 The guide (docs/using/language.md, on E6a's staged copy)

- **"Primitives"** gains: "A `mutual`'s `inductors=` names exactly two inductors."
- **"Behavioural sources"**, the `pole` row now reads: "the transfer `gain`·(s − z1)…(s − zn) / ((s − p1)…(s − pm)) of
  the control voltage, each root s = −α + j2πf; at most 8 poles and no more zeros than poles, each complex root with
  its conjugate; the roots are multiplied out in the order written. Its gain and roots are constants: they may read
  top-level parameters that no sweep varies, but not a subcircuit's own parameters nor `temper`" (lead: this narrows
  the language, so the guide says it).
- Its SPICE column now reads "`E1 p n POLE a b a z1 ... / b p1 ...`, `gain` = a/b".
- Oracle: `q test file src/frontend/esp/tests.zig` ("every example of the language guide reads with no problem"), rerun:
  `All 99 tests passed.`

## 3. Data shapes (the six questions)

| Question | `Batch.refs` | `Links` (build.zig, scratch) |
|---|---|---|
| What | per instance, the devices it names | per device id: first internal row, sensors left, tap row, chain end |
| How many | `refs_per` (0, 1, 2) × instances | `deviceCount`, and one base per batch |
| Writer | `refs.resolve`, once | `build`, then `stage` in bucket order |
| Reader | `device.build` | later batches' `stage` |
| Width | `DeviceId` u32: under 2^32 − 1 devices (`expand.rows_max`) | u32 rows |
| Lifetime | the design's arena | `scratch`, freed at return |

`Batch` is one row per device type, read once per batch: a cold row, so it gets no size assertion. `DeviceId` is
asserted to be 4 bytes. `refs.zig` keeps one `DeviceId` per pool name (arena). `filters.multiply` uses two stack arrays
of 9 f64 per side.

## 4. Public surface (verbatim in the staged files, with doc comments)

- **`design.zig`:**
  - `pub const DeviceId = enum(u32) { none = std.math.maxInt(u32), _ }`
  - `Batch.refs_per: u8 = 0` and `Batch.refs: []const DeviceId = &.{}`
  - `Batch.count` asserts the refs length.
  - `Tape`'s doc says what a `v` row and an `i` row hold.
- **`refs.zig`:**
  - `pub fn refsOf(primitive: []const u8) u8`
  - `pub fn resolve(arena: Allocator, deck: *const Deck, x: *expand.Expanded, devices: anytype) Allocator.Error![]const core.Diag`
- **`filters.zig`:**
  - `pub const filter_models`, `laplace_cap`, `roots_max`
  - `pub fn filterOf(s: prims.Bsource) ?struct { calls.Form, u32 }`
  - `pub fn multiply(gain: f64, zeros: []const f64, poles: []const f64, num: []f64, den: []f64) error{UnpairedRoot}!void`
  - `pub fn proper(num: []const f64, den: []const f64) bool`
- **`publish.zig`:** `Batch.branch: ?u32 = null`
- **`testing.zig`:** `Fake.name: []const u8 = ""`, and rows 8 to 15 of `fakes`

## 5. SIMD

There is no lane axis in what E6b-1 adds:
- A reference is one id lookup per referring instance. The corpus, by grep: `f` 6, `h` 6, `k` 5 decks.
- The chain and the coupling are integer bookkeeping inside `device.build`'s scalar staging, one vtable call per
  instance (P4).
- M = k·√(L1·L2) is computed per coupling, in the legacy's expression order, for equal bits.
- `multiply` runs once per `pole` statement, on constants, at template time. It is a degree-8 recurrence whose order is
  the determinism rule.
- `proper` is one short scan per laplace instance.

A filter's coefficients are template keys, which E4's lane path (`expand.values`, `W = expand.width`, with `W == 1` as
the oracle) already evaluates per instance.

## 6. Tests and their oracles

Every RED, GREEN and probe line below was measured (sections 15 to 18). A light probe takes one light run. A heavy root gets one combined
probe run after the step's own run.

### `src/core/tests/contract.zig` (light, `$Q test core`)

| Test | Oracle | RED on the base |
|---|---|---|
| "design ids: widths and sentinels" (+2 lines) | the stated widths | does not compile (no `DeviceId`) |
| "a batch's references ..." | by hand | does not compile (no `refs_per`) |

### `refs_test.zig` (light, `elab_tests.zig`)

| Test | Oracle | Probe that turns it RED |
|---|---|---|
| "refsOf ..." | the guide | `refsOf` returns 0 |
| "a flat deck ..." | 2.1 item 2, 2.2 | drop `b.refs = out` |
| "a probe inside a subcircuit ..." | "Names" | look up without `path` |
| "a name no instance ... one row per statement" | 2.1 items 5 to 7 | drop the kind check |
| "a laplace and a delay form ..." | 2.3 items 1 to 3 | do not append the control pins |
| "a laplace past nine ..., an improper transfer of any instance ..." | 2.3 item 7, 2.5 | `filters.proper` returns true; `reads` `.bsource => true` |
| "a pole form runs on the laplace device ..." | 2.3 item 4, by hand | `multiply` skips the gain (num [1]) |
| "a pole that reads a subcircuit parameter ..." (a top-level `.param` root is read and writes ordinals 1, 10, 11 = [1, 1000, 1], all read; a subcircuit's own is `not_expressible` 4003) | 2.3 item 4, the guide's sentence, by hand | `constant` accepts a tape (no row); `constant` returns 0 for a folded parameter: `81 passed; 0 skipped; 2 failed.` (refs_test.zig:244, and the pole test at :219) |

### `filters_test.zig` (light)

| Test | Oracle (by hand unless named) | Probe |
|---|---|---|
| "one pole ..." | num [2], den [1000, 1]; DC gain 0.002; pole −1000 | `rr = roots[2k]` (sign dropped) |
| "two real poles and a zero ..." | [12, 4] / [2, 3, 1]; DC gain 6 | the same probe |
| "a complex pair ..." | s² + 2s + 1 + (2π)², rel 1e-15 | drop the factor 2 of `ri` (a sign flip of `ri` cannot fail: a conjugate pair is symmetric under f → −f) |
| "a complex root without its conjugate ..." | net_filters.zig `rootProduct` | `paired` returns true |
| "proper ..." | net_filters.zig `addLaplace` | `trimmed` returns `c.len` |

### `root_test.zig` (light)

"the first statement no stage reads yet ...", one case added: F, H and K all read. Oracle: by hand. Probe: `.mutual`
back in the false list.

### `elab_agree.zig` (heavy, `frontend-Jobs`)

Oracle: the legacy path, which covers rows, the sense chain, kinduc `k` = M bits, the windings and the H1 and E1
probes.
- "two current-controlled sources on one source, a mutual inductance, a laplace and a delay filter ..."
- "a current-controlled source in each of two subcircuit instances ..."

Combined probe (as section 17 ran it): build.zig's `couple` drops the `@sqrt` factor, and the second sensor's model
blob has byte 0 flipped. Result: `run test 131 pass, 2 fail (133 total)`.
- refs: `kinduc[0].k: legacy 3f50624dd2f1a9fc, build 3fe0000000000000`
- sensed: `cccs[1].gain: legacy 3ff0000000000000, build 3ff0000000000001`

The row-order bugs of section 16 were red before their fix.

### `lang_deck.zig` (heavy, `tests-espice`)

"a cccs, a ccvs, a laplace, a pole and a delay filter at the operating point ...". Oracle: by hand from the models'
equations, with ngspice's sign, at relative tolerance 1e-9.

| Node | Value |
|---|---|
| v(b) | 0.5 V |
| v(c) | 1 V |
| v(d) | −0.25 V |
| v(g) | 0.75 V |
| v(q) | 0.001 V (the pole) |
| v(h) | −0.5 V |

Probes, each RED and each on its own assertion, all at lang_deck.zig:242:

| Probe | Message |
|---|---|
| combined: the sensor's hidden pins at ground, and `multiply` skipping the gain | `actual -8.47e-11, not within relative tolerance 1e-9 of expected 0.5` (v(b)) |
| the pole gain not applied (v(q) alone) | `actual 0.0005, not within relative tolerance 0.000000001 of expected 0.001` |
| the sense pair reversed, the sign of v(c) | `actual -1, not within relative tolerance 0.000000001 of expected 1` |

Each was its own run: they would hit different nodes of one loop, so the first failure would hide the others.

## 7. Steps

### Step 0: gates

`git log --oneline -1` shows E6a's last commit. `cmp` each base named in section 13 against E6a's staged copy. A
difference is a STOP: the author re-merges.

### Step 1: references, F, H and K, and the laplace, pole and delay filters

Copy every file of `$SPEC/E6b1/step1` except the `.diff`s to its path, then run:

```sh
$Q fmt <every changed .zig> ; $Q style <every changed .zig>
$Q test core
$Q test file src/frontend/elab_tests.zig
$Q test file src/frontend/esp/tests.zig
$Q check device ; $Q check frontend-Jobs ; $Q check tests-espice ; $Q check main
$Q utest device
python3 -I handoff/bin/loc src/frontend/elab src/device/build.zig src/core/design.zig src/frontend/Jobs.zig src/device/select.zig
```

Expected:
- `check_style.py` passes on every staged file now.
- `test core`: `All 162 tests passed.`
- `elab_tests`: `All 83 tests passed.` (70 + 13: refs_test 8, filters_test 5).
- `esp/tests.zig`: `All 99 tests passed.`
- `check device`, `frontend-Jobs`, `tests-espice`, `main`: `Q_EXIT=0`.
- `utest device`: `run test 45 pass (45 total)`.
- `loc`: production +418.

  | File | Before | After |
  |---|---|---|
  | template | 412 | 487 |
  | root | 105 | 111 |
  | publish | 180 | 182 |
  | refs | — | 122 |
  | filters | — | 75 |
  | build | 158 | 283 |
  | design | 84 | 89 |
  | Jobs | 342 | 350 |
  | select | 127 | 127 |

Subject: `elab: references by device id; current-controlled sources, mutual inductance, laplace, pole and delay filters`

Body:

```
Plan risk 3: an instance that names another device (a cccs's or ccvs's probe=,
a mutual's inductors=) holds its core.design.DeviceId in Batch.refs, an id
column (A2 rule 3 forbids ids in Design.value only). refs.zig resolves the
names after the expansion, in the referring instance's own subcircuit
(reader_subst.zig:140-146), refusing an unknown name (5004), a wrong kind
(3008) and a mutual of other than two inductors (3009). device.build wires
the hidden pins from them: the 0 V sense chain from a tap the source drives
(net_card.zig:120-128, net_passive.zig addBranchRef) and the mutual's branch
ports with M = k*sqrt(L1*L2) and its windings (addKinduc, winding).
A bsource whose value is a laplace, pole or delay form is an instance of
vcvs_/vccs_ x laplace/delay; a pole is multiplied out into laplace
coefficients in the order written, gain = a/b (the binder refuses the
pole models' infinite padding, params.zig:238); a laplace transfer is
judged proper per instance (net_filters.zig addLaplace). The guide says
inductors= names exactly two inductors, and what a pole's transfer is.
Ports stay unread (E6c). Oracle: by hand (refs_test, filters_test,
contract). Production +418 (loc).
```

### Step 2: the legacy path and the run as oracles

Copy `$SPEC/E6b1/step2`, then run:

```sh
$Q fmt ... ; $Q style ...
$Q utest frontend-Jobs
$Q utest tests-espice
```

Expected: `run test 133 pass (133 total)` and `run test 261 pass, 6 skip (267 total)`.

Subject: `elab: the legacy path and a hand operating point as the oracles of references and filters`

Body:

```
elab_agree: two pairs (two sensors on one source, a mutual, a laplace and a
delay filter; a sensor in each of two subcircuit instances) prepare as their
legacy twins, every bound field and deck field. lang_deck: the operating
point of a cccs, a ccvs, a laplace, a pole and a delay filter equals the
models' equations by hand (v(c) 1 V, v(d) -0.25 V, v(g) 0.75 V,
v(q) 0.001 V, v(h) -0.5 V); a pole runs on another device than the legacy
pass's, so no twin compares it. build_agree's expectSameRows compares each
instance's Model bytes, not its row index: device.build shares a row only
when the whole Model row is byte-identical (proto_store.zig:103-111,
133-142).
```

### Totals

- Production: +418 (measured), under the 500 stop line:

  | Part | Lines |
  |---|---|
  | `src/frontend/elab` | 1762 → 2042 (+280) |
  | build.zig | 158 → 283 |
  | design | +5 |
  | Jobs | +8 |

- Tests: +382 (measured).

  | File | Added |
  |---|---|
  | contract | +22 |
  | refs_test | +196 |
  | filters_test | +42 |
  | root_test | +1 |
  | testing | +10 |
  | elab_tests | +2 |
  | elab_agree | +78 |
  | lang_deck | +30 |
  | build_agree | +1 |

## 8. What E6b-1 must NOT do

- Ports: they are E6c's.
- `table`, expressions, `i()` in a tape, and a plain bsource's hidden pins: E6b-2.
- A W switch's `probe=`: E7, because it is a `.model` instance. It becomes a sensor by the same path once build.zig's
  `sensing` includes `cswitch`.
- `.model`: E7. Queries: E9.
- No models, no legacy files, no diagnostic codes, no change to `espice`'s default.

## 9. Integration, and facts only a run settles

- The legacy reader must prefix an F card's control name inside a subcircuit; `sensed_sp` depends on it. If not: STOP,
  because that is legacy behaviour.
- The catalog's name for the ccvs's and vcvs_laplace's branch, `flowZ28pZ2cnZ29`, and its index.
- kinduc must ask `$param_given` of `l?temp` alone. If not, the given bits differ: STOP with both sides.
- The chain's row order must equal the legacy's. If not, comparing modulo a node permutation is the lead's decision.
- `c.value` must fold a global parameter to a number; the `pole` guide sentence relies on it.
- `catalog.Builtins.deviceType(.kinduc)` and `(.vcvs_laplace)` must name enum members.
- Hash oracle: E5 section 9's route **[measure if the executable can be built]**.

## For the translator (SPRack)

18. A G or E card's `LAPLACE a b k0 k1 ... / d0 d1 ...` becomes `bsource i=` or
    `v=laplace(v(a, b), num=[k0, ...], den=[d0, ...])`. SCALE and a G card's M go into `num`, or into `m` on an `i=`
    source.
19. `POLE a b a z_α z_f ... / b p_α p_f ...` becomes `pole(v(a, b), a/b, zeros=[(z_α, z_f), ...], poles=[...])`. Write
    each complex root with its conjugate exactly. A root that reads a subcircuit parameter cannot be written (4003):
    fold it per instance first. SCALE, and a G card's M, multiply into the gain (net_filters.zig:105: `cardScale(dev, letter) * v[0] / v[nk]`).
20. `DELAY a b TD=` becomes `delay(v(a, b), td=)`.
21. A K card names two inductors, as ngspice reads it: nothing to rewrite.

## 10. Decisions taken here

1. **Hidden pins.** F, H and K take theirs from `select.zig` `pins_hidden = 2`, the catalog's own field. Every batch has
   `pins_per == pins_shown`.
2. **Sensor or coupling** is told by the catalog's device type, not the deck. It takes the same number of lines as the
   legacy letter.
3. **pwl tail.** The tail's last segment is the sensed device (2.1, item 4).
4. **Filter numbers.** Coefficients are number writes (correction 3). `gain` stays at the model default.
5. **Finding the filter devices.** `filters.filterOf` finds them by `name`, guarded by `@hasField`, so the existing
   test tables stay unchanged.
6. **`pole` constants.** `gain` and the roots are numbers at template time; anything else is `not_expressible`. Why:
   - A per-instance pole needs a home for its raw roots in the expansion: up to 33 numbers per instance, more than the
     laplace device's 19 writes.
   - `expand.zig` has no room for one (E6c splits it).
7. **Conjugates match exactly:** α equal, f negated. The legacy pairs within 1e-9 relative (VerA `zRootSecs`). The
   language takes the roots as written.

## 11. Lead questions

- Decision 6 accepted (lead, 2026-11-28); the guide says it (2.7).
- Checked, read-only: the corpus `pole` decks are `tests/conformance/tests/netlist/hspice/pole_step.sp` (lines 11-12)
  and `pole_source.sp` (lines 14-19).
  - Every gain and root in them is a literal at the top level. No subcircuit parameter means no regression.
  - Each complex root is written with its exact conjugate: 159.154943091895 and −159.154943091895; 1e3 and −1e3; 100
    and −100.
  - At most 2 roots a side.

## E6c inherits (ports; a separate section after E6b-1, lead)

- **Why it is separate** (correction 5).
  - `expand.zig` is at 478 of 500 code lines (E6a staged).
  - A port needs one more resistor (`<name>#res`, r = z0, `noisy = 0`) and one node per port source
    (net_card.zig:107-120), in three passes: `size`, `walk`, `values`.
  - A lowering at the template level collides: a TInst carries its statement's name (`duplicate_name` against the
    source) and its shape (`sources.shapeOf` would hand the resistor the source's plan values).
- **Steps.**
  1. Split `expand.zig` along its passes: a pure move, the total `loc` unchanged, the list of test names unchanged.
  2. Ports, about 70 lines: publish's `Plan.sources.bindings.ports`, the balanced legs, and the port-number checks
     (net_publish.zig `portList`).
- **The differential.** The z0 resistor and `#res` node permute the bound rows against the legacy (E6a correction 3), so
  it compares modulo a node permutation.
- **Until then** `port=`, `z0=` and `hblin_*` stay unread. The corpus has 39 `portnum` decks and 4 `hblin_` decks.

## 12. E6b-2 inherits

- **D:** `bsource` → `Design.tapes`, about 420 lines.
  - Elaborator, about 120: `v(node)` → `NodeId` per instance, and `i(name)` → `DeviceId` by refs.zig's lookup (own
    scope; the kind must be a device with a branch).
  - Device, about 300: lowering to the bsource opcodes, control pins, pieces (`cut`).
- **`table`**, as a pwlx tape.
- **The 2-node `bsource` pin count with the real catalog.** select.zig shows all 10 bsource ports (p, n, c0..c7), so a
  plain 2-node `bsource` is `port_count`. It needs `pins_hidden = 8`, with its control pins wired by the lowering.
  E6b-1 avoids the problem only for filter forms, by choosing their device first.
- **The device choice per instance** among `bsource`, `_i`, `_d` and `_di` (by output and `ddt`).
- **The assert** `tapes.len == 0` in `device.build`.
- **The `controlled` twin**, end to end.
- **It depends on `DeviceId`** (this section).

## 13. E6a facts relied on (E6a's staged files as committed in 3d90ddc; recheck when E6a lands)

Hashes (first 12 hex digits of sha256):

| File | Hash |
|---|---|
| expand.zig | 69dcbc6df247 |
| template.zig | a90d682bd97c |
| root.zig | b4d7724f233d |
| publish.zig | 67fe6270b8cd |
| testing.zig | 9cb58e64a99b |
| root_test.zig | ba012841b9be |
| build.zig | 21195ec1066d |
| elab_tests.zig | 74209f4d59db |
| elab_agree.zig | c5b5097d4e96 |
| lang_deck.zig | 0807b6099cf5 |
| docs/using/language.md | 3ce976f33f00 |

| # | Fact | Where |
|---|---|---|
| 1 | `instance` checks the pin count against `c.prim`'s row before the settings | template.zig:324-370 |
| 2 | `c.key` resolves `m`, else `mfactor` | template.zig:399 |
| 3 | `typed`'s doc: "a reference's are read by the pass that owns them" | template.zig:609-612 |
| 4 | batches come in device-row order, empty ones skipped; `pins_per` = `pins_shown` | expand.zig:593, 622 |
| 5 | `flat` = path + name | expand.zig:364 |
| 6 | a pwl tail's sources share the name | expand.zig:297 |
| 7 | `takesProduct`: cccs yes; ccvs and mutual no; bsource `i=` yes | expand.zig:647-653 |
| 8 | expand, then diags, then return on error | root.zig:86 |
| 9 | the reads false list | root.zig:151 |
| 10 | bucket order `vlifhwk...` | build.zig:65 |
| 11 | the pin assert | build.zig:135 |
| 12 | the ground fill | build.zig:157 |
| 13 | `publish.Batch` and its branch assert | publish.zig:49, 118 |
| 14 | `fakes` rows 0 to 7 | testing.zig:59 |

## 14. Stop rules

Stop, report and wait on any of these:
- a mismatch with this spec: a total, a RED message, a probe that does not fail, a `loc` count;
- a failing test;
- a compile error;
- anything unclear.

Report the file, the line, the command and its output. Never edit a test or an assertion to make it pass, never skip a
test, and never run a heavy root twice for one step.

## 15. Phase 2 record (base f710dc9, E6a landed; 2026-11-28)

The base checked out clean:
- All 11 base files are byte-identical to E6a's staged copies.
- `design.zig`, `contract.zig`, `select.zig` and `Jobs.zig` are unchanged since d02133e.
- All 14 facts of section 13 hold at the same lines.

Three things were respelled or corrected:
- **`zig fmt`** removed one trailing blank line each in `testing.zig` and `refs.zig`. Both are copied back into
  `step1`.
- **Two hand oracles were wrong** (`elab_tests`, first run: `81 passed; 0 skipped; 2 failed`):
  `expected X2.Fs, found x2.fs` and `expected Vx, found vx`.
  - The pool keeps names in lower case, and the guide says names ignore case (language.md:66, "Case").
  - The tests now compare names with `std.ascii.eqlIgnoreCase`. That follows the guide's rule, not the output.
- **One probe crashed** (`reads` `.bsource => true` gave ABRT). The unread loop indexed `unread` without checking it,
  so the test now asserts `unread != none` first.

Light runs:

| Command | Result |
|---|---|
| `q test core` | All 162 tests passed (161 + 1) |
| `elab_tests` | All 83 tests passed (70 + 13) |
| `esp/tests.zig` | All 99 tests passed |
| `fmt` and `style` | `Q_EXIT=0` |
| contract RED on the base `design.zig` | `error: ... has no member named 'DeviceId'` and `no field named 'refs_per'` |

Each light probe gave one RED run. Every probe went red:

| Probe | Result |
|---|---|
| refsOf0 | 4 failed |
| norefs | 2 failed |
| nopath | 2 failed |
| nokind | 1 failed |
| noctl | the named test panics (index 8, len 6 at expand.zig:281) with only the two `c.out.pins.append` lines removed; 4 failed when `n_pins += 2` is dropped too (measured at implementation, a826ab6) |
| propertrue | 2 failed |
| readsbsrc | 1 failed |
| nogain | 3 failed |
| consttape | 1 failed |
| rrsign | 5 failed: the fifth is refs_test.zig:244, the top-level-parameter writes check added in the review round (measured at implementation, a826ab6) |
| rifactor | 1 failed |
| pairedtrue | 2 failed |
| trimmedlen | 2 failed |
| mutualunread | 2 failed |

The planned `ri` sign probe does not go red: a conjugate pair is symmetric under f → −f. It is replaced by dropping the
factor 2.

Heavy runs:

| Command | Time | Result |
|---|---|---|
| `check device` | 99 s | `Q_EXIT=0` |
| `check frontend-Jobs` | 43 s | `Q_EXIT=0` |
| `check tests-espice` | 45 s | `Q_EXIT=0` |
| `check main` | 4 s | `Q_EXIT=0` |
| `utest device` | 181 s | `run test 45 pass (45 total)` |
| `utest frontend-Jobs` | 79 s | **`run test 131 pass, 2 fail (133 total)`** |
| `utest tests-espice` | 300 s | `run test 261 pass, 6 skip (267 total)` |

The `tests-espice` run is the hand oracle of 6: v(c) 1, v(d) −0.25, v(g) 0.75, v(q) 0.001 and v(h) −0.5 all hold.

**STOP: the legacy differential disagrees** (`utest frontend-Jobs`). Both elab_agree pairs fail at build_agree.zig:59
(`current_row`), which marks the rows that hold a current.

| Deck | Legacy current rows | New current rows | Rows |
|---|---|---|---|
| `sensed` | 6, 8, 10, 11, 12 | 8, 9, 10, 11, 12 | 13 |
| `refs` | …, 8, 12, 15, 16, 17 | …, 8, 11, 13, 14, 17 | 18 |

Both decks have the same count of current rows on each side, so the rows appear permuted. The hand-oracle run agrees
on every node value.

Hypothesis, unverified by a dump: in `sensed`, the legacy numbers the 5 deck nets first (rows 1-5). It then makes each
tap where the card binds, among the internal rows: V1 branch 6, tap 7, x1.vs branch 8, tap 9, x2.vs branch 10, then the
two F branches. `device.build` instead orders the taps with the nodes, ahead of every branch. `loc` is as staged:
`src/frontend/elab` 1762 → 2042, `build.zig` 158 → 264, production +399. The worktree is restored.

## 16. Phase 2, round 2: the legacy row order (lead: option (b), bound 25 lines)

### The cause, from a dump and from the legacy code

A temporary dump in elab_agree's `agree`, never staged, printed every frozen row's name and whether it holds a current.

Deck `sensed`, rows 1 to 12:

| Side | Rows |
|---|---|
| Legacy | `x1.q, x1.r, x2.q, x2.r, a, (cur), '', (cur), '', (cur), (cur), (cur)` |
| New | `x1.q, '', x1.r, x2.q, '', x2.r, a, (cur) ×5` |

Deck `refs`, rows 9 to 17:

| Side | Rows |
|---|---|
| Legacy | `c, d, g, (cur), h, '', (cur) ×3` |
| New | `'', c, (cur), d, (cur), (cur), g, h, (cur)` |

The legacy code explains it in three ways:
1. **Deferred binding.** net_card.zig:181 defers F, H and K, and :184 defers W. net_builder.zig:380-385 binds them in
   `resolveDeferred`, after every bucket. The new path staged them in their bucket, f and h right after v, l and i.
2. **Pins numbered early.** net_card.zig:69-79 calls `topoMark`, and net_topology.zig:96-99 calls `rowOf`, so every
   card's pins are numbered at its bucket, deferred cards too. A deferred card's tap and internal rows come only when it
   is bound.
3. **Tags on deck nets only.** net_builder.zig:251-258 (`tagSubcircuitNodes`) tags the deck's nets, never a tap. The new
   path tagged the sensed source's tap row in place of its n-.

Round 2 also found a fourth cause, in the refs deck: the filter devices have no card letter in select.zig, so they
staged after the resistors. The legacy binds them in bucket e or g.

### The fix (build.zig 264 → 279, +15)

- **`deferred = "fhwk"`.** A batch of these letters has its pins numbered at its bucket, and is staged after every
  other, in that order.
- **`filter_letters`.** `vcvs_*` take bucket e and `vccs_*` take bucket g.
- **Tags.** Subcircuit tags go on `node_rows[pin]`.

Production is now +414.

### Runs

| Run | Result |
|---|---|
| `q utest frontend-Jobs`, dump | `131 pass, 2 fail (133 total)` |
| `q utest frontend-Jobs`, deferred only | `131 pass, 2 fail (133 total)`; refs first differs at row 12 (was 11) |
| `q utest frontend-Jobs`, + pins at bucket, + tags | `131 pass, 2 fail (133 total)`; sensed now fails at `expectSameRows` (build_agree.zig:156) |
| `q utest frontend-Jobs`, + filter letters, + `model_of` dump | `132 pass, 1 fail (133 total)`. The refs pair passes: rows, chain, kinduc `k` = M, windings, probes. Dump: `DUMP model_of cccs[1]: legacy 1 build 0` |
| two more dump runs | the legacy's two cccs Model rows are byte-identical over the whole `model_stride` (no `DUMP byte` line), yet the legacy keeps two rows where `device.build` shares one |
| `q utest tests-espice` | `261 pass, 6 skip (267 total)`; the hand oracle holds with the new staging order |

### STOP

The one difference left is Model-row sharing in `sensed`. The legacy keeps one cccs Model row per instance; the new
path deduplicates two byte-identical rows. The rows, the values and every parameter agree.

`proto_store.zig:133-142` deduplicates on `append`, which both paths call (Builder.zig:256). The legacy rows must
therefore differ at staging and be equalised later; where, is not found yet.

Options for the lead:
- (a) Count model-row sharing as no difference for these instances: compare each instance's Model bytes, not
  `model_of`.
- (b) Spend one more dump run to find which legacy field differs at staging.

The combined heavy probes are not run: they wait on 133 pass.

## 17. Phase 2, round 3: comparing Model bytes, not Model rows (lead: option (a), for every deck pair)

### The change

The file is `src/frontend/tests/build_agree.zig`, staged in `step2` with `build_agree.diff`. In `expectSameRows`, the
check `expectEqual(ol.model_of[i], nl.model_of[i])` is replaced by an assert that `i` is below both counts.

Each instance is still compared field by field, through the named-field reader already there, over the Model row it
uses on each side. That covers every scalar table field and the `$param_given` bits. Every other comparison in the file
is unchanged.

### Why the row index is dropped

- A simulator evaluates each instance from its Model's bytes.
- `device.build` shares a row only when the whole Model row is byte-identical: it hashes and compares all of
  `asBytes`, padding included (proto_store.zig:103-111, 133-142). So an instance's Model bytes say everything the
  row index could.
- The row index only adds a layout detail. The legacy pass keeps byte-identical rows apart, while `device.build`
  deduplicates them (proto_store.zig:133-142).
- Why the legacy's two cccs rows differ at staging is unexplained and not needed.

### Runs

| Run | Result |
|---|---|
| `q utest frontend-Jobs` (67 s) | `run test 133 pass (133 total)` |
| Combined probe, `frontend-Jobs` | `run test 131 pass, 2 fail (133 total)` |
| Combined probe, `tests-espice` (294 s) | `run test 260 pass, 6 skip, 1 fail (267 total)` |

The `frontend-Jobs` probe, in build.zig, drops `couple`'s `@sqrt` factor and, for the second sensor only, flips the
model blob's byte 0:
- the refs pair fails at `kinduc[0].k: legacy 3f50624dd2f1a9fc, build 3fe0000000000000` (M = 1e-3 against 0.5);
- the sensed pair fails at `cccs[1].gain: legacy 3ff0000000000000, build 3ff0000000000001`. That is the per-field byte
  comparison over the row the instance uses (build_agree.zig:92).

The `tests-espice` probe leaves the sensor's hidden pins at ground and makes `multiply` skip the gain. lang_deck.zig:242
fails with `actual -8.47e-11, not within relative tolerance 1e-9 of expected 0.5`.

### Not rerun, and why

- `q utest tests-espice`: none of the files it compiles changed after its last run (`261 pass, 6 skip (267 total)`).
- The `device` root: no E6b-1 test lives there, so it gets no probe. Its run stands: `45 pass (45 total)`.

### Final totals

- Production +414:

  | File | Change |
  |---|---|
  | build.zig | 158 → 279 |
  | template | +75 |
  | root | +6 |
  | publish | +2 |
  | refs | +122 |
  | filters | +75 |
  | design | +5 |
  | Jobs | +8 |

- Test lines +374 (build_agree 216 → 217).
- The worktree is restored.

## 18. Phase 2, round 4: the review's fixes (current numbers)

### Code changes

| File | Change |
|---|---|
| build.zig | `assert(r != .none)` where a resolved reference is read: the sensor count, the sensor, the coupling's ports, `couple`. Now 283 code lines. |
| refs_test.zig | The top-level `.param` pole case also asserts `unread == none` and B1's writes, ordinals 1, 10, 11 = [1, 1000, 1], by hand. |
| build_agree.zig:9, :46 | Now say "the bytes of the Model row it uses". |
| language.md, `pole` row | Now reads "they may read top-level parameters that no sweep varies, but not a subcircuit's own parameters nor `temper`". |

### Strengthen: a full-stride Model byte compare, tried and dropped

The compare was `om[0..model_stride]` against `nm[0..model_stride]`, in `expectSameRows`. One `utest frontend-Jobs`
run gave `run test 122 pass, 11 fail (133 total)`:
- P4's three decks, all of E6a's and both of E6b-1's fail.
- Every one first differs at byte 3318 (0xCF6) of a 3320-byte Model.
- Legacy bytes 0xCF0-0xCF7 are `01 00 00 00 00 00 F0 3F`; the build's are `01 00 00 00 00 00 00 00`.

The differing byte is padding, which the two paths legitimately fill differently:
- A field scan over the Model type (`@offsetOf` of every field, temporary, not staged) found no field covering byte
  3318.
- That run printed its other stderr, but no `DUMP` line.
- The legacy leaves stale bytes in the padding after the 1-byte field at 0xCF0.

So the full-stride compare is dropped and the field compare is kept. Nothing was fitted.

The same mechanism, stale padding at staging, plausibly explains why the legacy keeps its two cccs rows apart: the
legacy hashes the padding too. This is unproven and not needed.

### Runs

| Run | Result |
|---|---|
| `q test file src/frontend/elab_tests.zig` | `All 83 tests passed.` |
| probe: `constant` returns 0 for a folded parameter | `81 passed; 0 skipped; 2 failed.` |
| `q test file src/frontend/esp/tests.zig` | `All 99 tests passed.` |
| `fmt` and `style` | `Q_EXIT=0` |
| `q utest frontend-Jobs`, the staged comparison plus a non-failing debug scan | `run test 133 pass (133 total)` |
| `q utest tests-espice`, build.zig changed | `run test 261 pass, 6 skip (267 total)` |
| probe: the pole gain not applied | `260 pass, 6 skip, 1 fail`: `actual 0.0005 ... expected 0.001` |
| probe: the sense pair reversed | `260 pass, 6 skip, 1 fail`: `actual -1 ... expected 1` |

`loc`:

| Part | Lines |
|---|---|
| `src/frontend/elab` production | 1762 → 2042 |
| `src/frontend/elab` tests | 2323 → 2572 |
| build.zig | 158 → 283 |
| Production, total | +418 |
| Tests, total | +382 |

### Recorded for the owner and for integration: untested, or not explained

- Why the legacy keeps two byte-identical cccs rows apart. Unexplained; likely its padding, as above.
- A sensed source with a pwl tail. Its tap order may differ from the legacy, which permutes rows; no number changes.
- Mixed E with E-LAPLACE, or G with G-DELAY, decks. The legacy interleaves them by card in one bucket; `device.build`
  stages one batch per device. The row order and the `i()` probe order may differ.
- K over an inductor with `scale`, `m`, or a subcircuit multiplier. `couple` reads the inductor's `l` write, as the
  legacy reads the value before its m.
- A G or E POLE with SCALE or M. The translator folds them into the gain (note 19).
- contract.zig: `Batch.count`'s refs assert has no behaviour probe. It is an assertion, and a test cannot fail it
  without a panic.
