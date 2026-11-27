# Spec A3: the lane evaluator of `core.expr`

## 0. Header

- Section: A3. Worktree: `../ESPice-fe-lanes`. Branch: `dev/fe-lanes`, created from `dev/fe-core` at `725a9df8` (base of everything: `b788538d`). Zig 0.18.0-dev.349+d924f83bf.
- Spec author, the name you message: `design-canonical-rows`.
- Read `RULES.md` in this directory first. Your only Zig entry is the wrapper, run from the top of the worktree:

      Q=handoff/bin/q
      SPEC=handoff/spec

  Every `$Q` run ends with a line `Q_EXIT=<code>`; 0 is success.
- Files owned: `src/core/expr_lanes.zig`, `src/core/tests/expr_lanes.zig`, `src/core/expr_bench.zig` (all new), and added lines in `src/core/expr.zig` and `src/core/root.zig`. No line of an existing file is changed, moved or removed.
- The three new files are staged, compiled and tested by the spec's author in this worktree with these same commands. You copy them with `cp`; you do not retype them. After each `cp`, `sha256sum <the copy>` must print the hash given here.

| Staged file | Copied to | Code lines (limit 500) | sha256 |
|---|---|---|---|
| `$SPEC/A3/expr_lanes_test.zig` | `src/core/tests/expr_lanes.zig` | 346 | `fce0f1c3485d9898e3e22038034b64875c2f6a4e4977754c0552371440a16f9b` |
| `$SPEC/A3/expr_lanes_mutant.zig` | `src/core/expr_lanes.zig`, for the red run only | 192 | `183404e7a034d0c390fc08c41a69f8db91e3200ae0768c3e8922ef3be809f9ac` |
| `$SPEC/A3/expr_lanes.zig` | `src/core/expr_lanes.zig` | 192 | `93fea03b6f85f8bbe3d8e4a5a80b9f77d2ac282172c8542c54b34341c5371062` |
| `$SPEC/A3/expr_bench.zig` | `src/core/expr_bench.zig` | 105 | `a9c9fcdfdac1fa542700abf4b9bcbbfb92e376fd9974c769714ad3e4b8da290c` |

Before you start: `git -C ../ESPice-fe-lanes log --oneline -1` must print `725a9df8 core.variants: the one builder of Variants rows`, and `git -C ../ESPice-fe-lanes status --short` must print nothing. If either differs, stop and report.

### What this is (context, nothing to do)

`expr.eval` evaluates one tape for one set of leaf values. The elaborator evaluates one template tape for many instances, and the live tapes for many variants: the same tape, many rows. `expr_lanes` evaluates W rows per pass: every stack slot is a `@Vector(W, f64)`, the dispatch on the op happens once per W rows, and no branch depends on a lane's value. Lanes never mix, so the `W == 1` form is the scalar oracle, and the tests hold every lane of the wider forms to the bits `expr.eval` gives.

## 1. Steps

### Step 1: the lane evaluator

**a. Files.** Create `src/core/tests/expr_lanes.zig` and `src/core/expr_lanes.zig` (by `cp`). Modify `src/core/expr.zig` (edits 1 and 2) and `src/core/root.zig` (edits 3, 4, 5); every edit only adds lines.

**b. Procedure, commands, red and green.**

1. `cp $SPEC/A3/expr_lanes_test.zig src/core/tests/expr_lanes.zig` and check its hash.
2. Apply edits 1 and 2 (section 1.3) to `src/core/expr.zig` and edits 3, 4 and 5 to `src/core/root.zig`.
3. `cp $SPEC/A3/expr_lanes_mutant.zig src/core/expr_lanes.zig` and check its hash. This is the evaluator with ONE lane op made wrong on purpose: `max` drops the rule that a NaN operand gives NaN.
4. Run `$Q test core tests.expr_lanes`. RED. The output must contain these lines, and end `Q_EXIT=1`:

   ```text
   8/13 tests.expr_lanes.test.evalLanes(1) is eval, bit for bit...W=1 seed=4097 mode=ieee lane=0: eval nan (7ff8000000000000), lanes 9.594189161669447e11 (426bec3a5ba8de3b); last op add
   FAIL (LaneDiffers)
   9/13 tests.expr_lanes.test.evalLanes(W) is W runs of eval, bit for bit, for W = 2, 4, 8, 16...W=2 seed=8194 mode=ieee lane=0: eval nan (7ff8000000000000), lanes -inf (fff0000000000000); last op mul
   FAIL (LaneDiffers)
   11/13 tests.expr_lanes.test.evalRows: every row count from 0 to 3W, blocks then the scalar tail...FAIL (TestUnexpectedResult)
   10 passed; 0 skipped; 3 failed.
   ```
   That is the proof that the differential tests see one wrong lane op: the scalar evaluator answers NaN, the mutant a number.
