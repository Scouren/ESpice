# Spec E6c: the expansion split in two, then ports (`port=`, `z0=`, `hblin_*`)

Read `RULES.md` in this directory first, then all of this file. Zig is 0.18.0-dev.349.

**Status: PHASE 2 done: every staged file compiled, run and probed by the author on 62b72c6 (section 14).** A
count marked *staged* was printed by `handoff/bin/loc` on the staged files; each **[measure]** below is filled in
section 14.

- **Section.** E6c of `E-elaborator-plan.md` part 4, as E6b-1's spec hands it over (`E6b1-references.md`, heading
  "E6c inherits"; committed in 8296557). Step 1 splits `src/frontend/elab/expand.zig` (481 of 500 code lines,
  *staged* count of f710dc9) as a pure move; steps 2 and 3 add ports.
- **Base.** `dev/netlist-language` with E6b-1 landed. Step 1's files are built on f710dc9's `expand.zig`, which E6b-1
  does not change. Steps 2 and 3 are built on E6b-1's staged files as committed in 8296557 under
  `handoff/spec/E6b1/` (hashes in section 12). When E6b-1 lands, the author rechecks them first.
- **Worktree.** The implementer's own, named by the lead. Spec author: the agent that wrote this file
  (`E6c` author); the implementer messages it.
- **Staged files.** `$SPEC` = this directory. `$SPEC/E6c/step1`, `step2`, `step3` hold each step's byte-exact files at
  their tree paths, plus a `.diff` for each file they replace (to read, not to apply).
