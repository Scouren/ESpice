# Spec D: the device catalog (descriptor rows, parameter ordinals, provenance, the one binder)

Author: `study-device` (message this name with any question). Read `RULES.md`
in this directory first. Zig is 0.18.0-dev.349+d924f83bf.

## 0. Header and hard facts

- Section: D (catalog)
- Worktree: `../ESPice-fe-catalog`
- Branch: `dev/fe-catalog`, base commit b788538d (`dev/netlist-language`)
- Files owned: the NEW directory `src/device/catalog/` and the nine files this
  spec puts in it. Nothing else.
- This spec directory:
  `handoff/spec`
  (called `$SPEC` below). `$SPEC/D/step1` to `$SPEC/D/step4` hold every file
  of this spec, byte for byte, as the author compiled and ran it.

Hard facts:

1. You may NEVER run `zig build` in any form: the device module pulls 87
   generated objects. The only commands are the ones in section 1.0.
2. Every file of this spec lives in ONE directory, `src/device/catalog/`. The
   files import only `std`, `core` (`@import("core")`) and each other by bare
   file name (`@import("params.zig")`). No `../` import: the test command
   makes the test file's directory the module root.
3. No push. No edit to `build.zig`. No edit to, and no deletion of, any file
   that exists today. In particular `src/device/catalog.zig` (a FILE that
   sits next to the new DIRECTORY `src/device/catalog/`) stays untouched, and
   so do `src/device/bind.zig`, `src/device/abi.zig`, `src/device/vtable.zig`
   and everything under `src/frontend/`.
4. Every file is COPIED from `$SPEC/D/` with `cp` and never edited: the test
   files, the fake models and the code. You do not retype and you do not
   improve. The copies are the verbatim text of this spec; section 1.5 prints
   their public API so you and the reviewer can read it without opening them.
5. One commit per step, with the exact subject line given.
6. The tests run on FAKE models (`fakes.zig`), shaped like the files VerA
   0.23.0 generates
   (`../ESPice-verify/.zig-cache/o/faecb591bec34f3cdaef1e6ef5a02460/resistor.zig`
   lines 657-779 and `.../o/77c0cb0f14fc635ff0b0108e56582f74/gummel_poon.zig`
   lines 843-908, 1387-1407 and 2652). The real models are hooked up later by
   the build lane (section 2.2), not by you.

### What this is (context, nothing to do)

Today three hand-written binders in `src/device/bind.zig` turn a card's
`key=value` pairs into a model's bytes, each with its own key table, and the
frontend knows each device by a letter and a LEVEL. The catalog replaces that
with data: one `Descriptor` row per device type, built at compile time from
the generated model (reflection) plus one hand-written `Select` row (what
reflection cannot tell: the family name, the polarity key, the pin counts, the
data-file step). A parameter is named once, by its ORDINAL in the descriptor's
parameter table (`ParamId`); the frontend asks `Descriptor.resolve(key)` and
hands the device module ordinals, never strings. ONE binder applies a card to
a model through the device's vtable, records where each value came from
(provenance), and runs the descriptor's `prepare` step (data files) before the
vtable's `derive`.

## 1. Steps

### 1.0 Commands, files, widths

Run every command from the top of the worktree:

```sh
Q=handoff/bin/q
SPEC=handoff/spec
cd ../ESPice-fe-catalog
$Q test file src/device/catalog/test_descriptor.zig   # command T1 (step 1)
$Q test file src/device/catalog/test_params.zig       # command T2 (step 2)
$Q test file src/device/catalog/test_provenance.zig   # command T3 (step 3)
$Q test file src/device/catalog/test_binder.zig       # command T4 (step 4)
$Q fmt <file>...                                      # format check
$Q style <file>...                                    # house style check
```

`Q`, `SPEC` and the `cd` do not survive between your shell calls: repeat the
three lines at the start of every call. The last output line of every `$Q`
command is `Q_EXIT=<code>`. A green test run ends with `All N tests passed.`
and then `Q_EXIT=0`. A clean `$Q fmt` and a clean `$Q style` print only
`Q_EXIT=0`. Each test command takes a few seconds (under one when its result is cached).

What T1 runs (the other three differ only in the file name). The author ran
all four through `$Q` in this worktree, with these relative paths, on
2026-11-15, and removed the files again; you run only the `$Q` form:

```sh
cd ../ESPice-fe-catalog && nix develop .#ci -c zig test --dep core -Mroot=src/device/catalog/test_descriptor.zig -Mcore=src/core/root.zig --cache-dir handoff/quick/cache-ESPice-fe-catalog
```

Files. Create these and nothing else ("code lines" are lines that are
neither blank nor a comment; the limit is 500 per file):