5. `cp $SPEC/A3/expr_lanes.zig src/core/expr_lanes.zig` and check its hash.
6. Run `$Q test core tests.expr_lanes`. GREEN: the last two lines must be `All 13 tests passed.` and `Q_EXIT=0`.
7. Run `$Q test core`. The last two lines must be `All 131 tests passed.` and `Q_EXIT=0`.
8. Run `$Q fmt src/core/expr_lanes.zig src/core/tests/expr_lanes.zig src/core/expr.zig src/core/root.zig`. No file name, `Q_EXIT=0`.
9. Run `$Q style` with the same four files. Only `Q_EXIT=0`.
10. `git status --short` must print exactly ` M src/core/expr.zig`, ` M src/core/root.zig`, `?? src/core/expr_lanes.zig`, `?? src/core/tests/expr_lanes.zig`. `git add` those four files and commit.

**e. Commit subject, exactly:** `core.expr_lanes: one tape, W lanes, bit-equal to eval`

#### 1.1 Public surface of `src/core/expr_lanes.zig` (the staged file is the contract; this is for checking your copy)

```zig
pub const default_width = 32;
pub const Columns = struct {
    slots: []const []const f64 = &.{},   // slots[k][row] is `slot` k of row `row`
    live: []const []const f64 = &.{},    // live[k][row] is `live` k of row `row`
    globals: []const f64 = &.{},         // globals[k] is `global` k, the same in every row
    temper: []const f64 = &.{},          // temper[row]; empty: NaN
};
pub fn Lanes(comptime W: comptime_int) type                      // @Vector(W, f64)
pub fn Nominal(comptime W: comptime_int) type                    // leaf: NaN; draw: args[0]
pub fn ColumnEnv(comptime W: comptime_int) type                  // fields columns: Columns, row: usize; leaf, draw
pub fn evalLanes(comptime W: comptime_int, comptime mode: expr.Mode, ops: []const Op, consts: []const f64, env: anytype, stack: []Lanes(W)) Lanes(W)
pub fn evalRows(comptime W: comptime_int, comptime mode: expr.Mode, ops: []const Op, consts: []const f64, columns: Columns, stack: []Lanes(W), out: []f64) void
```