- **Files owned.**
  - Step 1: create `src/frontend/elab/numbers.zig`; replace `src/frontend/elab/expand.zig`.
  - Step 2: replace `src/frontend/elab/{expand,numbers,template,sources,publish,root,testing,root_test,publish_test}.zig`,
    `src/frontend/elab_tests.zig`, `src/frontend/esp/schema_devices.zig` (one rule row), `src/device/build.zig`,
    `src/device/root.zig` (one export), `src/frontend/Jobs.zig` (one field of `prepareLanguage`'s batch table),
    `src/core/design.zig` (one doc comment), `docs/using/language.md` (a row and a paragraph); create
    `src/frontend/elab/ports_test.zig`.
  - Step 3: replace `src/frontend/tests/elab_agree.zig`, `src/tests/lang_deck.zig`.
  - Nothing else: no `models/*.va`, no legacy `Netlist/` or `Circuit/` file, no diagnostic code, no
    `build.zig` of the build system.
- **What `espice` runs by default does not change.** Only `Options.language`, the tests and `prepdump --lang` take the
  language path. The legacy `prepare` never calls the elaborator or `device.build`.

## The first questions, answered

1. **Scope.** A `vsource`'s `port`, `z0`, `hblin_h` and `hblin_s`: its z0 resistor and the node behind it in the
   design, the rows `device.build` gives them, the checks of a port and of the port list, and the `.sp` port list in
   `Plan.sources.bindings.ports`. Not in E6c: the analyses that read ports (`.sp`, `.lin`, `.hblin`: still unread), an
   `isource`'s `distof*`.
2. **Data.** No new column. A port resistor is an instance of the resistor batch; the source names it in
   `Batch.refs` (E6b-1's id column), `refs_per` 1 on a voltage-source batch with a port, `.none` for a source with
   none. A port's four values are the last plan values of its source (`Expanded.aux`).
3. **The oracles, named before the code.**
   - By hand, from docs/using/language.md "Sources" and "Names" and the old pass where the guide takes its rules
     (net_card.zig:103-159, net_cards.zig `sourcePort`, net_publish.zig `portList`): ports_test, publish_test.
   - The legacy path, every bound field and every deck field (elab_agree): a plain source first, and a port first
     with a capacitor (the cards in staging order, decision 3).
   - An operating point by hand: lang_deck. Its V1 and R1 alone are also in
     tests/conformance/tests/netlist/op/source_portnum_z0.sp, whose ngspice 44.2 run gives the same v(a) and i(v1)
     (provenance in its expected.json); its VP and R2 have no reference run and are derived by hand only.
4. **SIMD.** No new lane axis (section 5).
5. **Twins.** `two_port.esp`'s sources now elaborate; its `.sp` stays unread.

## 0. Hard facts

1. Only the wrapper runs Zig, one command at a time, from the top of the worktree, in the foreground (tool timeout
   600000 ms). `Q=handoff/bin/q`.
   - Light: `$Q test core`, `$Q test file src/frontend/elab_tests.zig`, `$Q test file src/frontend/esp/tests.zig`,
     `$Q fmt`, `$Q style`, `$Q asm src/frontend/elab_bench.zig`.
   - Heavy: `$Q check device|frontend-Jobs|tests-espice|main|tools-prepdump` and
     `$Q utest device|frontend-Jobs|tests-espice`. Run one only with `free -g` showing 10 GB and `df -h /home/user`
     15 GB available. Each heavy root at most once per step, plus one combined probe run per heavy root.
   - Never `q corpus`, `zig build test`, `zig` or `nix`.
2. Costs, E6b-1's (its spec section 15): `check device` 99 s, `frontend-Jobs` 43 s, `tests-espice` 45 s, `main` 4 s;
   `utest device` 181 s, `frontend-Jobs` 67 to 79 s, `tests-espice` 294 to 300 s. This section's own (section 14): check device 43 s, frontend-Jobs 38-85 s, tests-espice 42-43 s, prepdump 40 s; utest device 169 s, frontend-Jobs 68-152 s, tests-espice 278-289 s.
3. One commit per step: the subject and body given here, then the attribution lines your session is told to end
   commits with.
4. Base counts this spec starts from (E6b-1's measured totals): `q test core` 162; `elab_tests` 83; `esp/tests.zig`
   99; `utest device` 45 pass; `utest frontend-Jobs` 133 pass; `utest tests-espice` 261 pass, 6 skip (267 total).
   Rechecked on 62b72c6 (lead's runs at 427ae8f; elab_tests All 83 passed, by the author).

## 1. Plan corrections

**1. The size of ports.**
- *E6b-1 said:* "Ports, about 70 lines".
- *Fact (staged):* production +153 in step 2.

  | File | Before | After | What |
  |---|---|---|---|
  | expand.zig | 348 | 393 | count, place and name the resistor and its node; the source names it |
  | numbers.zig | 145 | 189 | z0 into `r`; `ports`, the checks (+1: review fix 8, no allocation without a port) |
  | publish.zig | 182 | 220 | n+ outside z0, the port list, no card, no output node; cards in staging order (+10) |
  | build.zig | 283 | 306 | n+ and n- before `#res`; the resistor's proto first; `stageRank` (+7); +5: review fixes 6 (the tail's n-) and 7 (the source's proto once) |
  | template.zig | 487 | 491 | the four plan values |
  | sources.zig | 161 | 164 | `port_width`, `port_max`, `Shape.port` |
  | device/root.zig | 18 | 19 | exports `stageRank` |
  | Jobs.zig | 350 | 351 | `.rank` of each publish batch |

- *This spec (lead, Q1 and Q2):* the stop line for step 2 is 165; +153 is under it.

**2. The differential.**
- *E6b-1 said:* "The z0 resistor and `#res` node permute the bound rows against the legacy, so it compares modulo a
  node permutation."
- *Fact:* a node permutation is not the only difference. For a portnum V card the legacy pass (net_card.zig:103-120,
  Builder.zig `addDevice`):
  - numbers n+ and n- (topoMark), then `#res`, then the branch;
  - adds the resistor at the V card, so its instances come before every R card's and take the first card indices
    (`countCard` counts it, with no name);
  - makes the resistors' proto at the first port, before the sources' if that port is the deck's first V.
  So batch order, instance order and card indices differ too, and a comparison modulo all of them would be weak.
- *This spec:* match the legacy, as E6b-1 did. Measured cost (*staged*):
  - build.zig +11: number n+ and n- first; make the resistor's proto first;
  - expand.zig: the resistors as the first rows of their batch, about 6 of its 45 lines.
  Both are under the 25-line bound. The cards' order costs 19 more (decision 3, lead): matched too.

**3. Where a node is numbered.**
- *E6a said (correction 3):* `device.build` gives `#res` its row before n+, which only the resistor meets.
- *This spec:* `device.build` numbers a port source's n+ (its resistor's first pin) and n- before the source's own
  pins (2.3).

**4. The passes.**
- *E6b-1 said:* "in three passes (size, walk, values)".
- *This spec:* the three, plus `numbers.ports` after the values (the checks) and `publish` (the rows).

## 2. The rules

### 2.1 Reading (template.zig `source`; esp/schema_devices.zig; sources.zig `reads`)

1. A `vsource` given `port` is a port. Its four plan values are its last ones, after a pwl's points
   (`sources.port_width` = 4):
   - the number;
   - `z0`, 50 when not given;
   - `hblin_h`, 0 when not given;
   - `hblin_s`, 1 when not given.
   Example: `V1 (a 0) vsource dc=1V port=1 z0=75Ohm` keeps `{1, 75, 0, 1}` last.
2. `z0`, `hblin_h` and `hblin_s` need `port`: the reader's rule row (`.requires`), `needs_earlier_argument` naming
   `port`. The old rule named `z0` alone. The guide's row for `hblin_h`, `hblin_s` says "they need `port` on the same
   source".
3. `port`, `z0`, `hblin_h` and `hblin_s` are read (`sources.reads`). An `isource` takes none: `port=` there is
   `unknown_parameter`, as before.

### 2.2 The expansion (expand.zig `size`, `walk`, `port`; numbers.zig `writeOf`, `ports`)

1. **The resistor and its node.** Each expanded instance of a port source gets:
   - a node named `<the source's flattened name>#res`, owned by the source's subcircuit instance, made right after the
     source's pins in the walk;
   - a resistor from the source's n+ to that node. The source's n+ becomes that node.
   A name already taken by a node is `duplicate_name` at the statement.
2. **The resistor's place.** The port resistors are rows 0, 1, … of the resistor batch, in walk order, before every
   resistor statement's rows. Their writes are the batch's first, two each:
   - `r`, the instance's `z0` (filled by `numbers.writeOf`);
   - `noisy` = 0.
   Each resistor's statement row (`Expanded.stmts`) is its source's.
3. **The source names its resistor.** A voltage-source batch with a port has `refs_per` 1:
   - `refs[k]` is the resistor's `DeviceId`: the resistor batch's first id, plus its row;
   - a source with no port, and each source of a pwl's tail, has `.none`.
4. **The device table.** It has a `resistor` row that resolves `r` and `noisy`, as the catalog has; this is asserted.
   `testing.fakes`' resistor gains the key `noisy`.
5. **The checks** (`numbers.ports`, after the values, only when no error row exists yet). Each is `out_of_range` at
   the source's statement, its argument the key, once per statement.

   | Problem | Argument |
   |---|---|
   | a number that is not a whole number from 1 to `sources.port_max` (1024) | `port` |
   | a `z0` that is not above 0 | `z0` |
   | an `hblin_h` that is not a whole number from −1024 to 1024 | `hblin_h` |
   | an `hblin_s` other than 1 and −1 | `hblin_s` |
   | a third source on one number | `port` |
   | a balanced port's second leg whose `z0` or n- (past a pwl's tail) differs from the first's | `port` |
   | with none of the above: a number missing below the highest, reported at the source of the highest | `port` |

   A design with no port source (`Res.n` 0) skips the checks and allocates nothing (review fix).
   These are the old pass's rules (net_cards.zig `sourcePort`, net_publish.zig `portList`: "a card error wins over a
   gap"), with one new rule: the number must be a whole number. The old pass accepted any number from 1 to 1024 and
   truncated it (net_cards.zig:152-156, `@intFromFloat`), so `port=1.5` ran as port 1; here it is refused
   (translator note 24).

### 2.3 Binding (build.zig `stage`)

1. A voltage-source batch with `refs_per` 1 is a port batch. Assert: `refs_per == named` or port.
2. Before a port source's own pins, its rows come in the legacy order: n+ (its resistor's first pin), then n-. Its
   own pin 0, the `#res` node, then gets the next row, then the sense tap (if any), then its branch. This is
   net_card.zig:103-130's order: pos, neg, `#res`, tap, branch. n- is the deck's n-: for a source with a pwl tail
   (past 64 points) it is the second pin of the tail's last source, found by the scan publish uses (`end`), here
   over the tail's shared name (expand.zig: a tail's sources take the statement's flattened name, which no other
   instance has); the source's own pin 1 is the first joint, numbered after `#res` (legacy: pos, neg, `#res`,
   joint, branch). Review fix: the staged file first numbered `pins[k * pins_per + 1]`, the joint.