| Step | Path under `src/device/catalog/` | Code lines | Copied from | What |
|---|---|---|---|---|
| 1 | `test_descriptor.zig` | 246 | `$SPEC/D/step1/` | 11 tests |
| 1 | `fakes.zig` | 229 | `$SPEC/D/step1/` | five fake models, their select rows, a fake vtable (test support) |
| 1 | `params.zig` | 191 | `$SPEC/D/step1/` | parameter table by reflection |
| 1 | `descriptor.zig` | 182 | `$SPEC/D/step1/` | `Select`, `Descriptor`, `describe`, `selectError`, `Catalog` |
| 2 | `test_params.zig` | 156 | `$SPEC/D/step2/` | 11 tests |
| 2 | `params.zig` (replaced) | 230 | `$SPEC/D/step2/` | adds `Table.find`, `at`, `byField`, `paramId` |
| 2 | `descriptor.zig` (replaced) | 214 | `$SPEC/D/step2/` | adds `Descriptor.resolve`, `byFamily`, `byPrimitive`, `param` |
| 3 | `test_provenance.zig` | 60 | `$SPEC/D/step3/` | 4 tests |
| 3 | `provenance.zig` | 53 | `$SPEC/D/step3/` | provenance columns |
| 4 | `test_binder.zig` | 377 | `$SPEC/D/step4/` | 15 tests |
| 4 | `binder.zig` | 199 | `$SPEC/D/step4/` | the binder |
| 4 | `params.zig` (replaced) | 297 | `$SPEC/D/step4/` | adds `WriteError`, `write`, `read` |

Types and widths (all already in the copied files; do not change one):

