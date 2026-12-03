# Review of spec E6b-2 (behavioural tapes), phase 1

Independent, read-only. Base: `e6b2-spec` at 55f8735, E6c's staged files (`$SPEC/E6c/step1..3`) laid over it. I ran no
Zig. Every value below is re-derived from the source: `models/bsource.va` (the interpreter and its header),
`src/core/expr.zig` (codes, facts, `apply`), `src/frontend/Circuit/bsrc_tape.zig`, `net_tape.zig`,
`net_branches.zig`, `net_card.zig`, `net_passive.zig`, `src/device/select.zig`, `src/device/catalog/descriptor.zig`,
E6c's staged `build.zig`, `Jobs.zig`, `expand.zig`, `template.zig`, `testing.zig` and `language.md`, the current
`src/frontend/tests/build_agree.zig`, and the VerA-generated `bsource*.zig`, `ccvs.zig`, `vsource.zig`, `inductor.zig`,
`vcvs*.zig` in `/home/user/ESpice-tc/.zig-cache` (another worktree's build; same models).

Line numbers `spec:N` are lines of `handoff/spec/E6b2-tapes.md`.

## Verdict

**Not ready for phase 2.** Two findings are wrong numbers with no crash (1, 2), one is a compile error in the
prescribed step (3), one is a mutation probe that cannot go red (4), and one is a crash on valid input (5). Fixes
1-10 are required before phase 2; 11-24 are smaller and can be fixed in the same pass. Everything not listed
re-derives as the spec states (section "Confirmed" at the end).

## Findings

### Required

1. **`limit` is a distribution, not a clamp** (spec:120, spec:397 decision 7). `core.expr` `limit` is
   `.{ .shape = .binary, .draws = true }` (src/core/expr.zig:139-140, 305) and the guide's Statistics table says
   `limit(nom, abs)` is "one of the two ends" (language.md, Statistics). There is no ternary `limit(x, lo, hi)` in the
   language; `fromName("limit")` gives the distribution. The row `limit x, lo, hi → x, lo, max, hi, min` and
   decision 7 are wrong and must go. A pure `limit(...)` is a hole (nominal, as legacy's `foldConstants`); see 5 for
   one that reads the circuit. The recursive, out-of-order walk (spec:100-101) exists only for this row; without it
   the lowering is one forward pass with look-back, as legacy `compile` is (see 12).

2. **A constant exponent outside 0..255 lowers to |x|^e, which is the wrong sign for an odd negative integer**
   (spec:111-112, T2 spec:255). `pow_real` is `std.math.pow(x, e)` (expr.zig:578); bsource.va op 10 is
   `pow(|a|, consts[..])` (bsource.va:178). For x = −2, e = −3: real power −0.125, powc +0.125. Same for an odd
   e > 255. Fix: an integer constant e: 0..255 → `powi e` (as written); otherwise even → `powc` (|x|^e = x^e), odd →
   `num e`, `pwr` (43: sign(x)·|x|^e = x^e for odd integer e). A fractional constant e on a negative base is "not
   defined in a behavioural source" by the guide ("Expressions"), so `powc` may stay there; record it. Add a T2 case
   `v10**-3` → `[1, 0, 43]`, consts `[-3]`; probe: route it to powc.

3. **`letter = 'b'` on `bsource_i`, `_d`, `_di` does not compile** (spec:330). descriptor.zig:303 refuses two rows
   with one letter at comptime: "select: letter 'b' selects two models". The need is real: those three rows have no
   letter, so E6c's `bucket()` (staged build.zig:439-449) puts them past every bucket, after `r`, `e`, `g`, …, where
   legacy numbers them in bucket `b` (a deck's E TABLE and every B card are committed as `'b'`,
   reader_behavioural.zig:166). Fix: leave select.zig's letters alone and add the three to build.zig's
   `filter_letters` table (rename it for what it is: the bucket letter of a model whose select row has none), so
   `bucket()` and `stageRank()` both see `'b'`. select.zig then changes in `pins_hidden` only.

4. **The build_agree probe "the `op_a` write before `op_code` (bytes differ in A)" cannot go red** (spec:283-284,
   and the claim at spec:150-151). `expectSameCircuit` (build_agree.zig:52-104) compares each field's final bits and
   `expectSameRows` each scalar's final bytes; writes to distinct fields commute, so their order is invisible. Order
   matters only for a field written twice, which no tape write is. Replace the probe with one that changes a value:
   `consts` written from index 1, or `op_b` not written (A's `vd` in B4 then differs). Drop "in that order" from 2.3
   or say it is the legacy order for readability, not a byte constraint. (The `given__` concern is moot: bsource's
   `given_params` holds `temp` alone, generated bsource.zig:1001-1024.)

5. **A distribution, or a capacity, on user input reaches an assertion** (spec:124, spec:190).
   - A distribution whose argument reads the circuit (`agauss(v(a), 0.1, 3)`, `limit(v(a), 1)`) is no hole (it
     reads the circuit), so it reaches `lower`, where 2.1 asserts distributions absent: a panic in ReleaseSafe, UB
     in ReleaseFast. Refuse it in `tapes.compile` (`not_expressible`), and give `lower` a `NotExpressible` return
     for it too (2a's build can be handed any Design).
   - `Prog` ≤ `cap.prog_ops = 1024` "asserted": a long table over a large `x` duplicates `x` per split
     (`emitTable`), e.g. 200 points over a 100-row x ≈ 25 leaves × 100 rows > 1024. That is input, not a bug:
     return `NotExpressible` (build: Refusal `not_expressible`) when the program passes the cap.
   - Add `checkAllAllocationFailures` over `lower` and `cut`/`replace` in `bsource_tape_test.zig` (TESTING.md
     "Swallowed out-of-memory"); only the device build has an OOM test now.

6. **No differential oracle for the lowering.** T1-T10 are hand examples; findings 1 and 2 are exactly the class
   they miss (TESTING.md: "Expression folding wrong → reference evaluator, differential fuzz"). Add one test in
   `bsource_tape_test.zig`: a ~60-line scalar interpreter of the opcode table written from bsource.va's header and
   lines 117-262 (independent of `lower`), and for every lowerable code, random operands including negative,
   zero and integer-valued ones, `interp(tapeOf(lower(ops))) == core.expr.eval(.ieee, ops)` (bitwise; except div by
   0 and ln(0), where bsource.va follows ngspice: exclude those operands). Plus the metamorphic check for `cut`: the
   program's value equals the main's value with each piece's key set to the piece's value. Probe: findings 1 and 2
   unfixed (`limit` as clamp, powc for −3) go red here.

7. **Pair A's stated batch order is wrong** (spec:278-279, decision 11 spec:401, fakes rows spec:289). The design's
   batches come in catalog row order (expand.zig staged:515-518, `elaborate(..., &B.descriptors)`), and select.zig
   lists models alphabetically: `bsource` 13, `bsource_d` 14, `bsource_di` 15, `bsource_i` 16. So the batch order
   is `bsource, bsource_d, bsource_di, bsource_i`, not `bsource, bsource_i, bsource_d, bsource_di`. Pair A's deck
   as written (B1 plain, B2 `_d`, B3 `_di`, B4 `_i`) happens to be in the real order; keep that order and fix the
   sentence and decision 11. Order the fake rows 15..18 the same way so tapes_test mirrors the catalog; the
   `4 + 2·ddt + current` index into `filter_models` (names, resolved by name) is right as written.

8. **`i(H1)` would read the sensed current if `Links.inner` stayed "first internal unknown", and no probe covers
   it** (spec:87-88, spec:283). Generated `ccvs.zig` U: `p, n, cp, cn, flowZ28cpZ2ccnZ29, flowZ28pZ2cnZ29`: the first
   internal unknown is the **sense** branch. In `controlled`, i(sense) = 1 mA but H1's output current is
   −0.5 mA (v(h) = 0.5 V over RH 1 kΩ), so the wrong row is a wrong number with no crash. The spec's by-name rule
   is right; add a probe to pair C's combined run: `inner` = `nodes[d.num_ports]` (the E6c line) → the B's control
   pin row differs from legacy's.

9. **The pow rule refuses `2**v(a)`** (spec:113). A non-constant exponent is refused unless x's last row is
   `abs`, `sqrt` or `exp`. A `num` row ≥ 0 is just as provably non-negative (holes are filled before build lowers),
   and `k**(v(a)/vt)` is the common exponential. Add "or a `num` ≥ 0" to the rule and to decision 4; T2 case
   `2**v10` → `[0, 1, 11]`, consts `[2]`.

10. **The public surface is not verbatim** (spec:206-237). `Behave` and `Form` (used by `compile`, `emit`, `fill`)
    are named but never defined; `behavioural`'s parameters are `...`. Give `Behave`'s fields (skeleton span, hole
    count, control count, device row, first hole key) with widths, and `Form`.

### Smaller

11. **T7's oracle stops short** (spec:260). Derived: lowered program `[1, 0, 12, 1, 37, 1, 37, 20]` (x, `num 7.5`,
    `lt`, x, left table, x, right table, `sel`), consts 1 + 19 + 19 = 39. `cut` candidates: `[0,3)` size 4,
    `[3,5)` size 2 + 19 = 21, `[5,7)` 21; tie to the earliest: **`[3, 5)`**, the left table. Main after `replace`
    with key 100: `[1, 0, 12, 1, 1, 37, 20]`, consts `[7.5, 0.1, 7,7 … 15,15]` = 20, probes `[10, 100]`. Write these
    out; "one piece" alone passes with the wrong half cut.

12. **Unbounded recursion and loops** (spec:100-101, spec:132-136). With finding 1 fixed nothing needs a recursive
    walk (pow drops a trailing `num`, `u`/`uramp`/`u2`/`eq0`… append after x, `table`/`pwl` read trailing
    constants and copy x's slice, legacy `table()` bsrc_tape.zig:410-435). If recursion stays, state its depth
    bound (the guide's 256 nesting levels hold before `.func` inlining, not after). "While the main program does not
    fit" needs the bound legacy has: `for (0..p.ins.len + 1)`, each cut shortens by ≥ 1 (net_tape.zig:65-72).

13. **A non-constant table point gets the wrong code** (spec:126). A point reading `temper` (allowed in an `Expr`,
    not a hole) is reported `NotAscending` → `out_of_range` ("a value the parameter's type cannot hold"). Split it:
    non-constant → `NotExpressible` → `not_expressible`; descending or equal x → `NotAscending` → `out_of_range`.

14. **Key ordinals must resolve on the chosen variant** (spec:165-166, spec:342-343). `tc1=`, `m=` resolve through
    `c.key(devices, dev, …)` (template.zig staged:413-421) against the device row. `tapes.compile` must pick the row
    (4 + 2·ddt + current) before the settings are compiled, as E6b-1 does for filters (E6b1 section 12), or `tc1=`
    on an `i=` + `ddt` source is resolved on `bsource`'s table. Say so in 2.4 and add an E4 case with `tc1=1m` on
    `i=ddt(v(i))` checking the write's ordinal on `bsource_di`.

15. **The guide owes more than `u(0)`** (spec:31, 174, 408). The guide lists `m=` among a bsource's parameters
    (language.md "Behavioural sources") while decision 5 refuses it on `v=`; `hertz` is listed among the reads
    while decision 3 refuses it. Step 4's docs edit must carry all three (u(0) = 0.5, `hertz` refused, `m=` only on
    `i=`), each with its `CHANGELOGS.md`/diagnostics rows per handoff README section 4.

16. **Section 3 widths** (spec:189-191, 203-204, 216). `core.expr.Op` is 12 B (comptime-asserted, expr.zig:386),
    not 9. Section 3 prefers SoA at 9 B while section 4's "verbatim" surface is `std.ArrayList(Ins)` (AoS, 12 B):
    pick AoS, `comptime assert(@sizeOf(Ins) == 12)`, and drop the [measure]. `Tape.a`/`.b` hold port, const index,
    exponent (≤ 255) and point count (≤ 15) after `tapeOf`: `[64]u8` each as legacy, not `u32` (AGENTS: narrowest
    width); the keys live in `probes`.

17. **No check ties `cap` to the model.** Legacy `Tape.store` comptime-asserts the slot counts against the Model
    (bsrc_tape.zig:51). The new path writes through the binder, so a VA array change would truncate silently. Add
    an assertion (build.zig or a device test) that the bsource descriptor's `op_code`, `op_a`, `op_b` list lengths
    are `cap.ops` and `consts` is `cap.consts`; and name the mechanism: `n_ops` a number write, the four arrays as
    `binder.Card.lists` (binder.zig:98, "the leading elements of an array parameter"), made in build's scratch.

18. **Mutation probe missing for E3** (spec:295, "—"). Probe: drop the one-point rule → the expansion emits
    `table` with b = 4 (asserted by `argsOk`) or a table row, red either way.

19. **T1 leaves out the ternary and `ddt`** (spec:254). `select` needs `[v10, v11, v12, select]` → `op_code[3] = 20`;
    `ddt` belongs to T8. List them. Write expectations as integer literals from bsource.va:16-25, never
    `@intFromEnum(Code.x)` (the code under test).

20. **Header totals disagree with the table** (spec:11, 16 vs 363-368): "≈ 625", "≈ 240" against ≈ 635, ≈ 250.
    Section 12's "bsource.va lines 10-66" does not hold the ports (70-80) or d0..d3 (83).

21. **Dotted names and `v()`** (spec:182, lead decision 5). `netOf` (template.zig staged:395-406) makes a new local
    for any unknown name. A top-level `v(x1.out)` then creates a second node named `x1.out` beside X1's internal
    `x1.out` (expansion names it path + name). It is not silent (a control-only row is singular), but legacy (ngspice
    flattening) reads the instance's net. Either refuse a dotted name no scope holds (`unknown_node`) or record it
    as a known gap with a test; do not leave it to the decision's general rule.

22. **Extra pins overflow** (spec:163-164). `Inst.n_pins` is `u16` (template.zig staged:113); adding one pin per
    distinct control has no stated bound. Refuse past `maxInt(u16) − 2` (adversarial sizes, TESTING.md).

23. **Live values in holes** (spec:161). `numbers.eval` asserts `!live` (spec:435). No `live` row exists before
    E11, but a swept parameter in a bsource hole will reach that assert then: record the hand-off in section 10.

24. **Jobs changes in 2a are unexercised in 2a** (spec:335). `probed` + bsource/bsource_d, the `ids` from `places`
    and the skip of piece-only batches run only through `prepareLanguage`, which nothing in 2a calls with a tape.
    Move them to step 4, or name the 2a test that runs them.

## Re-derived and confirmed

- **Opcode map** (2.1, section 4 `Code`): all 39 names map to bsource.va:16-25's numbers (neg 3 … div 8, lt 12,
  le 14, gt 13, ge 15, eq 16, ne 17, land 18, lor 19, select 20, sqrt 21, exp 25, ln 26, log10 27, abs 22, floor 33,
  ceil 34, sin 28, cos 29, tan 30, atan 31, tanh 32, sinh 44, cosh 42, asin 45, acos 46, asinh 47, acosh 48,
  atanh 49, sgn 41, nint 39, min 23, max 24, ddt 40); the enum's implicit numbering equals legacy's `Code`
  (bsrc_tape.zig:106-157). `eq0…le0` → 16 17 13 12 15 14 with operand order (x, 0): gt is `b < a`, ge `b <= a`
  (bsource.va:147-150), so `gt0` = 0 < x and `ge0` = 0 ≤ x. Select's stack order (c, a, b) matches
  expr.zig:589 and bsource.va:136-138.
- **T2** (other cases): `v10**3` `[1, 9]` a `[0, 3]`, consts none; `v10**2.5` `[1, 10]` a `[0, 0]` `[2.5]`;
  `abs(v10)**v11` `[1, 22, 1, 11]` a `[0, 0, 1, 0]`; `v10**v11` NotExpressible; `sqr` `[1, 9]` a `[0, 2]`;
  `pwr(v10, 3)` `[1, 0, 43]` `[3]`. Probe (legacy abs before powi) is red.
- **T3**: `u` `[1, 41, 0, 5, 0, 7]` `[1, 0.5]` gives 0, 0.5, 1 at −2, 0, 3 (sgn bsource.va:187) = expr.zig:615;
  `uramp` `[1, 0, 24]`; `u2` `[1, 0, 24, 0, 23]` `[0, 1]` = expr.zig:617; `gt0` `[1, 0, 13]`.
- **T4, T5**: block = width, pairs; `op_b` = (len − 1)/2 (bsrc_tape.zig:348); `table` argc 8 even ≥ 6, `pwl` argc 5
  odd ≥ 5 (expr.zig:430-431); strict ascent (bsrc_tape.zig:422).
- **T6**: rows `[0, 15)` (8 `v`, 7 `add`, 8 probes, size 15) is the largest proper non-leaf subtree that fits
  (legacy `cut` needs k > 0 and i + 1 < len: say so in 2.2); main `[v 100, v 18, add]`.
- **T7** split: k = 7, mid 7.5, halves 0..8 and 7..15, b = 9 each, consts 39 (bsrc_tape.zig:451-462). **T8**
  `[1, 40, 1, 40, 5]` a `[0, 0, 1, 1, 0]`. **T9**, **T10** as written. Every T probe goes red.
- **places** `[1, 2]`, probe `[0, 2]`; pair C's late B1 after H1 (legacy defers a B reading i() behind F/H/W/K,
  net_card.zig:187, net_branches.zig:110-131; its output pins numbered at bucket b by `topoMark`, its v() rows at
  the deferred add). The no-second-pass probe is red (H1 is deferred `h`, its row absent at bucket b).
- **Branch rows**: every target kind has `flowZ28pZ2cnZ29` (vsource, inductor, vcvs, ccvs, vcvs_laplace,
  vcvs_delay, bsource, bsource_d); the first internal unknown differs from it for ccvs (sense first) and bsource_d
  (d0..d3 first). Legacy's probe list (net_card.zig:201, 230; net_filters.zig:73, 117, 158; net_passive.zig:214)
  adds vcvs_pole, vbic `xf2`, txl and CPL; the language makes no vcvs_pole (pole runs on vcvs_laplace) and the
  others are out of this scope, so `wrong_kind` there is a recorded difference, not a wrong number.
- **E1-E7**: E1 consts 3, 2 and `v.a` = b, d; E2 `[v, num 0.1, num 0, num 0, num 1, num 2, table b=6]`; E3 `[num 5]`
  (legacy's one pair is its y, reader_behavioural.zig:107-122); E4 rows; E5 codes exist (diag.zig: 4003, 3008,
  5004; `unknown_parameter`); E6 `[v, num 1, mul, temper, num 2, mul, add]` (`agauss` draws but its site is `any`,
  so pure; nominal = args[0], expr.zig:358-363; `temper` excluded; `2` lone); E7 own scope. Decks in E1 and E7 are
  one-line shorthand; the language needs the block's statements on lines of their own.
- **lang_deck `controlled`**: v(in) 2; v(e) 3·2 = 6; G1 (0 g in 0) drives 1 mS·2 V = 2 mA from 0 into g, v(g) =
  2 V; v(sense) = 2 − 0 = 2, i(Vsense) = 2/2k = 1 mA into its + terminal; F1 0 f gain 2: 2 mA into f, v(f) = 2;
  H1 500 Ω·1 mA = 0.5; B1 2·2/4 = 1 (bsource.va's div adds 1e-32 to 4: still 4.0 in f64). Probe `div`→`mul` gives
  16. The only nonlinear unknown is v(b) with v(in) fixed by V1, so the second Newton iterate is exact: 1e-9 holds.
- **Legacy unchanged**: no legacy file reads select.zig's `letter`/`pins_hidden` or `device.build`; the legacy
  `bsrc_tape.zig` and `net_tape.zig` are untouched; Jobs changes are inside `prepareLanguage` and `probed` (language
  only). `pins_shown` readers once bsource hides 8: build.zig:224 (the assert the spec changes), binder.zig:201
  (`card.pins` = 2), template.zig:355, expand.zig:593 (`pins_per` = 2), build_agree.zig:143, device/tests/build.zig:44,
  descriptor `pins()` (tests only). None assumes 0 hidden for `b`.
- **Agreement pairs compare like with like**: E TABLE is committed as a `'b'` card with `TABLE((x),0.1,pairs)`
  (37, width 0.1) as the Design's `table`; both paths number control rows in postfix order at add time; legacy
  tags only a B's pins (`tagSubcircuitNodes`), as build tags `pins[0..shown]`; pieces get card "" and no tag in
  both (say "no tag" in 2.3).
- **Line counts** (E6c staged, `handoff/bin/loc`): template 491, expand 393, numbers 189, publish 220, refs 122,
  filters 75, root 111, sources 164, globals 191, build.zig 301, all as stated; template 497/500 leaves 3 lines,
  with the stated fallback.