3. The resistor's proto is made before the source's own proto (Builder.zig `addDevice` order). The source's own
   `protoOf` moves from before the instance loop to after the first instance's port block: the same proto, found
   once per batch (review fix: the staged file called it per instance, a linear scan each).
4. The resistors themselves stage in bucket `r`, in design order. That is the legacy's instance order, because they
   are the batch's first rows.

### 2.4 Publishing (publish.zig `publish`)

1. A port source's `pos` (V table, drive, port row) is n+ outside z0: its resistor's first pin, the deck's node, as
   the legacy's `pos`.
2. The port list. Ports are ordered by number. A second source on a number is that port's `balanced` − leg, the
   first in design order its + leg. Each row has:
   - `node` = pos, `branch` = the source's branch, `neg` = the source's own n- (past a tail), `z0`;
   - `band` = (`hblin_h`, `hblin_s`).
3. Port resistors are not cards and not devices of the deck's count (`n_devices`). They still take their card
   indices, so an R statement's index counts them, as `countCard` does.
4. The `#res` node is never the output node (the legacy's last *deck* net). It is a named node, so it is a probe,
   `v(<source>#res)`, as in ngspice's raw file.

### 2.5 Where the old pass contradicts the guide, or the guide is silent

- `hblin_*` without `portnum`: the old pass ignores them; the guide's row says they are the port's band. Now
  refused (2.1 item 2). Its oracle is a hand test (ports_test, test 4). Translator note 22.
- A sensed port source: the old pass writes the sense chain's tap as the port's `neg` (net_card.zig:149-155,
  `chain_end`). This path writes the source's own n-. The voltage is the same through 0 V sense sources. No corpus
  port deck has an F or H card (grep, section 11). Not compared; no test.
- A port inside a subcircuit: the old pass labels the node `v.x1.vp#res` (its card name), the guide's names give
  `x1.vp#res` (tools/flat_name.zig maps the two). It also tags only deck nets, where `device.build` tags every pin's
  row. Not compared against the legacy; hand test 2 checks the names. No corpus port deck has a subcircuit.

## 3. Data shapes (the six questions)

| Question | Port resistor | `refs` of a source batch | A port's plan values | `numbers.ports` tables |
|---|---|---|---|---|
| What | one resistor instance per port source instance | the resistor's `DeviceId`, or `.none` | number, z0, hblin_h, hblin_s | per number: legs (u8), first z0 (f64), first n- (NodeId) |
| How many | one per expanded port instance; `Res.n`, counted by `size` (`total[4]`) | one per row of the batch | 4 per port instance | `port_max` + 1 rows each |
| Writer | `walk` (`port`), `numbers.writeOf` (`r`) | `walk` (`port`) | `numbers.values` | `ports` |
| Reader | `device.build`, `publish` | `device.build` (rows, proto), `numbers`, `publish` | `numbers.ports`, `writeOf`, `publish` | `ports` alone |
| Width | rows of the batch: u32 (`rows_max`) | `DeviceId` u32 | f64, as every plan value | u8 legs: 3 matter (saturating) |
| Lifetime | the design's arena | the design's arena | the arena | the arena |

`Res` is six scalars on the cold `Expander`, so it gets no size assertion. The `Cols` row gains one slice.

## 4. Public surface (verbatim in the staged files, with doc comments)

- **expand.zig:** `pub const Expander = struct` (was private; public for `numbers.zig`; no caller of `expand` reads
  it). `expand`'s signature is unchanged.
- **numbers.zig** (new in step 1):
  - `pub fn values(x: *Expander, comptime W: comptime_int, stack: []lanes.Lanes(W)) Allocator.Error!void`
  - `pub fn lists(x: *Expander, devices: anytype) Allocator.Error!void`
  - step 2: `pub fn ports(x: *Expander) Allocator.Error!void`
- **sources.zig:** `pub const port_width: u32 = 4`, `pub const port_max: u32 = 1024`, `Shape.port: bool = false`.
- **design.zig:** `Batch.refs_per`'s doc names a voltage source's port resistor. No code changes.
- **build.zig / device root:** `pub fn stageRank(device: core.DeviceType) usize`, exported as `device.stageRank`;
  the private `bucket` now takes the device type.
- **publish.zig:** `Batch.rank: u32 = 0` (range: under 64, `bucket_order.len + deferred.len` = 30).

## 5. SIMD

There is no lane axis in what E6c adds:
- `z0` and the number are template keys, which E4's lane path (`numbers.values`, `W = expand.width`, `W == 1` the
  oracle) already evaluates per instance.
- Copying `z0` into `r` is one store per port instance.
- `ports` is one scan over the port sources (at most 1024 numbers).
- Binding adds two row lookups per port source to `device.build`'s scalar staging.
- The corpus has 39 `portnum` decks with 58 port cards in all, at most 3 per deck (grep).

## 6. Tests and their oracles

Every RED, GREEN and probe line is measured (section 14). A light probe takes one light run. A heavy root gets one combined
probe run after the step's own run.

### Step 1: no test changes

Oracle: the existing tests of every root that compiles `expand.zig`. The name list of `elab_tests` is compared
before and after (`grep -h '^test "' src/frontend/elab_tests.zig src/frontend/elab/*_test.zig | sort`); the two
lists must be byte-identical.

### `ports_test.zig` (new, light, `elab_tests.zig`)