| Item | Width | Range that justifies it |
|---|---|---|
| `params.ParamId` | enum(u16), `none` = 65535 | an ordinal in one descriptor: its fields (the largest generated struct, BSIMSOI's Model, has about 1,600 scalar fields) then its host keys. Same layout as spec A's `core.design.ParamId` |
| `params.Kind`, `Owner`, `descriptor.Polarity`, `provenance.Source`, `binder.Code` | enum(u8) | 11, 2, 3, 5 and 8 members |
| `params.Flags` | packed struct(u8) | one flag |
| `Param.offset` | u32 | a field's byte offset; a delay line's Instance is about 2 MB |
| `Param.given` | u16, `no_given` = 65535 | a bit index below the field count |
| `Param`, `Key` | 40 and 24 bytes on a 64-bit target | asserted at comptime in `params.zig` |
| `Table.model_size`, `instance_size` | u32 | blob sizes below 4 GiB |
| `Descriptor.num_ports`, `pins_shown`, `pins_required`, `Select.pins_hidden`, `Card.pins` | u8 | no model has 256 ports; `pins_all` = 255 means "every shown pin" |
| `Fail.index`, `Provenance.write` | u32, `no_write` = 2^32 - 1 | an index into one card's write list |

Deliberate deviations from `RULES.md`, decided by the author (do not "fix"
them):

- "No pointer stored in a row": `Param.field`, `Key.name` and a
  `Descriptor`'s slices are comptime constants pointing into read-only data,
  in cold tables that exist once per device type. Every run-time row (`Card`'s
  two write columns, `Provenance`'s two columns, `Fail`) holds ordinals only.
- "Two or more assertions per function": three private functions are total
  switches over a type with nothing to assert (`kindOf`, `TypeOf`, `asF64`);
  an input outside their set is `null` or a compile error.

### 1.1 Step 1: descriptor rows and the parameter table, by reflection

a. Files: create `test_descriptor.zig`, `fakes.zig`, `params.zig`,
`descriptor.zig` (table above). API: section 1.5, the members marked step 1.

b. Behaviour (what the copied code does; each rule has an example the tests
pin):

1. **`kindOf(T)`**: the list is `f64 f32 i64 i32 i16 i8 u64 u32 u16 u8 bool`,
   each to the `Kind` of the same name; every other type is null.
   `kindOf(u16)` -> `.u16`; `kindOf(std.StaticBitSet(6))`, `kindOf(u6)`,
   `kindOf([]const u8)`, a struct type -> null.
2. **`isReserved(on, field)`**. On `.model`: true when the name ends `__`,
   ends `__retained`, or is `su_ok`. On `.instance`: true for every name but
   `mfactor`. `(.model, "temperature__")` -> true; `(.model, "a__b")` ->
   false; `(.model, "su")` -> false; `(.instance, "mfactor")` -> false;
   `(.instance, "bound_step")` -> true; `(.instance, "pb__0")` -> true.
3. **`tableOf(Model, Instance).params`**: one row per field whose type has a
   `Kind`, in declaration order, the Model's fields first, then the
   Instance's. `field` is the field's own spelling, `default` its declared
   default as an f64 (a bool is 0 or 1), `offset` its byte offset, `given`
   its index in `Model.given_params` (or `no_given`: an Instance field, a
   name not listed, a Model with no `given_params`), `flags.reserved` is
   rule 2. `fakes.resistor` -> 17 rows: `r` 0, `tnom` 1, `temp` 2, `dtemp` 3,
   `tc1` 4, `tc2` 5, `tce` 6, `noisy` 7, `tc1r` 8, `tc2r` 9, `noise` 10,
   `nom_temp__` 11, `temperature__` 12, `su_ok` 13, `mfactor` 14,
   `bound_step` 15, `discontinuity_order` 16. `given__` (a bit set) and `su`
   (a struct) have no row.
4. **`.keys`**: for each row that is NOT reserved, the field name lowercased;
   and, when VerA escaped the name (rule 5), also the Verilog-A name
   lowercased. Sorted ascending by bytes; each name once. Two fields that
   answer one key are a compile error: `catalog: two fields of <Model type
   name> answer the card key '<key>'`. `fakes.resistor` -> 12 keys: `dtemp
   mfactor noise noisy r tc1 tc1r tc2 tc2r tce temp tnom`.
5. **The Verilog-A name behind an escaped field** (VerA 0.23.0; the same rule
   as `escaped` in `src/device/bind.zig`): a trailing `Z` after a Zig
   keyword or primitive type name is dropped (`typeZ` -> `type`, `pubZ` ->
   `pub`); otherwise each `Z<hex><hex>` is that byte (`abZ5f_cd` -> `ab__cd`,
   `Z5ain` -> `Zin`, `dZ5b0Z5d` -> `d[0]`). A name with neither has one key
   only (`VTH0` -> key `vth0`).
6. **`describe(name, D, row, getter)`** fills a `Descriptor`:

   | Field | Value | `fakes.bjt` with its row |
   |---|---|---|
   | `name`, `primitive`, `family`, `polarity`, `host_keys`, `prepare` | from the arguments | `"bjt"`, `""`, `"gummel_poon"`, `.bjt`, none, null |
   | `polarity_param` | the ordinal `row.polarity_key` names, `.none` when `polarity` is `.none` | 0 (`type` is field `typeZ`) |
   | `unknowns` | the member names of `D.U`, in order, as spelled | `c b e s ci bi flowZ28bZ2cbiZ29` |
   | `num_ports` | `D.num_ports` | 4 |
   | `pins_shown` | `num_ports - row.pins_hidden` | 4 |
   | `pins_required` | `row.pins_required`, or `pins_shown` when it is `pins_all` | 4 |
   | `table` | `tableOf(D.Model, D.Instance)` | 12 rows |
   | `op_vars` | `D.op_vars`, or empty when `D` declares none | `ic ib gm` |
   | `host` | the ordinals of the Model fields `nom_temp__`, `reltol__`, `abstol__`, `vntol__`, `gmin__`, `port_connected__`; `.none` for each the model lacks | 5, 6, 7, 8, 9, `.none` |
   | `vtable` | `getter` | |

   `Descriptor.pins()` is `unknowns[0..pins_shown]`.
7. **`selectError(models, rows)`** returns the message of the FIRST broken
   rule, or null. Every row is checked, in order, before any model:

   | Order | Broken rule | Message |
   |---|---|---|
   | per row, 1 | the row names no declaration of `models` | `select: no model named 'X'` |
   | 2 | an earlier row names the same model | `select: two rows for model 'X'` |
   | 3 | an earlier row has the same non-empty primitive | `select: primitive 'P' selects two models` |
   | 4 | an earlier row has the same non-empty family | `select: family 'F' selects two models` |
   | 5 | `polarity == .none` and `polarity_key != ""`, or the reverse | `select: model 'X' needs a polarity and a polarity_key together` |
   | 6 | `polarity_key` is no card key of the model | `select: model 'X' has no parameter 'K'` |
   | 7 | `pins_hidden > num_ports` | `select: model 'X' hides more pins than it has ports` |
   | 8 | `pins_required` (not `pins_all`) exceeds the shown pins | `select: model 'X' requires more pins than it shows` |
   | 9 | `host_keys` not strictly ascending | `select: model 'X' has host_keys out of order at 'K'` |
   | 10 | `host_keys` non-empty and `prepare` null | `select: model 'X' has host_keys and no prepare step` |
   | then, per model | a declaration of `models` has no row | `select: model 'X' has no row` |

8. **`Catalog(models, rows, getter)`** is a compile error with rule 7's
   message when `selectError` is not null. Otherwise it returns a type with
   `Device` (one tag per declaration of `models`, in declaration order),
   `count`, `descriptors` (indexed by a `Device`'s integer), `get(d)`, and
   `deviceType(d)`: the `core.DeviceType` whose integer is the model's
   position. The fake catalog has 5 models: `resistor bjt hicum odd sparam`.

c. Tests: `test_descriptor.zig`, copied from `$SPEC/D/step1/`. Every oracle is
a table typed by hand from the fake models' source text; none calls the code
under test to make its expected value.

| Test | Oracle |
|---|---|
| kindOf admits the scalar types and nothing else | the list in rule 1 |
| isReserved: VerA's and the host's fields are not card parameters | names VerA 0.23.0 emits, classified by hand (rule 2) |
| the resistor's rows are its scalar fields in declaration order, Model first | rule 3's table, field by field |
| the resistor's card keys are its unreserved fields, sorted, each once | rule 4's list, sorted by hand |
| a field VerA escaped answers both its own spelling and the Verilog-A name | rule 5 applied by hand to `fakes.odd` |
| each row's offset is where the typed struct keeps the field | address arithmetic on a typed value, not `@offsetOf` |
| the catalog holds one descriptor per model, in declaration order | the declarations of `fakes.models` |
| the bjt descriptor: unknowns, pins, op vars, polarity and host fields | rule 6's table |
| the other descriptors: selection names, pin counts, mask, prepare | `fakes.rows` by hand |
| a descriptor's getter returns that model's vtable | the name and sizes `fakes.vtableOf` was given |
| selectError names the first broken rule, and null for rows that fit | rule 7's table |

d. Procedure, commands, RED, GREEN:

```sh
git status --short                    # prints nothing
git rev-parse --abbrev-ref HEAD       # prints dev/fe-catalog
mkdir src/device/catalog
cp $SPEC/D/step1/test_descriptor.zig $SPEC/D/step1/fakes.zig src/device/catalog/
$Q test file src/device/catalog/test_descriptor.zig
```

RED: the output contains both of these lines and ends `Q_EXIT=1`:

```
src/device/catalog/descriptor.zig:1:1: error: unable to load "descriptor.zig": FileNotFound
src/device/catalog/params.zig:1:1: error: unable to load "params.zig": FileNotFound
```

```sh
cp $SPEC/D/step1/params.zig $SPEC/D/step1/descriptor.zig src/device/catalog/
$Q test file src/device/catalog/test_descriptor.zig
```

GREEN: `All 11 tests passed.` then `Q_EXIT=0`.

```sh
$Q fmt src/device/catalog/test_descriptor.zig src/device/catalog/fakes.zig src/device/catalog/params.zig src/device/catalog/descriptor.zig
$Q style src/device/catalog/test_descriptor.zig src/device/catalog/fakes.zig src/device/catalog/params.zig src/device/catalog/descriptor.zig
for f in test_descriptor.zig fakes.zig params.zig descriptor.zig; do cmp $SPEC/D/step1/$f src/device/catalog/$f; done
git status --short                    # prints exactly: ?? src/device/catalog/
git add src/device/catalog/test_descriptor.zig src/device/catalog/fakes.zig src/device/catalog/params.zig src/device/catalog/descriptor.zig
git commit -m "device catalog: descriptor rows and parameter table by reflection"
```

`$Q fmt` and `$Q style` each print only `Q_EXIT=0`; the `cmp` loop prints
nothing. If `$Q fmt` lists a file, do NOT run `$Q fix`: the copy differs from
the payload, so stop (section 3).

e. Commit subject: `device catalog: descriptor rows and parameter table by reflection`

### 1.2 Step 2: a card key to its ordinal; selection by family and primitive

a. Files: create `test_params.zig`; REPLACE `params.zig` and `descriptor.zig`
by the step 2 copies. API: section 1.5, the members marked step 2.

b. Behaviour:

1. **`Table.find(key)`**: binary search of `keys` for the exact bytes of
   `key` (a card key is lowercase). The resistor's `find("tc1")` -> 4,
   `find("mfactor")` -> 14; `find("tc11")`, `find("R")`, `find("")`,
   `find("temperature__")`, `find("bound_step")` -> null.
   `fakes.odd`: `find("ab__cd")` and `find("abz5f_cd")` -> 0;
   `find("vth0")` -> 3; `find("VTH0")` -> null.
2. **`Table.at(id)`**: the row of ordinal `id`. Asserts `id` is a field's
   ordinal.
3. **`Table.byField(on, field)`**: the ordinal of the field with that exact
   spelling in that struct, reserved rows included, or `.none`. The
   resistor's `byField(.model, "temperature__")` -> 12;
   `byField(.model, "mfactor")` -> `.none`.
4. **`paramId(Model, Instance, key)`**: `find` at comptime; a compile error
   `catalog: <Model type name> has no parameter '<key>'` when it is null.
5. **`Descriptor.resolve(key)`**: host key `k` of the descriptor (index in
   `host_keys`) has the ordinal `table.params.len + k`, and a host key wins
   over a parameter of the same name; otherwise `table.find(key)`.
   `fakes.sparam` has 7 rows and host keys `n`, `tstonefile`:
   `resolve("gain")` -> 3, `resolve("n")` -> 7, `resolve("tstonefile")` -> 8,
   `resolve("mname")` -> null.
6. **`Catalog.byFamily(name)`**, **`byPrimitive(name)`**: the model whose
   select row has exactly that non-empty family (or primitive), or null.
   `byFamily("gummel_poon")` -> `.bjt`; `byFamily("npn")`, `byFamily("bjt")`,
   `byFamily("")` -> null; `byPrimitive("sparam")` -> `.sparam`. No letter,
   no LEVEL number and no polarity word selects a model.
7. **`Catalog.param(d, key)`**: rule 4 on model `d`.
   `param(.bjt, "area")` -> 4; `param(.sparam, "den[0]")` -> 1.

c. Tests: `test_params.zig`, copied from `$SPEC/D/step2/`. Ordinals are
counted by hand from the fake models' field order (each test lists them).
Five are regressions of defects the author confirmed on the current binary;
section 1.6 has the evidence.

| Test | Oracle |
|---|---|
| find: each resistor key has the ordinal of its field | rule 3's ordinals |
| find: a key no field answers has no ordinal (an unknown R key is never dropped) | regression X1; by hand |
| find: a field the model writes on the Instance is no card key | regression D1b; by hand |
| find: a reserved field is no card key (a card cannot write temperature__) | regression D1; by hand |
| find: area on a model that declares none has no ordinal | regression F1; by hand |
| find: both spellings of an escaped field name the same ordinal | step 1 rule 5, by hand |
| at and byField are inverses over every row, reserved ones included | a round trip, and three ordinals by hand |
| paramId resolves a key at comptime | ordinals by hand |
| resolve: parameters first by key, then the host keys past the last field | rule 5's example |
| resolve on a hand-built table: a loaded module's misspelled key has no ordinal | regression D2; the two rows written in the test |
| the catalog selects a model by family or primitive name, and by nothing else | `fakes.rows` by hand |

d. Procedure, commands, RED, GREEN:

```sh
cp $SPEC/D/step2/test_params.zig src/device/catalog/
$Q test file src/device/catalog/test_params.zig
```

RED: `Q_EXIT=1`, and the output contains this line (ten more errors of the
same kind follow it: `byField`, `paramId`, `resolve`, `byFamily`):

```
src/device/catalog/test_params.zig:29:37: error: no field or member function named 'find' in 'params.Table'
```

```sh
cp $SPEC/D/step2/params.zig $SPEC/D/step2/descriptor.zig src/device/catalog/
$Q test file src/device/catalog/test_params.zig        # GREEN: All 11 tests passed.
$Q test file src/device/catalog/test_descriptor.zig    # still: All 11 tests passed.
$Q fmt src/device/catalog/test_params.zig src/device/catalog/params.zig src/device/catalog/descriptor.zig
$Q style src/device/catalog/test_params.zig src/device/catalog/params.zig src/device/catalog/descriptor.zig
for f in test_params.zig params.zig descriptor.zig; do cmp $SPEC/D/step2/$f src/device/catalog/$f; done
git status --short
git add src/device/catalog/test_params.zig src/device/catalog/params.zig src/device/catalog/descriptor.zig
git commit -m "device catalog: card key to ordinal, selection by family and primitive"
```

`git status --short` prints exactly ` M src/device/catalog/descriptor.zig`,
` M src/device/catalog/params.zig`, `?? src/device/catalog/test_params.zig`.

e. Commit subject: `device catalog: card key to ordinal, selection by family and primitive`

### 1.3 Step 3: provenance

a. Files: create `test_provenance.zig`, `provenance.zig`. API: section 1.5.

b. Behaviour:

1. A `Provenance` is two caller-owned columns of one length, indexed by
   parameter ordinal: `source` and `write`. It allocates nothing and is
   passed by value.
2. `init(source, write)` and `reset()` set every entry to `default` and
   `no_write`.
3. `record(id, source, write)` overwrites entry `id`: the last record of a
   parameter wins. After `record(2, .model, 0)` then
   `record(2, .instance, 5)`: `sourceOf(2)` -> `.instance`, `writeOf(2)` ->
   5, and every other entry is unchanged.
4. `count(source)` is how many entries hold `source`.
5. Columns of length 0 are legal.

c. Tests: `test_provenance.zig`, copied from `$SPEC/D/step3/`.

| Test | Oracle |
|---|---|
| a fresh provenance holds every parameter at its default | by hand |
| the last record of a parameter wins, and the others keep theirs | a table written by hand |
| reset returns every parameter to its default, for the next instance | by hand |
| a provenance over no parameters is legal | by hand |

d. Procedure, commands, RED, GREEN:

```sh
cp $SPEC/D/step3/test_provenance.zig src/device/catalog/
$Q test file src/device/catalog/test_provenance.zig
```

RED: `Q_EXIT=1`, and the output contains:

```
src/device/catalog/provenance.zig:1:1: error: unable to load "provenance.zig": FileNotFound
```

```sh
cp $SPEC/D/step3/provenance.zig src/device/catalog/
$Q test file src/device/catalog/test_provenance.zig    # GREEN: All 4 tests passed.
$Q fmt src/device/catalog/test_provenance.zig src/device/catalog/provenance.zig
$Q style src/device/catalog/test_provenance.zig src/device/catalog/provenance.zig
for f in test_provenance.zig provenance.zig; do cmp $SPEC/D/step3/$f src/device/catalog/$f; done
git add src/device/catalog/test_provenance.zig src/device/catalog/provenance.zig
git commit -m "device catalog: parameter provenance columns"
```

e. Commit subject: `device catalog: parameter provenance columns`

### 1.4 Step 4: the one binder, with the `prepare` step before `derive`

a. Files: create `test_binder.zig`, `binder.zig`; REPLACE `params.zig` by the
step 4 copy. API: section 1.5, the members marked step 4.

b. Behaviour:

1. **`params.write(blob, p, value)`**: NaN or an infinity ->
   `error.NonFiniteParameter`. A float field narrows; a result that is not
   finite -> `error.ParameterOutOfRange` (`1e300` into an f32). An integer
   field takes `floor(0.5 + value)` (ngspice inpgval.c:31) and refuses what
   does not fit: u16 gets 6.5 -> 7, 6.49 -> 6, -0.4 -> 0, 65535.4 -> 65535,
   and refuses -0.6 and 65535.5; i16 gets -2.5 -> -2, 2.5 -> 3. A bool is
   `value != 0`. On an error the blob is unchanged. **`read`** returns the
   field as an f64 (a bool as 0 or 1).
2. **`binder.resolve(d, keys, out, fail)`**: `out[i] = d.resolve(keys[i])`;
   at the first null it sets `fail = { unknown_parameter, i }` and returns
   `error.Refused`. On `fakes.bjt`: `{ "is", "type", "area", "mfactor" }` ->
   `{ 2, 0, 4, 11 }`; `{ "is", "aera", "bf" }` -> refused at index 1.
3. **`polarityWrite(d, word)`**: for a `.np` descriptor `n` -> +1 and `p` ->
   -1; for a `.bjt` descriptor `npn` -> +1 and `pnp` -> -1; written to
   `d.polarity_param`. Every other word, and a descriptor with no polarity,
   -> null.
4. **A card's writes are two parallel columns**, `param[k] = value[k]`, in
   card order: the shape spec A's `Design` hands over (`Design.param`,
   `Design.value`). The last write of a parameter wins.
5. **`bindModel(d, vt, param, value, model, prov, fail)`**, in order:
   `vt.init_model(model)`; `prov.reset()` when given; then each write
   (rule 7) as source `.model`. `derive` does NOT run.
6. **`bindInstance(d, vt, base, card, scratch, model, instance, prov, fail)`**,
   in this order, and every refusal returns at once:
   1. pin count: `card.pins > d.pins_shown` -> `too_many_pins`;
      `card.pins < d.pins_required` -> `too_few_pins`; index `card.pins`.
   2. `model` = a copy of `base` (the blob `bindModel` made), or
      `vt.init_model` when `base` is null; `vt.init_instance(instance)`.
      `prov` is NOT reset: it keeps what `bindModel` recorded.
   3. the card's writes (rule 7) as source `.instance`. A write whose
      ordinal is a host setting (`params.len <= ordinal < params.len +
      host_keys.len`) is not applied: it is kept, in card order, as the
      `prepare` step's `settings`.
   4. the host fields the model declares, from `card.host`, as source
      `.host`: slot 0 `nom_temp`, 1 `reltol`, 2 `abstol`, 3 `vntol`,
      4 `gmin`; a value that is not finite -> `non_finite` with the slot as
      index. Then slot 5: `port_connected__ &= (1 << card.pins) - 1` (hicum
      with 3 pins -> `0b00111`).
   5. the descriptor's `prepare` step, when it has one, with `settings`,
      `card.files`, `card.pins` and an empty `out` list;
      `error.PrepareRefused` -> `prepare_refused`, index 0. Then each write
      in `out` (rule 7) as source `.prepare`. A descriptor with NO prepare
      step and a card with files -> `unknown_parameter`, index 0.
   6. `vt.derive(model)` when the vtable has one. LAST: after every write.
7. **One write** `id = value` from a list, at index `k`:

   | Case | Result |
   |---|---|
   | `id` is `.none`, or not below `params.len` (and not rule 6.3's host setting) | `unknown_parameter`, index `k` |
   | the row is reserved and the source is `.model` or `.instance` | `reserved_parameter`, index `k` |
   | the row is an Instance field and the card is a model card | `unknown_parameter`, index `k` |
   | `params.write` fails | `non_finite` or `out_of_range`, index `k` |
   | otherwise | the value is written; a Model row with a given bit calls `vt.mark_given(model, bit)`; `prov.record(id, source, k)` |

   The `prepare` step may write a reserved field; a card may not. The writes
   before a refused one stay applied.
8. `bindInstance` frees everything it took from `scratch` on every path.

c. Tests: `test_binder.zig`, copied from `$SPEC/D/step4/`. The oracle of a
bound blob is the typed `Model`/`Instance` struct read back (a different
mechanism than the offsets the binder writes through), the fake models'
`derive` rules applied by hand, and provenance tables written by hand.

| Test | Oracle |
|---|---|
| write lands in the typed field for every kind, and read returns it | the typed struct |
| write rounds an integer half up, and refuses what does not fit or is not finite | rule 1's table, worked by hand |
| resolve turns card keys into ordinals and stops at the first unknown one | rule 2's example |
| resolve refuses the three keys the old binders dropped or bound in silence | regressions X1, D1, F1 |
| polarityWrite: each family's two words, and nothing else | rule 3 |
| bindModel: the defaults, then the card's writes, each marked given | typed struct; provenance by hand |
| bindInstance: the model row's copy, the card, the host fields, then derive | `fakes.resistor.derive` by hand |
| bindInstance with no model row starts from the defaults; a polarity is an ordinary write | typed struct; provenance by hand |
| the pin mask has one bit per connected pin, and a pin count the model does not take is refused | regression D3; bits by hand |
| a card write to a reserved field is refused, on a model card and on an instance card | regressions D1, D1b |
| a write that names no parameter of the card's kind is refused | rule 7 by hand |
| a value that is not finite or does not fit is refused with its write's index | rule 7 by hand |
| prepare runs after the card's writes and before derive, and its writes are recorded | `fakes.sparam.derive` by hand: had `derive` run first, `gain` would be 1, not 4 |
| a prepare refusal, and a file on a model with no prepare step, reach the caller as a Fail | `fakes.prepareSparam`'s three refusals |
| bindInstance frees its scratch when the allocator fails at any point | `std.testing.checkAllAllocationFailures` |

d. Procedure, commands, RED, GREEN:

```sh
cp $SPEC/D/step4/test_binder.zig src/device/catalog/
$Q test file src/device/catalog/test_binder.zig
```

RED: `Q_EXIT=1`, and the output contains:

```
src/device/catalog/binder.zig:1:1: error: unable to load "binder.zig": FileNotFound
```

```sh
cp $SPEC/D/step4/binder.zig $SPEC/D/step4/params.zig src/device/catalog/
$Q test file src/device/catalog/test_binder.zig        # GREEN: All 15 tests passed.
$Q test file src/device/catalog/test_descriptor.zig    # still: All 11 tests passed.
$Q test file src/device/catalog/test_params.zig        # still: All 11 tests passed.
$Q test file src/device/catalog/test_provenance.zig    # still: All 4 tests passed.
$Q fmt src/device/catalog/test_binder.zig src/device/catalog/binder.zig src/device/catalog/params.zig
$Q style src/device/catalog/test_binder.zig src/device/catalog/binder.zig src/device/catalog/params.zig
for f in test_binder.zig binder.zig params.zig; do cmp $SPEC/D/step4/$f src/device/catalog/$f; done
git add src/device/catalog/test_binder.zig src/device/catalog/binder.zig src/device/catalog/params.zig
git commit -m "device catalog: one binder over the vtable, prepare before derive"
git status --short                    # prints nothing
git log --oneline b788538d..HEAD      # prints four commits
```

e. Commit subject: `device catalog: one binder over the vtable, prepare before derive`

### 1.5 The public API, verbatim (state after step 4)
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
<<LOST LINE>>
## 2. Not in this spec

### 2.1 Left out, with the reason

- The real models: `src/device/catalog.zig`, the 88 hand-written `Select`
  rows, the `arp_device_<name>` getters. They need the device module, which
  no leaf test can build.
- Removing or changing `src/device/bind.zig` (its three binders, `Keys(T)`,
  `castField`, `escaped`), `ProtoStore`, `memoKey` / `proto_add_row`
  (issue #254: measure first), `bound_cards`. The swap is integration.
- `device.build(gpa, *const Catalog, *const Design) !Circuit`: waits on spec
  A's `Design` and on the frontend rewrite.
- The legacy letter and LEVEL selection (`src/device/spice.zig`,
  `net_devices.zig`, `reader_instance.zig`, `lang/model.zig`,
  `lang/instance.zig`): frontend sections own those files.
- The real `prepare` steps (S element Touchstone fit, W element RLGC, LTRA
  routing, CPL, POLE) and moving the readers out of `src/frontend/fit/`:
  they wait on the math kernels moving to core (another section).
- Port renames in the `.va` sources so `Descriptor.pins()` matches the
  guide's pin names (diode `c`/`k`, the transmission lines, mesa, SOI and
  FinFET fourth terminals): an owner decision per model.
- Defects D4 (`derivative-stats: model=device` name) and D5 (the GPU ptx
  ignores `sm`): not catalog matters. The unit tests U1 to U3 sent to
  `verify-runner` as `device-U` (copy_state aliasing, a `__` key binding
  `temperature__`, the batch name): no answer yet.

### 2.2 Integration (not for the implementer)

For the build lane (`verify-runner`), after the four commits exist. Each item
names what to do and what proves it.

1. **Contract types (spec A, `A2-contract.md`).** `params.ParamId` becomes
   `pub const ParamId = core.design.ParamId;` (same enum(u16), same `none`).
   `bindModel` takes `Design.param[m.writes.start..][0..m.writes.len]` and
   the same slice of `Design.value`; `Card.param`/`Card.value` are rows
   `first[k] .. first[k + 1]` of the same columns, with no copy.
   `Card.pins` is the count of a batch row's pins that are not `.none`.
2. **What the contract's other two value kinds need.** (a) A `TextWrite`
   (a data file's path) becomes a `descriptor.File`: its `param` is the
   host-key ordinal `Descriptor.resolve` gave the elaborator, `path` is the
   pool text of `text`, and the driver reads `bytes`. `bindModel` takes no
   files, so a model-owned `TextWrite` rides on each instance's `Card`; the
   `prepare` step then runs once per instance, as each S and W card refits
   today. Memoising it per (model row, settings, files) is a measurement,
   not a default. (b) A `ListWrite` has no consumer in this binder. Decide:
   element i goes to ordinal `param + i` (VerA emits an array parameter as
   consecutive fields, `dZ5b0Z5d`, `dZ5b1Z5d`), or the list goes to the
   `prepare` step (a `Prepare.lists` column). (c) A `Fail` maps to
   `diag.Code` so: `unknown_parameter` and `reserved_parameter` -> 5003
   `unknown_parameter`; `too_many_pins`, `too_few_pins` -> 5002
   `port_count`; `non_finite` -> 5005 `not_a_number`; `out_of_range` and
   `prepare_refused` have no code yet. (d) `Design` keeps no source span per
   write, so a bind refusal can name the instance and the parameter
   (`Diag.operand`) and no byte offset.
3. **The vtable.** Add `mark_given: ?*const fn (model: [*]u8, bit: u16) void`
   to `abi.DeviceVtable` (src/device/abi.zig:881-929), filled in
   `src/device/vtable.zig:91-110` as `fakes.vtableOf` fills it, with the ABI
   version bumped. For a runtime-loaded module the vtable must also export
   its parameter rows (field name, offset, kind, given bit, default, owner)
   so the host builds its `Table` as data; until then a loaded module keeps
   today's binder and defect D2.
4. **The real catalog.** In `src/device/catalog.zig`:
   `Catalog(models, &rows, getter)` with `getter(name)` returning the
   `@extern` `arp_device_<name>`, and 88 `Select` rows from the guide
   (docs/using/language.md:384-417: 60 families; 14 primitives). Expect and
   settle: `select:` compile errors for every model without a row
   (`coupled_tlines` is reached by nothing today: owner call), the
   duplicate-key compile error on any model that declares two parameters
   differing only by case, `mesa` (the guide says n/p, the model has no
   polarity parameter), `sparam`/`wline` (no family), the six polarity
   keys (`type`, `TYPE`, `jtype`, `ztype`, `type_nfet`, `ty`).
5. **Compile-time cost.** `tableOf` lowers, unescapes and sorts every key at
   comptime with a 20,000,000 branch quota per table; BSIMSOI has about
   1,600 fields and there are 88 models. Measure `zig build check-device`
   before and after. If it costs more than the 27 s a full device rebuild
   takes today, move the table to generated data (VerA's emit step) and keep
   `params.Table` as the format.
6. **The binder swap.** Route `Library`'s three binders through
   `catalog/binder.zig` one at a time; delete `bind.escaped` (its copy is
   `params.vaSpelling`). Keep `param_starts` (#214), `bound_cards`
   (05efc601) and the psp103 QS/NQS split (2a801436). Measure before
   removing: `memoKey` / `proto_add_row` (#254: `inv_200000`,
   `ladder_1000000`), the sorted key table against the old one (callgrind
   `Problem.init` on `c7552_sky130`, and `.text` of `bind` against #259's
   3.3 MB).
7. **Tests the lane runs.** build.zig: four test roots for
   `src/device/catalog/test_*.zig` with the `core` import, and their
   `check-` steps. Then one TEST REQUEST per root: `device-tests-eval`,
   `device-tests-device_errors`, `device-tests-math_agree`, `device`. Then
   the corpus (`zig build test`, name lists compared against
   `tests/VERDICTS.tsv`) and `tools/determinism.sh`.
8. **The decks of section 1.6** on the integrated binary: D1, D1b, D2, X1
   must each stop with a coded diagnostic naming the key; D3 must give
   -2e-3 A; F1's positional area must be refused or applied (the elaborator
   asks `resolve("area")`; owner call which). The language's multiplier key
   must reach the `mfactor` ordinal in the elaborator; the catalog has no
   alias `m`.
9. **Assembly probe.** Binding is cold. The hot claim to prove is that
   nothing per element reads a `Descriptor`: `Catalog.param(d, key)` and
   `Catalog.get(d)` fold to constants at their call sites (verdict FOLDED or
   IDENTICAL from the codegen residue probe in build.zig, on one site that
   replaces `Sweep.findTarget`'s name scan), and dispatch stays per batch.
10. **Linear scans left on purpose.** `byFamily`, `byPrimitive` and
    `Descriptor.resolve`'s host keys scan at most 88 rows and a handful of
    keys, once per `.model` card; replace them with a comptime map only if
    a profile of `c7552_sky130`'s setup shows them.

## 3. Stop rules

Stop, send ONE message to `study-device` with the exact file, line, command
and output, and wait for the answer, when any of these happens:

1. `git status --short` or the branch name at the start is not what step 1
   says, or `src/device/catalog/` already exists.
2. A RED run passes, or fails without the line this spec gives for it.
3. A GREEN run does not end with the stated `All N tests passed.` and
   `Q_EXIT=0`, or any `$Q test` runs longer than 60 seconds.
4. `$Q fmt` or `$Q style` prints anything but `Q_EXIT=0`, or a `cmp` prints
   anything.
5. `$Q` refuses to run (memory, disk, a lock) twice in a row.
6. Anything in this spec is unclear to you, or two parts of it disagree, or
   you believe a test or a rule is wrong.

Never edit a copied file, never run `$Q fix` on one, never change a test,
never add a file, and never touch a file outside `src/device/catalog/`.

## 4. Final report

To main, as `RULES.md` says (at most 15 lines, no code): one line per step
with the commit hash, the subject and the tests passed (11 of 11, 11 of 11,
4 of 4, 15 of 15, and the three "still" runs of step 4); the code lines per
created file; every question you asked and its answer.

