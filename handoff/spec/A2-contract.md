# Spec A2: the contract types and the `Variants` builder

Do this file after `A-core-v2.md`. It replaces steps 2 and 3 of `A-core.md`.

## 0. Header

- Section: A (`core.expr` and the contract types), part 2 of 2.
- Worktree: `../ESPice-fe-core`. Branch: `dev/fe-core`. Base: `b788538d` (dev/netlist-language). Zig 0.18.0-dev.349+d924f83bf.
- Spec author, the name you message: `design-canonical-rows`.
- Read `RULES.md` in this directory first. You never type `zig` or `nix`; your only Zig entry is the wrapper, run from the top of the worktree:

      Q=handoff/bin/q

  Every `$Q` run ends with a line `Q_EXIT=<code>`; 0 is success.
- Every file text below was compiled and run by the spec's author on a copy of `src/core`, with the same compiler line `$Q test core` runs. Copy each fenced block byte for byte. The fence lines are not part of the file. Every file ends with exactly one newline after its last line.
- No push. No edit to `build.zig`. No file created or edited outside the list of each step. `src/core/intern.zig`, `src/core/deck.zig` and `src/core/ids.zig` are never edited. `src/core/root.zig` only gains lines: no line of it is changed, moved or removed.
- Files owned by this part: `src/core/design.zig`, `src/core/plan.zig`, `src/core/report.zig`, `src/core/diag.zig`, `src/core/variants.zig`, `src/core/tests/contract.zig`, `src/core/tests/variants.zig`, and added lines in `src/core/root.zig`.

Before you start: `git -C ../ESPice-fe-core log --oneline -1` must print the commit of step 1b, `core.expr: param, op, step functions, Tape and Span`, and `git -C ../ESPice-fe-core status --short` must print nothing. If either differs, stop and report.

## 1. Steps

### Step 2: `Design`, `Plan`, `Report`, `Diag`

Types only, plus the few accessors that need no other module.

**a. Files.** Create: `src/core/tests/contract.zig` (145 code lines), `src/core/design.zig` (84), `src/core/plan.zig` (75), `src/core/report.zig` (17), `src/core/diag.zig` (170); limit 500 each. Modify: `src/core/root.zig`, by edits 2.1 to 2.4 (section 2.8), which only add lines.

**b. Procedure, commands, red and green.**

1. Create `src/core/tests/contract.zig` with the text of section 2.7.
2. Apply edits 2.1, 2.2, 2.3 and 2.4 of section 2.8 to `src/core/root.zig`.
3. Run `$Q test core tests.contract`. It must FAIL to compile (RED), with these four error lines and a last line `Q_EXIT=1`:

   ```text
   src/core/design.zig:1:1: error: unable to load "design.zig": FileNotFound
   src/core/diag.zig:1:1: error: unable to load "diag.zig": FileNotFound
   src/core/plan.zig:1:1: error: unable to load "plan.zig": FileNotFound
   src/core/report.zig:1:1: error: unable to load "report.zig": FileNotFound
   ```
4. Create `src/core/design.zig` (section 2.3), `src/core/plan.zig` (2.4), `src/core/report.zig` (2.5) and `src/core/diag.zig` (2.6).
5. Run `$Q test core tests.contract`. GREEN: the last two lines must be `All 11 tests passed.` and `Q_EXIT=0`.
6. Run `$Q test core`. The last two lines must be `All 117 tests passed.` and `Q_EXIT=0`.
7. Run `$Q fmt src/core/design.zig src/core/plan.zig src/core/report.zig src/core/diag.zig src/core/tests/contract.zig src/core/root.zig`. No file name, `Q_EXIT=0`.
8. Run `$Q style` with the same six files. Only `Q_EXIT=0`.
9. `git status --short` must print exactly ` M src/core/root.zig`, `?? src/core/design.zig`, `?? src/core/diag.zig`, `?? src/core/plan.zig`, `?? src/core/report.zig`, `?? src/core/tests/contract.zig`. `git add` those six files and commit.

**e. Commit subject, exactly:** `core: Design, Plan, Report and Diag contract types`

#### 2.1 Types and widths

| Item | Width | Range that justifies it |
|---|---|---|
| `core.no_name` | u32, value 2^32 - 1 | `InternPool.intern` never hands out an id above `bytes_max` = 2^32 - 2 |
| `design.NodeId` | u32 | one per net of the flattened circuit; `ground` is 0, `none` is 2^32 - 1 |
| `design.ParamId` | u16 | an ordinal in one device descriptor (the device module owns the numbering); the largest model has about 1,600 parameters; `none` is 65535 |
| `design.ModelId` | u32 | one per model row; `none` is 2^32 - 1 |
| `design.Model` | 16 bytes | a u32 name, a u16 device type, a `Span` |
| `design.Tape` | 20 bytes | two u32 rows, a u16 parameter, a `Span` |
| `design.TextWrite` | 20 bytes | a u32 model, a u32 batch, a u32 instance, a u16 parameter, a u32 `Name` |
| `design.ListWrite` | 24 bytes | a u32 model, a u32 batch, a u32 instance, a u16 parameter, a `Span` |
| `design.Batch.pins_per` | u16 | a device's pin count, under 65536 |
| `diag.Code` | u16 | code numbers 1001 to 6999 |
| `diag.FileId` | u16 | a deck reads under 65535 files; `top` is 0 |
| `diag.Diag` | 16 bytes | u16 code, u16 file, u32 offset (a file under 4 GiB), u16 length (saturating), u32 operand |

#### 2.2 Behaviour, as numbered rules