| Test | Oracle | Probe that turns it RED |
|---|---|---|
| "a port source drives the node behind its z0 resistor, the first of its batch: n+ to <name>#res, r its z0, noisy 0" | 2.1, 2.2 items 1-3, by hand | expand.zig `port`: `x.value[r.first[q] + 1] = 1;` (noisy 1) |
| "a port inside a subcircuit: each instance its own resistor, its node by path, its number and z0 from its parameters" | "Names", by hand | numbers.zig `writeOf`: `c.aux_first[k + 1]` → `c.aux_first[made[0] + 1]` |
| "a port out of range, a third source on a number, legs that differ and a gap are refused at their statements, the key the argument" (14 decks) | 2.2 item 5, `sourcePort`, `portList` | numbers.zig `ports`: the gap's `if (top > 0 and ...` → `if (false and top > 0 and ...` |
| "hblin_h and hblin_s need port on the same source, the guide's sentence: needs_earlier_argument; an isource takes no port" | 2.1 items 2, 3; the guide's sentence | schema_devices.zig: the rule back to `.{ .requires, "z0", "port" }` |

### `publish_test.zig` (light): two tests added

"three ports, one balanced, bound: each source's n+ outside its z0, the port list, and the resistors no card and no
device".
- Oracle: the old pass by hand (2.4; net_card.zig:103-159, net_publish.zig `portList`, net_builder.zig `publish`).
- Probe: publish.zig `const pos = if (port) ...` → `const pos = if (false) ...`.

"a port first in the deck and a capacitor: the cards in the order the batches staged, not the order their protos
were made".
- Oracle: the old pass by hand: net_builder.zig `build`'s bucket order `vlifhwkabcdeg...` and Builder.zig
  `countCard` (cards as bound); the ranks 19, 0, 9 are the places of r, v, c in that order.
- Probe: publish.zig without the `std.sort.insertion(u32, order, bound.batches, earlier);` line (cards come
  `d0:r1:1 d4:v1:0 d1:c1:0`).

### `root_test.zig` (light): one case changed

"the first statement no stage reads yet ...": the case `V1 (a 0) vsource dc=1V port=1` expected "V1". It is now
`... port=1 z0=50Ohm hblin_h=1 hblin_s=-1` and expects "" (all read).
- Oracle: `Elaborated.unread`'s doc.
- Probe: sources.zig `reads` without `"port", "z0", "hblin_h", "hblin_s"`.

### `elab_agree.zig` (heavy, `frontend-Jobs`): two pairs added

- "three ports, one balanced and one with a band, prepare as their legacy twin: each z0 in series, its node, the port
  list": a plain V first, a port with an AC drive, one with `hblin_h=1 hblin_s=-1`, a balanced port.
- "a port first in the deck and a capacitor prepare as their legacy twin: the resistors' proto first, the cards in
  staging order".
- "a port on a pwl past 64 points, its n- no ground, prepares as its legacy twin: n- numbered past the tail, before
  the node behind z0" (review fix 6): `V1 a c PWL(65 points) portnum 1 z0 50`, R1 a-0, R2 c-0. Probe: build.zig's
  port block numbers `batch.pins[k * batch.pins_per + 1]` (the first joint) instead of the tail's end pin; RED at
  build_agree.zig:62 (`current_row`).
- Oracle: the legacy path, every bound field and every deck field, `cards` in order.
- Combined probe (one run): build.zig without the port block's two `rowOf` lines, and Jobs.zig `.rank = 0`.
  Expected: exactly these two tests fail, the first at `current_row` or a node name (build_agree.zig:62-63), the
  second at the same or at `cards`.

### `lang_deck.zig` (heavy, `tests-espice`): one test added

"a port source into a matched load at the operating point: its z0 in series, the node behind it at the source's
value".
- Oracle: by hand. V1 and R1 also by ngspice 44.2's `.op` of op/source_portnum_z0.sp, which shares only those two
  cards: v(a) 0.5 V, i(v1) −10 mA. VP and R2 by hand only: v(b) = 3k/(1k + 3k) = 0.75, i(vp) = −1/4k = −0.00025.