Widths: a lane value is an f64 (the tape's value type); `default_width` 32 is measured (section 2.3); a row index is a `usize` (a column is a slice).

#### 1.2 Behaviour, as numbered rules

1. **A lane is a scalar run.** Lane l of `evalLanes(W, mode, ops, consts, env, stack)` is `expr.eval(mode, ops, consts, env_l, ...)`, where `env_l` answers lane l of `env`'s leaves and draws: the same 64 bits, or any NaN where the scalar result is NaN. With lanes `x = -7, -1, 0.25, 5` and the constant 3: `mod` gives `-1, -1, 0.25, 2`, `idiv` gives `2, 0, 0, 1`, `u2` gives `0, 0, 0.25, 1`.
2. **`W == 1` is the oracle.** `evalLanes(1, ...)` equals `expr.eval` on every tape; the wider forms are checked against `expr.eval` lane by lane.
3. **No branch on a lane's value.** `select` over `c, a, b` is a vector select on `c != 0`: with `c = 1, 0, NaN, -2`, `a = 10`, `b = 20` it gives `10, 20, 10, 10`. A comparison is a vector compare turned into 1 or 0.
4. **`strict` mode masks a lane, not the block.** The op runs for all lanes, then every lane with a NaN operand is set to NaN: the `select` of rule 3 gives `10, 20, NaN, 10`.
5. **Which codes are vector instructions.** 35 codes: `neg not add sub mul div mod idiv lt le gt ge eq ne land lor select sqrt abs floor ceil sgn sqr int min max u uramp u2 eq0 ne0 gt0 lt0 ge0 le0`. IEEE 754 fixes each one's result, so the vector instruction and the scalar one give the same bits.
6. **Which codes run lane by lane.** 20 codes: `pow_real pow_abs pow_sgn exp ln log10 sin cos tan atan tanh sinh cosh asin acos asinh acosh atanh nint ddt`. Each calls `expr.applyScalar` once per lane, because no vector form of these library functions has the scalar one's bits. A tape bound by them gains about 2 times, not W times (section 2.3).
7. **Leaves, draws, the rest.** `num` is the constant in every lane; any other leaf is `env.leaf(op, index)`; a distribution is `env.draw(index, code, args)`; `pwl`, `table` and `ucall` give NaN in every lane. `env.leaf` and `env.draw` are called once per op whatever the lanes hold, so they must depend only on their arguments and the lane.
8. **Malformed input.** A malformed tape, a constant row past `consts`, or a `stack` shorter than `expr.depth(ops)` gives NaN in every lane, as `expr.eval` gives NaN.
9. **`evalRows`.** `out[r]` is the tape's value for row r of `columns`. Blocks of W rows run `evalLanes(W)`; the rows left over run four lanes wide while four remain (when W is above four), then one lane wide. For 11 rows at W = 8: rows 0 to 7 in one block, rows 8 to 10 one at a time. For 14 rows at W = 8: one block of 8, one of 4, then 2 single rows. Nothing past `out.len` is written, and nothing is allocated.
10. **`applyScalar(code, args)`** (added to `expr.zig`): the value of one operator or function over scalar arguments, exactly what `eval` computes for that op: `applyScalar(.pow_real, &.{ -2, 3 })` is -8.

#### 1.3 The edits

**Edit 1, `src/core/expr.zig`: lines added, nothing removed.** The old text occurs exactly once in the file. Replace it with the new text.

Old:

```text
//! - `pub fn eval(comptime mode: Mode, ops: []const Op, consts: []const f64, env: anytype, stack: []f64) f64`
```

New:

```text
//! - `pub fn eval(comptime mode: Mode, ops: []const Op, consts: []const f64, env: anytype, stack: []f64) f64`
//! - `pub fn applyScalar(code: Code, args: []const f64) f64`
```

**Edit 2, `src/core/expr.zig`: lines added, nothing removed.** The old text occurs exactly once in the file. Replace it with the new text.

Old:

```text
// ---- private ----
```

New:

```text
/// The value of the operator or function `code` over `args` in IEEE
/// arithmetic: the kernel `eval` runs for one op, exported for an
/// evaluator that applies a code lane by lane and must give `eval`'s bits.
/// Asserts that `code` is no leaf and no distribution, and that `args`
/// holds the code's operand count. A variadic code gives NaN.
pub fn applyScalar(code: Code, args: []const f64) f64 {
    assert(facts.get(code).shape != .leaf);
    assert(!facts.get(code).draws);
    return apply(code, args);
}

// ---- private ----
```

**Edit 3, `src/core/root.zig`: lines added, nothing removed.** The old text occurs exactly once in the file. Replace it with the new text.

Old:

```text
//! - variants (`variants.zig`): namespace `variants`
```

New:

```text
//! - variants (`variants.zig`): namespace `variants`
//! - lane evaluation (`expr_lanes.zig`): namespace `expr_lanes`
```

**Edit 4, `src/core/root.zig`: lines added, nothing removed.** The old text occurs exactly once in the file. Replace it with the new text.

Old:

```text
pub const variants = @import("variants.zig");
```

New:

```text
pub const variants = @import("variants.zig");
/// The lane form of the `expr` evaluator: one tape, many rows.
pub const expr_lanes = @import("expr_lanes.zig");
```

**Edit 5, `src/core/root.zig`: lines added, nothing removed.** The old text occurs exactly once in the file. Replace it with the new text.

Old:

```text
    _ = variants;
```

New:

```text
    _ = variants;
    _ = expr_lanes;
```

#### 1.4 The tests (`$SPEC/A3/expr_lanes_test.zig`, 9 tests), and their oracles

| Test | Oracle |
|---|---|
| comparisons, logic and select, lane by lane (by hand) | hand derivation, four lanes |
| arithmetic and the step functions, lane by lane (by hand) | hand derivation; the definitions of `mod`, `idiv`, `u`, `uramp`, `u2` |
| strict mode masks a lane, not the block | hand derivation |
| evalLanes(1) is eval, bit for bit | `expr.eval`, 600 seeded random tapes, both modes |
| evalLanes(W) is W runs of eval, bit for bit, for W = 2, 4, 8, 16 | `expr.eval` once per lane, 1,500 seeded random tapes, both modes |
| leaves and draws arrive per lane | `expr.eval` over the scalar twin of the lane environment; lane 0 by hand |
| evalRows: every row count from 0 to 3W, blocks then the scalar tail | `expr.eval` per row; every tail length after 0, 1 and 2 blocks, W = 1, 2, 4, 8, 16 |
| a malformed tape, a constant past the pool and a short stack are NaN in every lane | the contract of `expr.eval` |
| a tape nested 200000 deep runs four lanes wide without recursion | hand derivation: 200,000 ones sum to 200,000 |

The random tapes are well-formed postfix programs of 1 to 48 rows over every code that is no leaf (the test fails if the generator missed one). Operands are, three times in four, one of: both zeros, 1, -1, 0.5, -0.5, 2, -2, 2.5, -2.5, 3, a denormal of each sign, both infinities, NaN, the largest finite numbers of each sign, pi, 1e-9; else a random number of magnitude 1e-20 to 1e20. So negative bases, zero divisors and NaN operands meet every code. Two values are "the same" when their 64 bits are equal, or when both are NaN: `expr.eval` promises a NaN, not which one.

### Step 2: the speed, measured

**a. Files.** Create `src/core/expr_bench.zig` (by `cp`). Nothing else. It is a program with `main`; no file imports it.

**b. Procedure and commands.** No test goes red in this step: the program checks every lane result against the scalar one, bit for bit, and fails with `error.LaneDiffers` if one differs.

1. `cp $SPEC/A3/expr_bench.zig src/core/expr_bench.zig` and check its hash.
2. Run `cat /proc/loadavg` and keep the line.
3. Run `$Q bench src/core/expr_bench.zig`. It takes under a minute. It must print `rows=1000000 runs=9`, then 16 lines (for each of `arith` and `library`: `eval per row`, then `evalRows W=1`, `2`, `4`, `8`, `16`, `32`, `64`), and end `Q_EXIT=0`. Keep the 16 lines. Do not judge the numbers.
4. Run `$Q asm src/core/expr_bench.zig`. It must end `Q_EXIT=0` and print the path of a `.s` file. Run `grep -c 'vmulpd.*ymm' <that path>` and keep the count; it must be above 0.
5. Run `$Q fmt src/core/expr_bench.zig` and `$Q style src/core/expr_bench.zig`. Both only `Q_EXIT=0`.
6. `git status --short` must print exactly `?? src/core/expr_bench.zig`. `git add` it and commit.
7. In your final report give the `loadavg` line, the 16 bench lines and the `vmulpd` count.

**e. Commit subject, exactly:** `core.expr_bench: the lane evaluator against eval, measured`

## 2. SIMD first: the proofs (the author's runs, for the record)

### 2.1 By test

Step 1's red run: with one lane op wrong (`max` without its NaN rule) three of the nine tests fail, the first at `W=1 seed=4097`. With the real file all pass, 13 of 13 under the filter, 131 of 131 for the whole of `src/core`.

### 2.2 In the assembly

`$Q asm src/core/expr_bench.zig`, function `expr_lanes.evalRows__func_38` (the arithmetic tape eight lanes wide, reached from `expr_bench.expr_bench_rows8`): eight lanes are two 256-bit registers, so each op is a pair of instructions.

```text
vmulpd	ymm0, ymm0, ymm0        ; sqr
vmulpd	ymm1, ymm1, ymm1
vdivpd	ymm0, ymm0, ymm3        ; div
vdivpd	ymm1, ymm1, ymm2
vaddpd	ymm0, ymm0, ymm3        ; add
vaddpd	ymm1, ymm1, ymm2
vdivpd	ymm4, ymm1, ymm2        ; mod: x - y*trunc(x/y)
vdivpd	ymm5, ymm0, ymm3
vmulpd	ymm2, ymm2, ymm4
vmulpd	ymm3, ymm3, ymm5
vsubpd	ymm0, ymm0, ymm3
vsubpd	ymm1, ymm1, ymm2
```

In that function: `vaddpd` 2, `vsubpd` 2, `vmulpd` 6, `vdivpd` 6, `vroundpd` 8, `vsqrtpd` 2, `vblendvpd` 11 lines on `ymm` registers; 2 calls, both to the lane-by-lane path.

### 2.3 In the numbers

`$Q bench src/core/expr_bench.zig`: 1,000,000 rows, best and median of 9 runs, ReleaseFast, i9-14900HX (AVX2, no AVX-512), load average 15.6 at the start (32 threads, other agents building). Two runs agreed within 5%.

The arithmetic tape is `r0 * (1 + tc1*dt + tc2*dt*dt) * l / w` with `dt = temper - tnom`: 20 rows, 10 leaves and 10 operators.

| Form | Best, ns/row | Median | Against `eval` |
|---|---|---|---|
| `expr.eval` once per row | 89.52 | 93.79 | 1 |
| `evalRows`, W = 1 | 72.78 | 76.08 | 1.23 |
| W = 2 | 39.54 | 40.12 | 2.26 |
| W = 4 | 19.92 | 19.96 | 4.49 |
| W = 8 | 11.13 | 11.41 | 8.04 |
| W = 16 | 5.83 | 5.94 | 15.34 |
| W = 32 | 3.97 | 4.09 | 22.58 |
| W = 64 | 5.75 | 6.03 | 15.56 |

The library tape is `r0 * (exp(tc1 / (l * ln(temper + 273.15))) - 1) + w ** 1.5`: 17 rows, three of them library calls.

| Form | Best, ns/row | Median | Against `eval` |
|---|---|---|---|
| `expr.eval` once per row | 102.53 | 128.67 | 1 |
| W = 4 | 63.00 | 125.75 | 1.63 |
| W = 8 | 54.52 | 55.53 | 1.88 |
| W = 16 | 45.91 | 47.05 | 2.23 |
| W = 32 | 45.38 | 45.81 | 2.26 |
| W = 64 | 44.98 | 46.37 | 2.28 |

Findings. The gain passes W because the dispatch on the op is paid once per W rows instead of once per row. W = 32 is the fastest width on the arithmetic tape and no slower than any other on the library tape, so `default_width` is 32. A tape bound by library calls gains 2.3 times at most: `exp`, `ln` and the powers run lane by lane to keep `eval`'s bits. Fewer than 4 rows run at scalar speed.

## 3. Not in this spec

- A vector `exp`, `ln`, `sin` or power: no form with the scalar function's bits exists; one that differs in the last place would break "the same bits as `eval`", which is the contract. Owner's call, with a tolerance, later.
- A lane environment that draws (Monte Carlo sites) or reads results: the analysis and the output write theirs against `evalLanes`.
- The users of `evalRows` (the elaborator's instance parameters, the live tapes): the elaborator spec.
- `expr.eval` itself is not changed: it stays the oracle.

Integration, not for the implementer: the build lane runs `$Q check` on `core`, `output`, `output-measure`, `solver`, `analysis`, `device` and `frontend-Jobs` after the branch is done. `src/core/expr_bench.zig` is reached by no root, so `build.zig` needs no change; `$Q bench` and `$Q asm` are how it runs.

## 4. Stop rules

Stop, send one message to `design-canonical-rows` with the file, the line, the command and the output, and wait, when:

1. a `$Q` run prints something other than this spec says (another failing test, another count, a file name from `$Q fmt`, a line from `$Q style`), apart from the numbers of step 2;
2. a hash differs after a `cp`;
3. an "old text" does not occur exactly once in its file;
4. anything here is unclear to you, or two parts disagree;
5. you believe a test is wrong.

Never improvise. Never edit a staged file or a test. Never change a signature, a field or a doc comment.