1. **`Batch.count`.** The number of instances, `names.len`. A batch of 2 names with `pins_per = 2` has 4 pins and 3 `first` entries; its count is 2. An empty batch has count 0.
2. **`Design.deviceCount`.** The sum of the batches' counts: batches of 2, 1 and 0 instances give 3.
3. **Three kinds of value, three places.** A number is a row of `Design.param` and `Design.value`. A text (a data file's path) is a `TextWrite` row whose `text` is a `Name`. A list of numbers (a matrix, the points of a wave) is a `ListWrite` row whose `values` is a `Span` of `Design.list_values`: a wave of three points written after a two-number list is rows 2 to 8. No id is ever stored as a number. A text or a list owned by a model applies to every instance on that model row; the binder hands it to each.
4. **`Live.count`.** The number of tapes, `tapes.len`.
5. **`Live.writesOf(k)`.** `writes[first[k] .. first[k + 1]]`: the rows of `Design`'s number writes that tape `k` replaces. With `first = 0, 2, 2, 3` and `writes = 100, 101, 102`: tape 0 gives `100, 101`, tape 1 nothing, tape 2 gives `102`. A `Plan` holds no parameter ordinal: the bound circuit maps a write row to its ordinal.
6. **One home per fact.** The safe-operating-area limits are in `Report` only. The topology facts are in `Plan.admission` only. `Design` has no `needs_tran_op` and `Plan` has no `soa`.
7. **`diag.info(code)`.** The catalogue row of the code: `info(.farad_warning)` is a warning titled `1F is one farad`; every other code is an error.
8. **`diag.hasError(rows)`.** True when a row's code is an error: no rows gives false; one warning gives false; a warning and an error give true.
9. **`diag.lineCol(src, at)`.** The 1-based line and column of byte `at`: in `"ab\ncd\n"`, 0 is (1, 1), 4 is (2, 2), 6 is (3, 1).
10. **Codes are never renumbered.** A retired code keeps its number under a `retired_NNNN` name.

#### 2.3 `src/core/design.zig`, whole file

```zig
//! `Design`: what the elaborator hands the device module to bind. In:
//! nothing (types only). Out: the nodes, the model rows and, per device
//! type, the instances as columns with their parameter writes by ordinal:
//! numbers in one pair of columns, texts and lists of numbers in their
//! own rows, and the tapes of the values a device computes at run time.
//! Plain rows and ids: no pointer back into the frontend, no device type
//! but its id, no id stored as a number.
//! Cites: none (the contract between the frontend and the device module).
//!
//! Contents:
//! - `pub const NodeId = enum(u32)`
//! - `pub const ParamId = enum(u16)`
//! - `pub const ModelId = enum(u32)`
//! - `pub const Span = expr.Span`
//! - `pub const Model = struct`
//! - `pub const Batch = struct`, `Batch.count(b: Batch) u32`
//! - `pub const Tape = struct`
//! - `pub const TextWrite = struct`
//! - `pub const ListWrite = struct`
//! - `pub const Design = struct`, `Design.deviceCount(d: Design) u32`

const std = @import("std");
const assert = std.debug.assert;
const intern = @import("intern.zig");
const ids = @import("ids.zig");
const expr = @import("expr.zig");
const Name = intern.Name;
const DeviceType = ids.DeviceType;

/// A node of the design: a row of `Design.node_names`. Row 0 is ground.
/// Range: one per net of the flattened circuit, below 2^32 - 1.
pub const NodeId = enum(u32) { ground = 0, none = std.math.maxInt(u32), _ };

/// A parameter of a device, by its ordinal in that device's descriptor.
/// The device module owns the numbering; nothing else computes one.
/// Range: a descriptor has under 65535 parameters (the largest model,
/// BSIMSOI, has about 1,600).
pub const ParamId = enum(u16) { none = std.math.maxInt(u16), _ };

/// A row of `Design.models`.
pub const ModelId = enum(u32) { none = std.math.maxInt(u32), _ };

/// Rows `start .. start + len` of a table.
pub const Span = expr.Span;

/// One model the devices share: a `.model` statement, or one variant of a
/// subcircuit's own model. Its writes are `Design.param` and `Design.value`
/// rows `writes.start .. writes.start + writes.len`, in the order written;
/// the last write of a parameter wins.
pub const Model = struct {
    name: Name,
    device: DeviceType,
    writes: Span = .{},
};

/// The instances of one device type, as columns: instance `k` is
/// `names[k]`, on model `model[k]`, connected to
/// `pins[k * pins_per ..][0..pins_per]` (`.none` for an optional pin left
/// out), with the writes `Design.param` and `Design.value` rows
/// `first[k] .. first[k + 1]`. `first` has one entry more than `names`.
pub const Batch = struct {
    device: DeviceType,
    /// Pins per instance: the descriptor's pin count. Range: under 65536.
    pins_per: u16,
    /// The flattened instance name: the instance path joined by dots.
    names: []const Name = &.{},
    /// The subcircuit instance each device sits in, 0 at the top level.
    owners: []const u32 = &.{},
    model: []const ModelId = &.{},
    pins: []const NodeId = &.{},
    first: []const u32 = &.{},

    /// The number of instances. Asserts the columns agree.
    pub fn count(b: Batch) u32 {
        assert(b.model.len == b.names.len and b.owners.len == b.names.len);
        assert(b.pins.len == b.names.len * b.pins_per);
        assert(b.first.len == b.names.len + 1 or b.names.len == 0);
        return @intCast(b.names.len);
    }
};

/// A value a device computes at run time: parameter `param` of instance
/// `instance` of batch `batch` is the tape `Design.ops` rows
/// `ops.start .. ops.start + ops.len` (a behavioural source's expression).
pub const Tape = struct {
    batch: u32,
    instance: u32,
    param: ParamId,
    ops: Span,
};

/// A parameter whose value is text (a data file's path): parameter
/// `param` of model `model`, or, when `model` is `.none`, of instance
/// `instance` of batch `batch`. `text` is interned as written, its case
/// kept. A row owned by a model applies to every instance on that model
/// row; the binder hands it to each such instance, because a device's
/// `prepare` step runs per instance.
pub const TextWrite = struct {
    model: ModelId = .none,
    batch: u32 = 0,
    instance: u32 = 0,
    param: ParamId,
    text: Name,
};

/// A parameter whose value is a list of numbers (a matrix row by row, the
/// points of a piecewise-linear wave as time then value): parameter
/// `param` of model `model`, or, when `model` is `.none`, of instance
/// `instance` of batch `batch`, is `Design.list_values` rows
/// `values.start .. values.start + values.len`, in order. When `param` is
/// an array parameter of the device, element i goes to ordinal
/// `param + i` and a list longer than the array is refused; when it is a
/// host setting, the device's `prepare` step takes the whole list. A row
/// owned by a model applies to every instance on that model row, as a
/// `TextWrite` does.
pub const ListWrite = struct {
    model: ModelId = .none,
    batch: u32 = 0,
    instance: u32 = 0,
    param: ParamId,
    values: Span,
};

/// The flattened circuit, before binding. Every slice lives in the arena
/// the elaborator filled. A `Name` is an id of the deck's
/// `core.InternPool`, which travels beside the design. `text_writes` and
/// `list_writes` are each sorted by owner: the rows of models first, by
/// `model`; then the rows of instances, by `batch`, then `instance`; the
/// rows of one owner in the order written.
pub const Design = struct {
    /// The name of each node; row 0 is ground.
    node_names: []const Name = &.{},
    /// The subcircuit instance each node belongs to, 0 at the top level.
    node_owner: []const u32 = &.{},
    models: []const Model = &.{},
    batches: []const Batch = &.{},
    /// The number writes `Model.writes` and `Batch.first` index, parallel.
    param: []const ParamId = &.{},
    value: []const f64 = &.{},
    text_writes: []const TextWrite = &.{},
    list_writes: []const ListWrite = &.{},
    /// The numbers `ListWrite.values` index.
    list_values: []const f64 = &.{},
    tapes: []const Tape = &.{},
    /// The tape rows and the constant pool `tapes` index.
    ops: []const expr.Op = &.{},
    consts: []const f64 = &.{},
    /// The model reference temperature, °C (`.option tnom`).
    tnom_c: f64 = 27,

    /// The number of device instances over every batch. O(batches).
    pub fn deviceCount(d: Design) u32 {
        assert(d.param.len == d.value.len);
        assert(d.node_owner.len == d.node_names.len);
        var n: u64 = 0;
        for (d.batches) |b| n += b.count();
        assert(n <= std.math.maxInt(u32));
        return @intCast(n);
    }
};

comptime {
    assert(@sizeOf(NodeId) == 4);
    assert(@sizeOf(ParamId) == 2);
    assert(@sizeOf(ModelId) == 4);
    assert(@sizeOf(Span) == 8);
    assert(@sizeOf(Model) == 16);
    assert(@sizeOf(Tape) == 20);
    assert(@sizeOf(TextWrite) == 20);
    assert(@sizeOf(ListWrite) == 24);
}
```

#### 2.4 `src/core/plan.zig`, whole file

```zig
//! `Plan`: what the frontend hands the analysis. In: nothing (types
//! only). Out: the queries, the defaults every query starts from, the
//! start state, the sources, what to record, the live values with the
//! writes they replace, the variants and the admission facts. Rows and
//! ids; no pointer back into the frontend. A `Plan` is written once, by
//! the elaborator, and only read afterwards.
//! Cites: none (the contract between the frontend and the analysis).
//!
//! Contents:
//! - `pub const Defaults = struct`
//! - `pub const Start = struct`
//! - `pub const Sources = struct`
//! - `pub const Record = struct`
//! - `pub const Live = struct`, `Live.count(l: Live) u32`, `Live.writesOf(l: Live, k: u32) []const u32`
//! - `pub const Admission = struct`
//! - `pub const Plan = struct`

const std = @import("std");
const assert = std.debug.assert;
const deck = @import("deck.zig");
const numerics = @import("numerics.zig");
const query = @import("query.zig");
const intern = @import("intern.zig");
const expr = @import("expr.zig");
const design = @import("design.zig");
const Name = intern.Name;
const Span = design.Span;

/// What every query starts from: the `.option` tolerances, temperature
/// and integration method.
pub const Defaults = struct {
    tol: numerics.Tolerances = .{},
    /// `.option temp`, °C, when given.
    temp_c: ?f64 = null,
    /// `.option method`, when given.
    method: ?query.Method = null,
};

/// The start state: `.ic` values, `.nodeset` guesses, and the capacitor
/// and inductor `ic=` values only a `uic` start applies.
pub const Start = struct {
    ic: []const deck.Ic = &.{},
    nodeset: []const deck.Ic = &.{},
    uic_ic: []const deck.Ic = &.{},
};

/// The sources analyses name or default to.
pub const Sources = struct {
    /// Node and branch row of the drive source analyses default to.
    source_node: u32 = 0,
    source_branch: u32 = 0,
    /// Row of the last net the deck introduces: the output of statements
    /// that name none.
    output_node: u32 = 0,
    /// AC excitation: n real rows, then n imaginary rows.
    ac_drive: []const f64 = &.{},
    ac_overrides: []const deck.AcOverride = &.{},
    bindings: ?deck.QueryBindings = null,
};

/// What the analysis records: the probed rows with their labels, and the
/// device operating-point variables with theirs.
pub const Record = struct {
    /// MNA rows to publish, parallel to `probe_labels`.
    probes: []const u32 = &.{},
    probe_labels: []const []const u8 = &.{},
    opvars: []const deck.OpVar = &.{},
    opvar_probes: []const u32 = &.{},
    opvar_labels: []const []const u8 = &.{},
};

/// The values that change between variants or with temperature: tape `k`
/// is `ops` rows `tapes[k].start .. tapes[k].start + tapes[k].len`, read
/// over `names` (a `live` leaf's operand is a row of `names`) and
/// `temper`; its value replaces the number writes
/// `writes[first[k] .. first[k + 1]]`, rows of `Design.param` and
/// `Design.value`. The bound circuit knows which parameter ordinal each
/// write landed on (the binder's record), so nothing here is filled in
/// later. `first` has one entry more than `tapes`. `site_ops` and `site_keys` are parallel: a distribution call
/// at tape row `site_ops[j]` (a row of `ops`, ascending) draws under key
/// `site_keys[j]`.
pub const Live = struct {
    /// The swept parameters, in row order, and each one's nominal value.
    names: []const Name = &.{},
    nominal: []const f64 = &.{},
    tapes: []const Span = &.{},
    /// What each tape reads, parallel to `tapes`.
    reads: []const expr.Reads = &.{},
    ops: []const expr.Op = &.{},
    consts: []const f64 = &.{},
    first: []const u32 = &.{},
    writes: []const u32 = &.{},
    site_ops: []const u32 = &.{},
    site_keys: []const u64 = &.{},

    /// The number of live tapes. Asserts the columns agree.
    pub fn count(l: Live) u32 {
        assert(l.reads.len == l.tapes.len);
        assert(l.first.len == l.tapes.len + 1 or l.tapes.len == 0);
        assert(l.names.len == l.nominal.len);
        return @intCast(l.tapes.len);
    }

    /// The number writes tape `k` replaces: rows of `Design.param` and
    /// `Design.value`. Asserts that `k` is a tape.
    pub fn writesOf(l: Live, k: u32) []const u32 {
        assert(k < l.count());
        const lo = l.first[k];
        const hi = l.first[k + 1];
        assert(lo <= hi and hi <= l.writes.len);
        return l.writes[lo..hi];
    }
};

/// The facts `validate` admits or refuses a query by. `topology` is the
/// one home of what the topology check found: the bound circuit needs the
/// transient fallback for an operating point exactly when
/// `topology.no_dc_path` is set.
pub const Admission = struct {
    topology: deck.Topology = .{},
    noise_gaps: []const deck.NoiseGap = &.{},
};

/// Everything the analysis needs besides the bound circuit.
pub const Plan = struct {
    queries: []const query.Query = &.{},
    defaults: Defaults = .{},
    start: Start = .{},
    sources: Sources = .{},
    record: Record = .{},
    live: Live = .{},
    /// The planned variant rows, frozen; the run's growing table is
    /// session state.
    variants: deck.Variants = .{},
    admission: Admission = .{},
    mosra: ?deck.Mosra = null,
};
```

#### 2.5 `src/core/report.zig`, whole file

```zig
//! `Report`: what the frontend hands the output. In: nothing (types
//! only). Out: the title, the measurements, the files the deck asks for
//! and the labels the writers need.
//! Cites: none (the contract between the frontend and the output).
//!
//! Contents:
//! - `pub const Report = struct`

const deck = @import("deck.zig");
const measure_card = @import("measure_card.zig");
const card_names = @import("query/card_names.zig");

/// Everything a writer needs besides the results. Every slice lives in
/// the arena the elaborator filled.
pub const Report = struct {
    title: []const u8 = "",
    /// `.meas` statements, in deck order, evaluated over finished results.
    measures: []const measure_card.Measure = &.{},
    /// The labels of the recorded rows: a view of `Plan.record.probe_labels`.
    probe_labels: []const []const u8 = &.{},
    /// The variant rows, for their labels and kinds: a view of
    /// `Plan.variants`.
    variants: deck.Variants = .{},
    /// `.option temp`, °C, when given: a copy of `Plan.defaults.temp_c`.
    temp_c: ?f64 = null,
    /// `.option soa`: the limits each accepted point is held to, read by
    /// the writers once the results exist. Its one home.
    soa: deck.Soa = .{},
    /// `.save`, when the deck has one.
    save_op: ?deck.SaveOp = null,
    /// `.stim` statements, in deck order.
    stims: []const deck.Stim = &.{},
    /// `.option em_recovery`; 1 when unset.
    em_recovery: f64 = 1,
    /// `.option emirfile`: null without one, "" for the default name.
    emir_file: ?[]const u8 = null,
    /// Each instance's name and model name, per device type.
    card_names: card_names.CardNames = .empty,
    card_models: card_names.CardNames = .empty,
};
```

#### 2.6 `src/core/diag.zig`, whole file

```zig
//! Coded diagnostics: the one row every stage appends and the one
//! catalogue of what a code means. In: nothing but a code or a byte
//! offset. Out: the row type, each code's severity and title, and the line
//! and column of an offset. Codes are never renumbered or reused; the
//! thousands digit is the stage (1 lexical, 2 syntax, 3 schema and types,
//! 4 what a statement's rules refuse, 5 elaboration, 6 binding).
//! Cites: docs/using/language.md "What is checked, and when";
//! docs/using/diagnostics.md (the published list).
//!
//! Contents:
//! - `pub const Severity = enum(u1) { err, warn }`
//! - `pub const FileId = enum(u16)`
//! - `pub const Code = enum(u16)`
//! - `pub const Info = struct { severity: Severity, title: []const u8 }`
//! - `pub const Diag = struct`
//! - `pub fn info(code: Code) Info`
//! - `pub fn hasError(rows: []const Diag) bool`
//! - `pub fn lineCol(src: []const u8, at: u32) struct { u32, u32 }`

const std = @import("std");
const assert = std.debug.assert;

/// An error fails the deck; a warning is printed and the deck reads.
pub const Severity = enum(u1) { err, warn };

/// A file of the deck, in the order the files were first read; row 0 is
/// the top file. Range: a deck reads under 65535 files.
pub const FileId = enum(u16) { top = 0, none = std.math.maxInt(u16), _ };

/// Everything a stage can say about a deck. The value is the code's
/// number, printed as `E3002` or `W1008`.
pub const Code = enum(u16) {
    // 1: lexical.
    unknown_char = 1001,
    unterminated_string = 1002,
    bad_number = 1003,
    bare_mega = 1004,
    spice_suffix = 1005,
    unknown_unit = 1006,
    spice_operator = 1007,
    farad_warning = 1008,
    percent_prefix = 1009,
    bad_escape = 1010,
    // 2: syntax.
    retired_2001 = 2001,
    unexpected = 2002,
    unclosed = 2003,
    too_deep = 2004,
    positional_after_key = 2005,
    retired_2006 = 2006,
    stray_close = 2007,
    // 3: schema and types.
    unknown_directive = 3001,
    unknown_key = 3002,
    unknown_word = 3003,
    missing_key = 3004,
    repeated_key = 3005,
    wrong_unit = 3006,
    fraction = 3007,
    wrong_kind = 3008,
    arity = 3009,
    reads_circuit = 3010,
    misplaced = 3011,
    unknown_family = 3012,
    bad_quoted_name = 3013,
    retired = 3014,
    retired_3015 = 3015,
    retired_3016 = 3016,
    duplicate_name = 3017,
    retired_3018 = 3018,
    include_site = 3019,
    meas_function = 3201,
    meas_signal = 3202,
    // 4: what a statement's rules refuse.
    retired_4001 = 4001,
    needs_earlier_argument = 4002,
    not_expressible = 4003,
    sweep_not_taken = 4004,
    meas_nested = 4201,
    // 5: elaboration.
    unknown_master = 5001,
    port_count = 5002,
    unknown_parameter = 5003,
    undefined_name = 5004,
    not_a_number = 5005,
    cyclic_parameter = 5006,
    hierarchy_too_deep = 5007,
    unknown_function = 5008,
    file_not_found = 5009,
    section_not_found = 5010,
    duplicate_section = 5011,
    include_too_deep = 5012,
    error_reached = 5013,
    bin_not_found = 5014,
    unknown_op_variable = 5015,
    unknown_node = 5016,
    // 6: binding.
    out_of_range = 6001,
    prepare_refused = 6002,
};

/// What a code means: its severity and a one-line title.
pub const Info = struct { severity: Severity, title: []const u8 };

/// One reported problem: `len` bytes at offset `at` of file `file`
/// (`len` saturates at 65535), and one more operand whose meaning the
/// code fixes (a `core.Name`, a count; 0 where it has none).
pub const Diag = struct {
    code: Code,
    file: FileId = .top,
    at: u32,
    len: u16 = 0,
    arg: u32 = 0,
};

/// The catalogue: one row per code. A code with no row fails to compile.
const table = std.EnumArray(Code, Info).init(.{
    .unknown_char = e("a character the language does not use"),
    .unterminated_string = e("a string with no closing quote on its line"),
    .bad_number = e("a number that does not read"),
    .bare_mega = e("a bare M: mega needs a unit"),
    .spice_suffix = e("a SPICE scale suffix the language does not read"),
    .unknown_unit = e("an unknown unit"),
    .spice_operator = e("a SPICE operator"),
    .farad_warning = .{ .severity = .warn, .title = "1F is one farad" },
    .percent_prefix = e("a prefix before %"),
    .bad_escape = e("a string escape other than \\\" and \\\\"),
    .retired_2001 = e("no longer reported"),
    .unexpected = e("unexpected token"),
    .unclosed = e("a bracket or block left open"),
    .too_deep = e("nested deeper than the reader reads"),
    .positional_after_key = e("a positional argument after a keyed one"),
    .retired_2006 = e("no longer reported"),
    .stray_close = e("a } with no block open"),
    .unknown_directive = e("an unknown directive"),
    .unknown_key = e("an unknown key"),
    .unknown_word = e("a word the setting does not list"),
    .missing_key = e("a required key is missing"),
    .repeated_key = e("a key given twice"),
    .wrong_unit = e("a unit that is not the slot's"),
    .fraction = e("a fraction in an integer slot"),
    .wrong_kind = e("a value of the wrong kind"),
    .arity = e("the wrong number of arguments"),
    .reads_circuit = e("reads the circuit outside a behavioural source"),
    .misplaced = e("a statement where it cannot stand"),
    .unknown_family = e("a model family or polarity the catalog does not list"),
    .bad_quoted_name = e("a quoted name with a character names may not hold"),
    .retired = e("not in the language"),
    .retired_3015 = e("no longer reported"),
    .retired_3016 = e("no longer reported"),
    .duplicate_name = e("a name used twice in one block"),
    .retired_3018 = e("no longer reported"),
    .include_site = e("the file read here has errors"),
    .meas_function = e("a measurement function the result kind does not take"),
    .meas_signal = e("a waveform where a measurement takes a value"),
    .retired_4001 = e("no longer reported"),
    .needs_earlier_argument = e("an argument that needs an earlier one"),
    .not_expressible = e("a construct the statement cannot express"),
    .sweep_not_taken = e("a sweep on a statement that takes none"),
    .meas_nested = e("a measurement inside arithmetic"),
    .unknown_master = e("a master that is no primitive, subcircuit, model or module"),
    .port_count = e("the wrong number of ports for the master"),
    .unknown_parameter = e("a parameter the device does not declare"),
    .undefined_name = e("a name nothing defines"),
    .not_a_number = e("a value that is not a real number"),
    .cyclic_parameter = e("a parameter defined through itself"),
    .hierarchy_too_deep = e("subcircuits nested deeper than 32 levels"),
    .unknown_function = e("a function nothing defines"),
    .file_not_found = e("a file that cannot be read"),
    .section_not_found = e("a library section the file does not define"),
    .duplicate_section = e("a library section defined twice"),
    .include_too_deep = e("includes nested deeper than 32 levels"),
    .error_reached = e("an .error statement was reached"),
    .bin_not_found = e("no model bin holds the instance's length and width"),
    .unknown_op_variable = e("an operating-point variable the device does not list"),
    .unknown_node = e("a node nothing connects to"),
    .out_of_range = e("a value the parameter's type cannot hold"),
    .prepare_refused = e("the device refused its settings or a data file"),
});

comptime {
    assert(@sizeOf(Code) == 2);
    assert(@sizeOf(FileId) == 2);
    assert(@sizeOf(Diag) == 16);
}

/// The catalogue row of `code`.
pub fn info(code: Code) Info {
    const row = table.get(code);
    assert(row.title.len != 0);
    assert(@backingInt(code) >= 1001 and @backingInt(code) < 7000);
    return row;
}

/// Whether any row is an error. O(rows).
pub fn hasError(rows: []const Diag) bool {
    assert(rows.len <= std.math.maxInt(u32));
    var found = false;
    for (rows) |d| found = found or info(d.code).severity == .err;
    assert(rows.len != 0 or !found);
    return found;
}

/// The 1-based line and column of byte `at` in `src`. O(at). Asserts
/// `at <= src.len`.
pub fn lineCol(src: []const u8, at: u32) struct { u32, u32 } {
    assert(at <= src.len);
    var line: u32 = 1;
    var start: u32 = 0;
    for (src[0..at], 0..) |c, k| if (c == '\n') {
        line += 1;
        start = @intCast(k + 1);
    };
    assert(start <= at);
    return .{ line, at - start + 1 };
}

// ---- private ----

fn e(comptime title: []const u8) Info {
    return .{ .severity = .err, .title = title };
}
```

#### 2.7 `src/core/tests/contract.zig`, whole file

```zig
//! Tests of the contract types: `design`, `plan`, `report`, `diag` and
//! `no_name`. Types only, so the tests pin widths, sentinels, the
//! catalogue's shape and the few accessors.

const std = @import("std");
const testing = std.testing;
const intern = @import("../intern.zig");
const root = @import("../root.zig");
const design = @import("../design.zig");
const plan = @import("../plan.zig");
const report = @import("../report.zig");
const diag = @import("../diag.zig");

test "no_name is the one id intern never hands out" {
    // Oracle: intern.zig's own bound: ids run 0 .. bytes_max, and
    // bytes_max is maxInt(u32) - 1, so maxInt(u32) is free.
    try testing.expectEqual(@as(u32, 0xffff_ffff), root.no_name.index());
    try testing.expect(intern.bytes_max < root.no_name.index());
    var pool: intern.InternPool = .{};
    defer pool.deinit(testing.allocator);
    const a = try pool.intern(testing.allocator, "a");
    try testing.expect(a != root.no_name);
    try testing.expectEqual(@as(u32, 0), a.index());
}

test "design ids: widths and sentinels" {
    // Oracle: the widths and ranges the spec states for each id.
    try testing.expectEqual(@as(usize, 4), @sizeOf(design.NodeId));
    try testing.expectEqual(@as(usize, 2), @sizeOf(design.ParamId));
    try testing.expectEqual(@as(usize, 4), @sizeOf(design.ModelId));
    try testing.expectEqual(@as(usize, 16), @sizeOf(design.Model));
    try testing.expectEqual(@as(usize, 20), @sizeOf(design.Tape));
    try testing.expectEqual(@as(usize, 20), @sizeOf(design.TextWrite));
    try testing.expectEqual(@as(usize, 24), @sizeOf(design.ListWrite));
    try testing.expectEqual(@as(u32, 0), @backingInt(design.NodeId.ground));
    try testing.expectEqual(@as(u32, 0xffff_ffff), @backingInt(design.NodeId.none));
    try testing.expectEqual(@as(u16, 0xffff), @backingInt(design.ParamId.none));
    try testing.expectEqual(@as(u32, 0xffff_ffff), @backingInt(design.ModelId.none));
}

test "a batch's columns give its count, a design sums its batches" {
    // Oracle: by hand. Two resistors of two pins and one three-pin device:
    // 2 names, 4 pins, 3 offsets; then 1 name, 3 pins, 2 offsets; 3 devices.
    const N = intern.Name;
    const n0: N = @fromBackingInt(0);
    const g = design.NodeId.ground;
    const two: design.Batch = .{
        .device = @fromBackingInt(0),
        .pins_per = 2,
        .names = &.{ n0, n0 },
        .owners = &.{ 0, 0 },
        .model = &.{ .none, .none },
        .pins = &.{ g, g, g, g },
        .first = &.{ 0, 1, 2 },
    };
    const one: design.Batch = .{
        .device = @fromBackingInt(1),
        .pins_per = 3,
        .names = &.{n0},
        .owners = &.{0},
        .model = &.{@fromBackingInt(0)},
        .pins = &.{ g, g, .none },
        .first = &.{ 2, 2 },
    };
    const empty: design.Batch = .{ .device = @fromBackingInt(2), .pins_per = 4 };
    try testing.expectEqual(@as(u32, 2), two.count());
    try testing.expectEqual(@as(u32, 1), one.count());
    try testing.expectEqual(@as(u32, 0), empty.count());
    const d: design.Design = .{
        .batches = &.{ two, one, empty },
        .param = &.{ @fromBackingInt(0), @fromBackingInt(0) },
        .value = &.{ 1e3, 2e3 },
    };
    try testing.expectEqual(@as(u32, 3), d.deviceCount());
}

test "text and list values have their own rows, owned by a model or an instance" {
    // Oracle: by hand. A model's data file, an instance's data file, and a
    // three-point wave (time, value pairs: six numbers) after a model's
    // two-number list: the wave is rows 2 .. 8 of the shared numbers.
    const path: intern.Name = @fromBackingInt(7);
    const on_model: design.TextWrite = .{ .model = @fromBackingInt(0), .param = @fromBackingInt(5), .text = path };
    const on_instance: design.TextWrite = .{ .batch = 1, .instance = 0, .param = @fromBackingInt(2), .text = path };
    try testing.expect(on_model.model != .none);
    try testing.expectEqual(design.ModelId.none, on_instance.model);
    const matrix: design.ListWrite = .{ .model = @fromBackingInt(0), .param = @fromBackingInt(3), .values = .{ .start = 0, .len = 2 } };
    const wave: design.ListWrite = .{ .batch = 0, .instance = 1, .param = @fromBackingInt(9), .values = .{ .start = 2, .len = 6 } };
    const d: design.Design = .{
        .text_writes = &.{ on_model, on_instance },
        .list_writes = &.{ matrix, wave },
        .list_values = &.{ 50, 75, 0, 0, 1e-9, 1.8, 2e-9, 0 },
    };
    const points = d.list_values[wave.values.start..][0..wave.values.len];
    try testing.expectEqualSlices(f64, &.{ 0, 0, 1e-9, 1.8, 2e-9, 0 }, points);
    try testing.expectEqual(@as(u32, 0), d.deviceCount());
    // One home for each fact: no topology flag on the design.
    try testing.expect(!@hasField(design.Design, "needs_tran_op"));
}

test "live tapes slice their writes out of the shared column" {
    // Oracle: by hand. Tape 0 replaces write rows 100 and 101, tape 1
    // none, tape 2 row 102: first = 0, 2, 2, 3.
    const l: plan.Live = .{
        .tapes = &.{ .{ .start = 0, .len = 1 }, .{ .start = 1, .len = 1 }, .{ .start = 2, .len = 3 } },
        .reads = &.{ .{ .live = true }, .{ .temper = true }, .{ .draws = true } },
        .first = &.{ 0, 2, 2, 3 },
        .writes = &.{ 100, 101, 102 },
    };
    try testing.expectEqual(@as(u32, 3), l.count());
    try testing.expectEqualSlices(u32, &.{ 100, 101 }, l.writesOf(0));
    try testing.expectEqualSlices(u32, &.{}, l.writesOf(1));
    try testing.expectEqualSlices(u32, &.{102}, l.writesOf(2));
    // A plan is written once: nothing waits for the binder.
    try testing.expect(!@hasField(plan.Live, "targets"));
    const none: plan.Live = .{};
    try testing.expectEqual(@as(u32, 0), none.count());
}

test "a plan and a report start empty" {
    // Oracle: the defaults the spec states: no queries, ngspice's
    // tolerances (reltol 1e-3), no temperature, em_recovery 1, and
    // language.md's option table for `maxwarns`, 5. The safe-operating-area
    // limits have one home, the report.
    const p: plan.Plan = .{};
    try testing.expectEqual(@as(usize, 0), p.queries.len);
    try testing.expectEqual(@as(f64, 1e-3), p.defaults.tol.reltol);
    try testing.expectEqual(@as(?f64, null), p.defaults.temp_c);
    try testing.expectEqual(@as(u32, 0), p.variants.count());
    try testing.expect(p.admission.topology.dc_loop == null);
    const r: report.Report = .{};
    try testing.expectEqual(@as(f64, 1), r.em_recovery);
    try testing.expectEqual(@as(usize, 0), r.measures.len);
    try testing.expect(r.emir_file == null);
    try testing.expectEqual(@as(u32, 5), r.soa.max_warns);
    try testing.expectEqual(@as(u32, 0), r.variants.count());
    try testing.expectEqual(@as(?f64, null), r.temp_c);
    try testing.expect(!@hasField(plan.Plan, "soa"));
}

test "the catalogue: every code has a title, its number names its stage" {
    // Oracle: the rule the spec states: codes 1001..6999, the thousands
    // digit the stage (6 is binding), one warning (1008, "1F is one farad").
    var warnings: usize = 0;
    for (std.enums.values(diag.Code)) |code| {
        const number = @backingInt(code);
        try testing.expect(number >= 1001 and number <= 6999);
        const row = diag.info(code);
        try testing.expect(row.title.len != 0);
        warnings += @intFromBool(row.severity == .warn);
    }
    try testing.expectEqual(@as(usize, 1), warnings);
    try testing.expectEqual(diag.Severity.warn, diag.info(.farad_warning).severity);
    try testing.expectEqual(@as(u16, 1004), @backingInt(diag.Code.bare_mega));
    try testing.expectEqual(@as(u16, 1010), @backingInt(diag.Code.bad_escape));
    try testing.expectEqual(@as(u16, 3019), @backingInt(diag.Code.include_site));
    try testing.expectEqual(@as(u16, 5013), @backingInt(diag.Code.error_reached));
    try testing.expectEqual(@as(u16, 6001), @backingInt(diag.Code.out_of_range));
    try testing.expectEqual(@as(u16, 6002), @backingInt(diag.Code.prepare_refused));
    try testing.expectEqual(@as(usize, 16), @sizeOf(diag.Diag));
}

test "hasError: a warning alone is no error" {
    // Oracle: by hand from the severities above.
    const warn: diag.Diag = .{ .code = .farad_warning, .at = 0 };
    const err: diag.Diag = .{ .code = .unknown_key, .at = 4, .len = 3 };
    try testing.expect(!diag.hasError(&.{}));
    try testing.expect(!diag.hasError(&.{warn}));
    try testing.expect(diag.hasError(&.{ warn, err }));
}

test "lineCol: the 1-based line and column of an offset" {
    // Oracle: by hand on "ab\ncd\n": offset 0 is 1:1, offset 4 ('d') is
    // 2:2, offset 6 (the end) is 3:1, offset 2 (the newline) is 1:3.
    const src = "ab\ncd\n";
    try testing.expectEqual(.{ 1, 1 }, diag.lineCol(src, 0));
    try testing.expectEqual(.{ 2, 2 }, diag.lineCol(src, 4));
    try testing.expectEqual(.{ 3, 1 }, diag.lineCol(src, 6));
    try testing.expectEqual(.{ 1, 3 }, diag.lineCol(src, 2));
}
```

#### 2.8 Edits to `src/core/root.zig`

**Edit 2.1, `src/core/root.zig`: lines added, nothing removed.** The old text is one line that occurs exactly once in the file. Replace it with the new text (the same line, then the added lines).

Old:

```text
//! - ids (`ids.zig`): `DeviceType`, `GROUND`
```

New:

```text
//! - ids (`ids.zig`): `DeviceType`, `GROUND`
//! - contract (`design.zig`, `plan.zig`, `report.zig`, `diag.zig`): namespaces `design`, `plan`, `report`, `diag`;
//!   `Design`, `Plan`, `Report`, `Diag`, `no_name`
```

**Edit 2.2, `src/core/root.zig`: lines added, nothing removed.** The old text is one line that occurs exactly once in the file. Replace it with the new text (the same line, then the added lines).

Old:

```text
pub const expr = @import("expr.zig");
```

New:

```text
pub const expr = @import("expr.zig");
/// `Design`: the flattened circuit the device module binds.
pub const design = @import("design.zig");
/// `Plan`: what the analysis runs.
pub const plan = @import("plan.zig");
/// `Report`: what the output writes.
pub const report = @import("report.zig");
/// Coded diagnostics: the row and the catalogue.
pub const diag = @import("diag.zig");
```

**Edit 2.3, `src/core/root.zig`: lines added, nothing removed.** The old text is one line that occurs exactly once in the file. Replace it with the new text (the same line, then the added lines).

Old:

```text
pub const Name = intern.Name;
```

New:

```text
pub const Name = intern.Name;
/// The id no name has: an absent name in a row. `InternPool.intern` never
/// hands it out (`intern.bytes_max` keeps every id below it).
pub const no_name: Name = @fromBackingInt(std.math.maxInt(u32));

pub const Design = design.Design;
pub const Plan = plan.Plan;
pub const Report = report.Report;
pub const Diag = diag.Diag;
```

**Edit 2.4, `src/core/root.zig`: lines added, nothing removed.** The old text is one line that occurs exactly once in the file. Replace it with the new text (the same line, then the added lines).

Old:

```text
    _ = expr;
```

New:

```text
    _ = expr;
    _ = design;
    _ = plan;
    _ = report;
    _ = diag;
    _ = @import("tests/contract.zig");
```

### Step 3: the `Variants` builder

**a. Files.** Create: `src/core/tests/variants.zig` (69 code lines), `src/core/variants.zig` (73); limit 500 each. Modify: `src/core/root.zig`, by edits 3.1 to 3.3 (section 3.4), which only add lines.

**b. Procedure, commands, red and green.**

1. Create `src/core/tests/variants.zig` with the text of section 3.3.
2. Create `src/core/variants.zig` holding only these three lines:

   ```zig
   test {
       _ = @import("tests/variants.zig");
   }
   ```
3. Apply edits 3.1, 3.2 and 3.3 of section 3.4 to `src/core/root.zig`.
4. Run `$Q test core tests.variants`. It must FAIL to compile (RED). The first error line must be:

   ```text
   src/core/tests/variants.zig:12:20: error: root source file struct 'variants' has no member named 'Builder'
   ```
   and the last line `Q_EXIT=1`.
5. Replace the whole of `src/core/variants.zig` with the text of section 3.2.
6. Run `$Q test core tests.variants`. GREEN: the last two lines must be `All 6 tests passed.` and `Q_EXIT=0`.
7. Run `$Q test core`. The last two lines must be `All 121 tests passed.` and `Q_EXIT=0`.
8. Run `$Q fmt src/core/variants.zig src/core/tests/variants.zig src/core/root.zig`. No file name, `Q_EXIT=0`.
9. Run `$Q style` with the same three files. Only `Q_EXIT=0`.
10. `git status --short` must print exactly ` M src/core/root.zig`, `?? src/core/tests/variants.zig`, `?? src/core/variants.zig`. `git add` those three files and commit.

**e. Commit subject, exactly:** `core.variants: the one builder of Variants rows`

#### 3.1 Behaviour, as numbered rules

1. **`Builder.add(gpa, row)`.** Appends one variant and returns its index, counting from 0. Three adds return 0, 1, 2.
2. **Round trip.** After the adds, `view()` is a `Variants` whose own accessors give back each row: `writes(v)` the row's `refs` and `values`, `labelAt(v)` its label, `tempAt(v)` its temperature, `axisAt(v)` its axis, `kindAt(v)` its kind.
3. **A failed add changes nothing.** On `OutOfMemory` the table reads exactly as before the call, and a later add works.
4. **An empty builder is an empty table.** `view()` of a new builder has count 0 and an empty `starts`.
5. **The allocator comes per call.** The builder stores none.

#### 3.2 `src/core/variants.zig`, whole file

```zig
//! The one builder of `Variants` rows. In: one variant at a time (its
//! label, what made it, its temperature, its axis value and its parameter
//! writes). Out: the `Variants` table over the rows so far. Every planner
//! of `.step`, `.data`, Monte Carlo and `.alter` rows appends here, so the
//! table's invariants (parallel columns, one `starts` entry more than
//! rows) have one writer.
//! Cites: deck.zig `Variants` (the table's layout).
//!
//! Contents:
//! - `pub const Row = struct`
//! - `pub const Builder = struct`: `deinit`, `add`, `view`

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Variants = @import("deck.zig").Variants;

/// One variant as its planner states it. `refs` and `values` are
/// parallel: parameter `refs[i]` takes `values[i]`.
pub const Row = struct {
    /// Plot-name suffix without parentheses: `p=1.5`, `monte=3`.
    label: []const u8,
    kind: Variants.Kind,
    /// Circuit temperature in °C, or null for the deck's.
    temp_c: ?f64 = null,
    /// The variant's value of the first swept name.
    axis: f64 = 0,
    refs: []const u32 = &.{},
    values: []const f64 = &.{},
};

/// The table under construction. Start from `.{}`; free with `deinit`.
/// Labels are borrowed, not copied: they must outlive every `view`.
pub const Builder = struct {
    labels: std.ArrayList([]const u8) = .empty,
    temp_c: std.ArrayList(?f64) = .empty,
    axis: std.ArrayList(f64) = .empty,
    starts: std.ArrayList(u32) = .empty,
    refs: std.ArrayList(u32) = .empty,
    values: std.ArrayList(f64) = .empty,
    kinds: std.ArrayList(Variants.Kind) = .empty,

    /// Frees the columns; every `view` dies with them.
    pub fn deinit(b: *Builder, gpa: Allocator) void {
        assert(b.refs.items.len == b.values.items.len);
        assert(b.labels.items.len == b.kinds.items.len);
        b.labels.deinit(gpa);
        b.temp_c.deinit(gpa);
        b.axis.deinit(gpa);
        b.starts.deinit(gpa);
        b.refs.deinit(gpa);
        b.values.deinit(gpa);
        b.kinds.deinit(gpa);
        b.* = undefined;
    }

    /// Appends `row` and returns its variant index. Fails with
    /// `OutOfMemory`, leaving the table as it was; fails with
    /// `error.Overflow` when the writes would pass u32 rows. Asserts that
    /// `row.refs` and `row.values` have equal lengths.
    pub fn add(b: *Builder, gpa: Allocator, row: Row) (Allocator.Error || error{Overflow})!u32 {
        assert(row.refs.len == row.values.len);
        assert(b.refs.items.len == b.values.items.len);
        const index = b.labels.items.len;
        if (index >= std.math.maxInt(u32)) return error.Overflow;
        if (row.refs.len > std.math.maxInt(u32) - b.refs.items.len) return error.Overflow;
        // Everything fallible first: the appends below cannot fail.
        try b.labels.ensureUnusedCapacity(gpa, 1);
        try b.temp_c.ensureUnusedCapacity(gpa, 1);
        try b.axis.ensureUnusedCapacity(gpa, 1);
        try b.kinds.ensureUnusedCapacity(gpa, 1);
        try b.starts.ensureUnusedCapacity(gpa, 2);
        try b.refs.ensureUnusedCapacity(gpa, row.refs.len);
        try b.values.ensureUnusedCapacity(gpa, row.values.len);
        if (b.starts.items.len == 0) b.starts.appendAssumeCapacity(0);
        b.labels.appendAssumeCapacity(row.label);
        b.temp_c.appendAssumeCapacity(row.temp_c);
        b.axis.appendAssumeCapacity(row.axis);
        b.kinds.appendAssumeCapacity(row.kind);
        b.refs.appendSliceAssumeCapacity(row.refs);
        b.values.appendSliceAssumeCapacity(row.values);
        b.starts.appendAssumeCapacity(@intCast(b.refs.items.len));
        assert(b.starts.items.len == b.labels.items.len + 1);
        return @intCast(index);
    }

    /// The table over the rows so far. It borrows the builder's columns:
    /// valid until the next `add` or `deinit`.
    pub fn view(b: *const Builder) Variants {
        assert(b.refs.items.len == b.values.items.len);
        assert(b.labels.items.len == 0 or b.starts.items.len == b.labels.items.len + 1);
        return .{
            .labels = b.labels.items,
            .temp_c = b.temp_c.items,
            .axis = b.axis.items,
            .starts = if (b.labels.items.len == 0) &.{} else b.starts.items,
            .refs = b.refs.items,
            .values = b.values.items,
            .kinds = b.kinds.items,
        };
    }
};

test {
    _ = @import("tests/variants.zig");
}
```

#### 3.3 `src/core/tests/variants.zig`, whole file

```zig
//! Tests of the `Variants` builder. Oracle throughout: a round trip. Rows
//! go in through `Builder.add` and are read back through `Variants`'
//! own accessors (deck.zig), which the builder does not share code with.

const std = @import("std");
const testing = std.testing;
const variants = @import("../variants.zig");
const Variants = @import("../deck.zig").Variants;

test "rows added come back through the table's accessors" {
    const gpa = testing.allocator;
    var b: variants.Builder = .{};
    defer b.deinit(gpa);
    try testing.expectEqual(@as(u32, 0), b.view().count());
    try testing.expectEqual(@as(u32, 0), try b.add(gpa, .{ .label = "p=1", .kind = .step, .axis = 1, .refs = &.{ 4, 9 }, .values = &.{ 1.5, 2.5 } }));
    try testing.expectEqual(@as(u32, 1), try b.add(gpa, .{ .label = "monte=2", .kind = .monte, .temp_c = 85, .axis = 2 }));
    try testing.expectEqual(@as(u32, 2), try b.add(gpa, .{ .label = "alter=1", .kind = .alter, .refs = &.{7}, .values = &.{-3} }));
    const v = b.view();
    try testing.expectEqual(@as(u32, 3), v.count());
    const r0, const x0 = v.writes(0);
    try testing.expectEqualSlices(u32, &.{ 4, 9 }, r0);
    try testing.expectEqualSlices(f64, &.{ 1.5, 2.5 }, x0);
    const r1, const x1 = v.writes(1);
    try testing.expectEqual(@as(usize, 0), r1.len);
    try testing.expectEqual(@as(usize, 0), x1.len);
    const r2, const x2 = v.writes(2);
    try testing.expectEqualSlices(u32, &.{7}, r2);
    try testing.expectEqualSlices(f64, &.{-3}, x2);
    try testing.expectEqualStrings("p=1", v.labelAt(0));
    try testing.expectEqualStrings("monte=2", v.labelAt(1));
    try testing.expectEqualStrings("alter=1", v.labelAt(2));
    try testing.expectEqual(@as(?f64, null), v.tempAt(0));
    try testing.expectEqual(@as(?f64, 85), v.tempAt(1));
    try testing.expectEqual(@as(f64, 1), v.axisAt(0));
    try testing.expectEqual(@as(f64, 2), v.axisAt(1));
    try testing.expectEqual(@as(f64, 0), v.axisAt(2));
    try testing.expectEqual(Variants.Kind.step, v.kindAt(0));
    try testing.expectEqual(Variants.Kind.monte, v.kindAt(1));
    try testing.expectEqual(Variants.Kind.alter, v.kindAt(2));
}

test "a failed add leaves the table as it was" {
    // Oracle: the contract of `add`: on OutOfMemory nothing changed. Fail
    // every allocation in turn; after each failure the table still reads
    // as the one row added before, and a later add still works.
    const first: variants.Row = .{ .label = "a", .kind = .data, .axis = 3, .refs = &.{1}, .values = &.{10} };
    const second: variants.Row = .{ .label = "b", .kind = .step, .refs = &.{ 2, 3, 4, 5, 6, 7, 8, 9 }, .values = &.{ 1, 2, 3, 4, 5, 6, 7, 8 } };
    var fail_at: usize = 0;
    while (fail_at < 64) : (fail_at += 1) {
        var failing = testing.FailingAllocator.init(testing.allocator, .{});
        const gpa = failing.allocator();
        var b: variants.Builder = .{};
        defer b.deinit(gpa);
        _ = try b.add(gpa, first);
        failing.fail_index = failing.alloc_index + fail_at;
        if (b.add(gpa, second)) |index| {
            // No allocation was left to fail: the sweep is complete.
            try testing.expectEqual(@as(u32, 1), index);
            try testing.expectEqual(@as(u32, 2), b.view().count());
            break;
        } else |err| {
            try testing.expectEqual(error.OutOfMemory, err);
            const v = b.view();
            try testing.expectEqual(@as(u32, 1), v.count());
            const r, const x = v.writes(0);
            try testing.expectEqualSlices(u32, &.{1}, r);
            try testing.expectEqualSlices(f64, &.{10}, x);
            try testing.expectEqualStrings("a", v.labelAt(0));
        }
    } else return error.SweepDidNotFinish;
}

test "an empty builder is an empty table" {
    // Oracle: deck.zig: an empty `Variants` has no rows and no `starts`.
    var b: variants.Builder = .{};
    defer b.deinit(testing.allocator);
    const v = b.view();
    try testing.expectEqual(@as(u32, 0), v.count());
    try testing.expectEqual(@as(usize, 0), v.starts.len);
    try testing.expectEqual(@as(usize, 0), v.labels.len);
}
```

#### 3.4 Edits to `src/core/root.zig`

**Edit 3.1, `src/core/root.zig`: lines added, nothing removed.** The old text is one line that occurs exactly once in the file. Replace it with the new text (the same line, then the added lines).

Old:

```text
//!   `Design`, `Plan`, `Report`, `Diag`, `no_name`
```

New:

```text
//!   `Design`, `Plan`, `Report`, `Diag`, `no_name`
//! - variants (`variants.zig`): namespace `variants`
```

**Edit 3.2, `src/core/root.zig`: lines added, nothing removed.** The old text is one line that occurs exactly once in the file. Replace it with the new text (the same line, then the added lines).

Old:

```text
pub const diag = @import("diag.zig");
```

New:

```text
pub const diag = @import("diag.zig");
/// The one builder of `Variants` rows.
pub const variants = @import("variants.zig");
```

**Edit 3.3, `src/core/root.zig`: lines added, nothing removed.** The old text is one line that occurs exactly once in the file. Replace it with the new text (the same line, then the added lines).

Old:

```text
    _ = diag;
```

New:

```text
    _ = diag;
    _ = variants;
```

## 2. Not in this spec

- Moving `core.Deck`'s fields into `Plan` and `Report`, `validate` taking a `*const Plan`, and every user of the new types: other sections' steps.
- The device module's descriptor table and binder (they read `core.design`): spec D. The table from a `Design` write row to the bound parameter ordinal is the bound circuit's, in that spec.
- The scaled-sigma, worst-case and optimizer rows a `Report` will carry: their row types are frontend types today (`src/frontend/Netlist/card_rows.zig` `Monte`, `Fail`, `Wcd`, `WcdSpec`, `Optimize`); they move to core with the section that makes the driver read plain rows.
- The reader's rows and its use of `core.diag`: spec B.
- Diagnostics beyond the codes given here (16 of class 5, elaboration; 2 of class 6, binding): later codes are added at the end of their class, never renumbered.

Integration, not for the implementer: after the branch is done the build lane runs `$Q check` on `core`, `output`, `output-measure`, `solver`, `analysis`, `device` and `frontend-Jobs`. No `build.zig` change is needed.

When all steps are done, send `design-canonical-rows` one message: `git log --oneline -4` and the last two lines of the step 3 run of `$Q test core`.

## Stop rules

Stop, send one message to `design-canonical-rows` with the file, the line, the command and the compiler output, and wait, when:

1. a `$Q` run prints something other than this spec says (another error, another test count, a file name from `$Q fmt` that `$Q fix` does not clear, a line from `$Q style`);
2. an "old text" does not occur exactly once in its file;
3. anything here is unclear to you, or two parts disagree;
4. a text here does not compile;
5. you believe a test is wrong.

Never improvise. Never edit a test to make it pass. Never change a signature, a field, an enum member or a doc comment.