- Expected values: v(a) 0.5, v(v1#res) 1, i(v1) −0.01, v(b) 0.75, v(vp#res) 1, i(vp) −0.00025. Relative tolerance
  1e-9, the solve's rounding of a linear circuit.
- Combined probe (one run): numbers.zig `writeOf` reads `z0` one slot early (`- sources.port_width + 0`, the
  number), so V1's resistor is 1 Ohm. Expected: v(a) = 50/51, not 0.5.

## 7. Steps

### Step 0: gates

1. `git log --oneline -1` shows E6b-1's last commit.
2. `cmp` every base file named in section 12 against its staged copy in `handoff/spec/E6b1/`.
3. `git diff f710dc9 -- src/frontend/elab/expand.zig src/frontend/elab/sources.zig src/frontend/elab/publish_test.zig src/frontend/esp/schema_devices.zig`
   is empty.
4. Each count of section 0, item 4, holds.

A difference is a STOP: the author re-merges.

### Step 1: the expansion's numbers in their own file, a pure move

Copy `$SPEC/E6c/step1/src/frontend/elab/{expand,numbers}.zig` to their paths, then run:

```sh
grep -h '^test "' src/frontend/elab_tests.zig src/frontend/elab/*_test.zig | sort > /tmp/e6c-names-before   # before the copy
$Q fmt src/frontend/elab/expand.zig src/frontend/elab/numbers.zig ; $Q style src/frontend/elab/expand.zig src/frontend/elab/numbers.zig
$Q test file src/frontend/elab_tests.zig
$Q asm src/frontend/elab_bench.zig
$Q check frontend-Jobs ; $Q check tests-espice ; $Q check main ; $Q check tools-prepdump
grep -h '^test "' src/frontend/elab_tests.zig src/frontend/elab/*_test.zig | sort | diff /tmp/e6c-names-before -
python3 -I handoff/bin/loc src/frontend/elab
```

What moves, and what changes spelling:
- `numbers.zig` takes, unchanged, `values`, `writeOf`, `lists` and `eval`. They become free functions over
  `*Expander`: `values` and `lists` public, `writeOf` and `eval` private.
- `Expander` becomes `pub` and moves above `Cols` (the style checker's order).
- Spelling changes only:
  - `x.eval(W, ...)` → `eval(x, W, ...)`, 3 sites;
  - `x.writeOf(W, ...)` → `writeOf(x, W, ...)`, 1 site;
  - `x.values(W, ...)` → `numbers.values(&x, W, ...)`;
  - `x.lists(devices)` → `numbers.lists(&x, devices)`.
- New lines: 12 (*staged*, the line multiset compared by a script):
  - `numbers.zig`'s 11 imports and aliases;
  - `expand.zig`'s `const numbers = @import("numbers.zig");`.
- The header text says where the value pass went.
- `loc` (*staged*): expand.zig 481 → 348, numbers.zig 145; production +12.

Expected:
- `elab_tests`: unchanged, All 83 tests passed (measured).
- Each check: `Q_EXIT=0`.
- `asm`: `Q_EXIT=0` (the bench still compiles).
- The name-list diff: empty.

Subject: `elab: the expansion's value pass in its own file, numbers.zig, a pure move`

Body:

```
expand.zig stood at 481 of 500 code lines with ports still to come. Its
third pass moves unchanged to numbers.zig: values, writeOf, lists and
eval, as free functions over expand.Expander (now pub, and above Cols as
the file order wants); size and walk stay with the state. Only spelling
changes: x.f(W, ..) becomes f(x, W, ..) at five sites, and the struct is
pub. The new file's eleven imports and aliases and one import are the
only new lines: production +12 (loc). No test changes; the elab test
name list is the same before and after.
```

### Step 2: ports

Copy every file of `$SPEC/E6c/step2` except the `.diff`s to its path, then run:

```sh
$Q fmt <every changed .zig> ; $Q style <every changed .zig>
$Q test core
$Q test file src/frontend/elab_tests.zig
$Q test file src/frontend/esp/tests.zig
$Q asm src/frontend/elab_bench.zig
$Q check device ; $Q check frontend-Jobs ; $Q check tests-espice ; $Q check main ; $Q check tools-prepdump
$Q utest device
$Q utest frontend-Jobs
$Q utest tests-espice
python3 -I handoff/bin/loc src/frontend/elab src/device/build.zig src/device/root.zig src/frontend/Jobs.zig src/core/design.zig src/frontend/esp/schema_devices.zig
```

Expected:
- `check_style.py` passes on every staged file (*staged*: yes, file by file).
- `q test core`: 162, unchanged (design.zig: a doc comment).
- `elab_tests`: All 89 tests passed (83 + ports_test 4 + publish_test 2; measured).
- `esp/tests.zig`: All 99 tests passed (measured).
- `utest device`: 45; `utest frontend-Jobs`: 133; `utest tests-espice`: 261 pass, 6 skip (267 total). Each is
  unchanged, and each existing pair must still bind as its legacy twin after the `protoOf` move (measured: 45, 133, 261 + 6 skip).
- `loc`: production +160 (measured: +154 with the `lists` fix, correction 1 lists +153 before it; +6 the review's fixes 6-8).

Light probes: section 6, one run each, every one RED (section 14; P1 and P5 as re-aimed there).

Subject: `elab: ports: port=, z0= and hblin_* as a z0 resistor, the node behind it and the .sp port list`

Body:

```
A vsource given port= is S-parameter port n with its z0 in series
(language.md "Sources"). The expansion gives each port instance a
resistor from n+ to a new node <name>#res, which the source drives
instead (net_card.zig:107-120): r its z0, noisy 0, the first rows of the
resistor batch, which the source names in Batch.refs (refs_per 1). The
four values are the source's last plan values; numbers.ports refuses a
number, z0 or band out of range, a third leg, an unbalanced leg and a
gap as out_of_range with the key (net_cards.zig sourcePort,
net_publish.zig portList), and a number that is not whole, which the
old pass truncated; a deck without ports skips it. device.build numbers
n+ and n- (past a pwl's tail) before #res and makes the resistor's proto
first, as the legacy V card does, and finds the source's own proto once
per batch; publish writes each source's pos outside z0, the port list by
number with balanced legs, and leaves the resistors out of the cards and
the device count and #res out of the output node. Cards publish in the
order device.build staged their batches (device.stageRank through Jobs),
the legacy's card order, which prepdump's report dump prints and
golden.sh pairs hashes. The reader refuses z0 and hblin_* without port;
the guide says so, and the ranges, the numbering and the node.
Oracle: by hand (ports_test, publish_test). Production +160 (loc).
```

### Step 3: the legacy path and a hand operating point as the oracles of ports

Copy `$SPEC/E6c/step3`'s two files, then run:

```sh
$Q fmt src/frontend/tests/elab_agree.zig src/tests/lang_deck.zig ; $Q style src/frontend/tests/elab_agree.zig src/tests/lang_deck.zig
$Q check frontend-Jobs ; $Q check tests-espice
$Q utest frontend-Jobs
$Q utest tests-espice
```

Expected: `frontend-Jobs` 135 (133 + 2), 136 with the review's pwl pair; `tests-espice` 262 pass, 6 skip (268
total). On the merged branch (after e3c6c92): 145 and 286 pass, 6 skip (292) (section 14). Then each combined heavy probe
of section 6, once (section 14).

Subject: `tests: ports against the legacy path, and a matched load by hand`

Body:

```
elab_agree: a deck of a plain source, a port with an AC drive, one with a
band and a balanced port, and a deck whose first source is a port beside
a capacitor, prepare as their legacy twins, every bound field and deck
field: rows, batch and instance order, the cards in order, the port list.
A port on a 65-point pwl whose n- is no ground does too: n- is numbered
past the tail, before #res (red without step 2's tail scan).
lang_deck: a port into a matched load and one into 3k at the operating
point equal the guide's divider by hand: v(a) 0.5 V, i(v1) -10 mA,
v(b) 0.75 V, i(vp) -0.25 mA. V1 and R1 alone are also in
op/source_portnum_z0.sp, whose ngspice 44.2 run gives the same v(a) and
i(v1); VP has no reference run.
```

### Totals

- Production (measured): step 1 +12, step 2 +160 (with the review's fixes 6-8), step 3 0: **+172**.
- Tests (*staged*): ports_test +143, publish_test +61, elab_agree +58, lang_deck +21, root_test 0 (one case changed),
  elab_tests +1: **+284**.

## 8. What E6c must NOT do

- `.sp`, `.lin`, `.hblin`, `.net` and the queries that read ports: still unread (their sections).
- An `isource`'s `distof*`.
- No `Jobs.zig` change but `.rank`. No model, no legacy file, no diagnostic code. No change to `espice`'s default.
- No relaxing of `build_agree.zig` or `elab_agree.zig`'s comparisons, and no sorting in prepdump (lead, Q1).
- No new seam for "internal devices": one case.

## 9. Integration, and facts only a run settles

- **The port resistor's Model bytes.** The legacy adds it from a struct literal, `.{ .r = z0, .noisy = 0 }`, with no
  `deriveModel` (net_card.zig:119). This path binds it through the binder, with the host fields. The resistor's
  `$param_given` set covers `temp` and `tce` only (resistor.va:52-54), so the given bits match. Whether `tnom` and
  the `__` host fields match the literal's defaults only a run tells. If they differ: STOP with both sides.
- **The labels.** The legacy labels `#res` with `dev.name`; whether that is lower case as the pool's, only a run
  tells.
- **Topology.** The legacy topology of the port deck must be the default, as the language path's is.
- **The corpus.** Every `portnum` deck also has `.sp`, `.lin`, `.hblin` or `.ac`, so none reaches the new path yet.
  `op/source_portnum_z0.sp` waits on `.ac` and `.tran ... 3u` alone.

## 10. Decisions taken here

1. **The resistor in the design.**
   - It is a resistor instance named as its node, `<source>#res`.
   - It is one of the first rows of its batch, and its source names it in `Batch.refs`: the column's documented use
     extends from "the hidden pins' devices" to "the device binding numbers with it".
   - Why: the legacy binds it at the V card, so its instance order, its card index and its rows follow the source.
2. **The checks live in the expansion** (`numbers.ports`), not in `publish`: they need every value, and `publish`
   reports nothing. The legacy's error names become `out_of_range` with the key as the argument (an existing code,
   decision of no new code). The rules are the legacy's but one: a number that is not whole is refused, where the
   legacy truncated it (2.2 item 5; translator note 24).
3. **The cards follow the staging order** (lead, Q1).
   - The legacy lists cards in the order it binds them (Builder.zig `countCard`), bucket by bucket, while the
     resistors' proto, made at the first port, moves the resistor batch ahead of its bucket in the frozen circuit.
   - `device.stageRank` (build.zig, exported by device/root.zig) gives a device type's staging place: its bucket,
     the deferred letters after all. Jobs writes it into each `publish.Batch` (`.rank`); `publish` walks the
     batches by rank, ties in bound order, so cards, probes and the V and I tables come in staging order; `ports`
     (the emir ports) stay in bound order.
   - Without a port, rank order is bound order (the protos are made as the batches stage), so nothing else moves.
   - Why matched: the order is read only by prepdump's report dump (prepdump.zig:49-52, 318-340), hashed by
     golden.sh pairs; matched here. Sorting in prepdump would move every recorded baseline hash.
4. **`hblin_*` need `port`** (2.5; lead, Q3): a reader rule row, and the guide's row sentence.
5. **A port's `neg` is the source's own n-**, not a sense tap (2.5).

## 11. Lead questions, and corpus facts

- **Q1 (lead):** the difference was to be accepted only if no output depends on the order. The grep (read-only)
  found one: the order is read only by prepdump's report dump (prepdump.zig:49-52, 318-340), hashed by golden.sh
  pairs; matched here (decision 3, +19 lines, step 2's stop line raised to 165 by the lead). Every reader of `core.Deck.cards` and of what is derived from it:

  | Reader | Uses | Output depends on the order? |
  |---|---|---|
  | core/validate.zig:564 `dcTargetExists` | scan for (type, index) | no: a pair is unique |
  | Jobs.zig:289 → analyses.zig:112-162 → analysis_card.zig:41 → analysis_time.zig:46-61 `dcTarget` | first card whose name matches | no: names are unique across batches; a pwl tail's sources share a name inside one batch, whose order does not change |
  | publish.zig `CardNames.init` → `card_names` (core/query/card_names.zig:41-65) | dense table by (type, index), first row wins on a repeat | no: no pair repeats |
  | `card_names` readers: espice/emir_json.zig:102-116, analysis/sweep/sens.zig:127, 230, ac/sens_ac.zig:46, ac/noise.zig:107, 130, dc/dcmatch.zig:210, 225, analysis/session_sched.zig:222, analysis/schema.zig:45, 53, tools/prepdump.zig:251 | `get(type, index)` | no: their order is the circuit's batches' |
  | **tools/prepdump.zig:49-52 (`report_fields` holds `cards`), 318-340 `deckFields`** | prints `cards[i]=` one row per line into the report dump, full and semantic, and hashes it | **yes**: the report's semantic hash, which `tools/golden.sh pairs` compares between a deck and its language twin (plan part 6, G-goldens.md A.4-A.6) |

  The legacy-only readers (prepared_deck.zig `acOverrides`, `frozenIndices`, `cardModels`, prepared_opvars.zig,
  mosra.zig, variant_planner.zig, variant_tuning.zig, variant_mismatch.zig, variant_wcd.zig) take the legacy
  `bound.cards` (Jobs.zig:392), never the language path's. No corpus deck reaches the new path with a port yet, so
  no recorded pair changes today; a port-first twin's report hash would.

- **Q2 (lead):** accepted; with decision 3 the step-2 stop line is 165, and +153 is under it.
- **Q3 (lead):** accepted. The guide's `hblin_h`, `hblin_s` row now ends "they need `port` on the same source";
  ports_test's test 4 names that sentence; its probe is the schema rule back to `z0` alone.
- Corpus facts (grep over tests/conformance/tests/netlist, read-only):
  - 39 decks give `portnum` and 4 give `hblin_`.
  - There are 58 port cards, every one at the top level with n- = 0, z0 a literal, and no pwl.
  - No port deck has an F or H card.

### For the translator (SPRack), continuing E6b-1's list

22. A V card's `portnum n z0 r` becomes `port=n z0=r`. `hblin_h=` and `hblin_s=` stay, but only on a card with
    `portnum`. On any other card the guide's "they need `port` on the same source" makes them an error, while the
    legacy ran the deck and ignored them; so the translator drops them, with a warning that names the card (a
    refusal would reject a deck the legacy ran to the same numbers). SPRack's; recorded only.
23. Two V cards on one `portnum` stay two sources on one `port`, the first in deck order the + leg.
24. A non-integer `portnum` is now refused (`out_of_range`, argument `port`). The legacy truncated it
    (net_cards.zig:152-156: `portnum 1.5` ran as port 1). The translator writes the truncated whole number, with a
    warning that names the card. No corpus deck has one (every `portnum` there is a whole literal). SPRack's;
    recorded only.

## 12. E6b-1 facts relied on (its staged files as committed in 8296557; recheck when E6b-1 lands)

Hashes (first 12 hex digits of sha256), each equal to the base this spec's staged files were built on:

| File (under `handoff/spec/E6b1/`) | Hash |
|---|---|
| step1/src/frontend/elab/template.zig | 7944869ebf2d |
| step1/src/frontend/elab/root.zig | 97cb5a31da02 |
| step1/src/frontend/elab/publish.zig | 66abeeca8da2 |
| step1/src/frontend/elab/testing.zig | 4a9c6b89a2c8 |
| step1/src/frontend/elab/root_test.zig | e86584e9250d |
| step1/src/device/build.zig | 4bb578022d39 |
| step1/src/core/design.zig | 5d0ed21d0138 |
| step1/docs/using/language.md | a282465a52f3 |
| step1/src/frontend/elab_tests.zig | 976bbaa43d2f |
| step2/src/frontend/tests/elab_agree.zig | 0fba2fa11c19 |
| step2/src/tests/lang_deck.zig | fa678d51cea3 |

Files E6b-1 does not change, at f710dc9: expand.zig 69dcbc6df247, sources.zig fdaae1f044ed, publish_test.zig
2c5a4f851868, esp/schema_devices.zig ed99a7bb2abd.

| # | Fact | Where |
|---|---|---|
| 1 | bucket order `vlifhwk...`; `deferred` = `fhwk` | build.zig:72, 78 |
| 2 | the refs assert `batch.refs_per == named` | build.zig:205 |
| 3 | `protoOf` once before the instance loop; `proto_add(proto.ctx, ...)` | build.zig:217, 288 |
| 4 | the pins' rows in pin order; the sensed source's tap after them | build.zig:238, 249 |
| 5 | tags on the pins' own rows | build.zig:286 |
| 6 | `DeviceId` u32 with `.none`; `refs_per: u8 = 0`; `count` asserts `refs.len` | design.zig:15, 79, 93 |
| 7 | `refs.resolve` skips a batch whose primitive names none, so a source batch's refs stay | refs.zig:128 |
| 8 | `r.id` maps every batch instance's name to its id | refs.zig:123 |
| 9 | expand, then `refs.resolve` | root.zig:89, 92 |
| 10 | the V table's `pos` is `pins[0]`; a card per instance; output: the last non-empty name; `n_devices` = count − tails | publish.zig:134, 116, 175, 187 |
| 11 | publish batches in circuit (proto) order | Jobs.zig:259, 265 |
| 12 | build_agree compares batch types, node names and each instance's Model bytes | build_agree.zig:76, 63, 162 |
| 13 | elab_agree compares `core.Deck` part by part, `cards` in order | elab_agree.zig:326 |
| 14 | template's AC plan values at 464; 487 code lines | template.zig:464 |
| 15 | `fakes`' resistor `r tc1 mfactor` | testing.zig:68 |
| 16 | root_test's port case expects "V1" | root_test.zig:217 |
| 17 | lang_deck's `run` | lang_deck.zig:95 |

## 13. Stop rules

Stop, report and wait on any of these:
- a mismatch with this spec: a total, a RED message, a probe that does not fail, a `loc` count;
- a failing test;
- a compile error;
- anything unclear.

Report the file, the line, the command and its output. Never edit a test or an assertion to make it pass, never skip a
test, and never run a heavy root twice for one step.

## 14. Phase 2 record

Base 62b72c6 (E6b-1 landed). Phase 2 stopped once at the disk floor after step 2 (14 GB); resumed when the lead freed it.

- Gates: the 11 base files and Jobs.zig, device/root.zig are byte-identical to the staged bases; expand.zig,
  sources.zig, publish_test.zig, schema_devices.zig unchanged since f710dc9; all 17 facts at the same lines
  (publish.zig:102 the batch loop, Jobs.zig:267 `.n_u` for the `.rank` line).
- Step 1: fmt, style Q_EXIT=0; elab_tests All 83 passed; name list identical; asm elab_bench Q_EXIT=0 (56 s); check
  frontend-Jobs 85 s, tests-espice 42 s, main 4 s, tools-prepdump 40 s, all Q_EXIT=0; loc +12.
- Step 2, two fixes found by the first compile and run, now in the staged files (lead: accepted):
  - expand.zig `port`'s local `node` shadowed the method `Expander.node` (compile error): renamed `behind`.
  - numbers.zig `lists` panicked (index 14, len 0): a port resistor carries its source's statement, so `shapeOf`
    gave it the source's pwl shape over the resistor's empty plan values. Now a batch with no plan values is
    skipped (`if (c.aux.len == 0) continue;`), and the points are sliced `aux_fixed..][0 .. 2 * points]`, not to
    `auxWidth`, which now ends with the port's four values.
  - Production of step 2: +154 (loc: 2909 → 3075 over src/frontend/elab, build.zig, device/root.zig, Jobs.zig,
    design.zig, schema_devices.zig, step 1's +12 included), under the 165 line.
- Step 2 light: fmt, style Q_EXIT=0; elab_tests All 89 passed; core All 162 passed; esp All 99 passed; lang All 263
  passed.
- Light probes, each one run, each RED. Two were re-aimed (lead: accepted): the planned P1 pin swap trips
  publish.zig's `assert(... pins[2 * nth + 1] == pins[0])` first (ABRT in publish_test), so P1 is the resistor's
  `noisy` written 1; the planned P5 (`pins[0]` for the pos) left `pos` unused (compile error), so P5 is
  `if (false)` in its place. P1 (`noisy` 1)
  87 passed, 2 failed (ports_test 1, 2); P2 88/1 (ports_test 2); P3 88/1 (ports_test 3); P4 88/1 (ports_test 4);
  P5 (`if (false)` for the port's pos) 87/2 (both publish_test port tests); P6 (no sort) 88/1 (publish_test card
  order); P7 (`reads` without the port keys) 84/5 (root_test case, ports_test 1, 2, both publish_test port tests).
- Step 2 heavy: check device 43 s, frontend-Jobs 38 s, tests-espice 43 s, main 4 s, tools-prepdump 41 s, all
  Q_EXIT=0; asm elab_bench Q_EXIT=0; utest device 169 s `run test 45 pass (45 total)`; utest frontend-Jobs 68 s
  `run test 133 pass (133 total)`; utest tests-espice 278 s `run test 261 pass, 6 skip (267 total)`.
- Step 3: fmt, style Q_EXIT=0; check frontend-Jobs, tests-espice Q_EXIT=0; utest frontend-Jobs 152 s
  `run test 135 pass (135 total)`; utest tests-espice 284 s `run test 262 pass, 6 skip (268 total)`.
- The port resistor's Model bytes (section 9): the two port pairs pass `expectSameRows` (every scalar field of the
  table in the Model and the Instance, the host `__` fields, `tnom`, the given bits): the legacy literal and the
  binder agree. No STOP.
- Combined heavy probes, one run each:
  - frontend-Jobs (build.zig without the port block's two `rowOf` lines, and Jobs.zig `.rank = 0`): 73 s,
    `run test 133 pass, 2 fail (135 total)`: exactly the two port pairs, both at build_agree.zig:62
    (`current_row`). The rows probe fires first in the port-first pair, so the heavy run does not show the
    `.rank` line alone; the light probe P6 does (cards `d0:r1:1 d4:v1:0 d1:c1:0`).
  - tests-espice (numbers.zig reads z0 one slot early, the port's number 1): 289 s,
    `run test 261 pass, 6 skip, 1 fail (268 total)`: lang_deck's port test, `actual 0.9803921568627451, not within
    relative tolerance 0.000000001 of expected 0.5` (50/51, the hand value of a 1 Ohm z0).
- The worktree is restored: `git status --short` shows only this file and `handoff/spec/E6c/`.
- Review round (2026-12-03, on the staged step 3 files; logs in /home/user/e6c-logs/), each probe one heavy
  `utest frontend-Jobs` run. GREEN: `run test 135 pass (135 total)` (green-frontend-Jobs.log).
  - Rank probe, Jobs.zig `.rank = @intCast(device.stageRank(t)),` → `.rank = 0,` alone: exit 1,
    `run test 134 pass, 1 fail (135 total)`, the port-first pair at elab_agree.zig:367, `cards[0].type`
    `expected @fromBackingInt(82), found @fromBackingInt(65)` (vsource 82, resistor 65) (probe-rank-frontend-Jobs.log).
    This closes the gap of the combined probe above: the `.rank` line is shown RED on its own.
  - protoOf probe, without the port block's `_ = try b.protoOf(rb.device);` in build.zig: exit 1,
    `run test 134 pass, 1 fail (135 total)`, the port-first pair at build_agree.zig:68, `param_starts`
    `expected 0 30 200 207, found 0 170 177 207` (probe-protoOf-frontend-Jobs.log).
- Implementation (2026-12-03, branch `claude/serene-ride-ta7dld`, base 81c4e0f, after the merge e3c6c92 of
  `claude/festive-planck-ix4o6j`; logs in /home/user/e6c-impl-logs/). Every staged file but Jobs.zig was unchanged
  on the live tree since c57bcd2 and was copied (`cmp` equal). Jobs.zig took step2/Jobs.diff on the merged file; it
  differs from the staged copy by exactly the merge's lines (the `.option rcreduce` hook in `buildOne`, the
  `tests/rcreduce.zig` import). The merge moves two baselines: frontend-Jobs +9 (tests/rcreduce.zig) and
  tests-espice +24 (rcreduce 3, periodic_digital 9, stepmachine 6, matex_nl 6); loc +9 (Jobs.zig 350 → 359).
  - Step 1 (8242931): fmt, style 0; elab_tests All 83 passed; name list identical; asm elab_bench 0; check
    frontend-Jobs, tests-espice, main, tools-prepdump all 0; loc expand.zig 348, numbers.zig 145, +12.
  - Step 2 (3872b19), with review fixes 6-8: fmt, style 0; core 162; elab_tests 89; esp 99; P1-P7 each RED as
    above (87/2, 88/1, 88/1, 88/1, 87/2, 88/1, 84/5, the same tests); asm 0; check device, frontend-Jobs,
    tests-espice, main, tools-prepdump all 0; utest device 45/45; frontend-Jobs 142/142 (133 + 9); tests-espice
    285 pass, 6 skip (291; 261 + 24); loc 2930 → 3090, +160 (+154 staged, +6 the fixes).
  - Step 3 (c653dea): fmt, style 0; check frontend-Jobs, tests-espice 0; utest frontend-Jobs 145/145 (142 + 2 + the
    pwl pair); tests-espice 286 pass, 6 skip (292). Probes, one run each: fix 6 (the port block's n- back to
    `batch.pins[k * batch.pins_per + 1]`): 144 pass, 1 fail, the pwl pair at build_agree.zig:62 (`current_row`, rows
    4 and 5 swapped); the combined probe (no port-block `rowOf` lines, `.rank = 0`): 142 pass, 3 fail, the three
    port pairs, each at build_agree.zig:62; tests-espice (z0 one slot early): 285 pass, 6 skip, 1 fail, lang_deck's
    port test, `actual 0.9803921568627451 ... of expected 0.5`.
