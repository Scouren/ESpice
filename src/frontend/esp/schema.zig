//! The schema of the ESPice language as comptime data: the slot types a
//! statement's keys are written with, one struct per directive (its fields
//! are its keys), and the calls a value may be (waves, ranges, sweeps,
//! measurement functions, behavioural forms). In: nothing. Out: types the
//! generic filler (fill.zig) reads statements into, and that later stages
//! take as they are. A field's type says how it is read and what is stored;
//! a field that is `?T` is optional, `Flag` is a bare word, anything else
//! is required. A directive with no row in `SpecOf` does not compile.
//! Cites: docs/using/language.md (every statement's signature); the
//! decisions of the language review (keyed settings, own directives, the
//! `sweep=` key, commas, removed keys).
//!
//! Contents:
//! - slot vocabulary: `Q`, `Reads`, `ValueSlot`, `ProbeKind`, `ProbeFn`,
//!   `RefKind`, `RangeForms`, `Slot`, `none`
//! - slot types: `Value`, `Quantity`, `Real`, `Int`, `Expr`, `Behav`,
//!   `MeasVal`, `SignalExpr`, `Lit`, `LitInt`, `Flag`, `String`, `Name`,
//!   `Node`, `Ref`, `Probe`, `Range`, `List`, `Tuple`, `Group`, `Many`,
//!   `Pair`, `Either`, `Open`, `FuncDef`
//! - rules and placement: `RuleKind`, `Place`
//! - `pub const Directive`, `pub fn SpecOf(comptime d: Directive) type`
//! - one `pub const` struct per directive and per call
//! - `Count`, `SourceValue`, `Threshold`, `unbounded`, `Time`, `Freq`,
//!   `Volt`, `Ohms`, `Vout`, `One`, `Grid`, `GridNL`, `Axis`, `StepAxis`,
//!   `Times`, `Src`, `Vsrc`, `Mod`, `Edge`, `NodeOrProbe`, `Signal`,
//!   `EventCount`, `Elem`, `B`, `Key`, `Val`

const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const structure = @import("schema_structure.zig");
const dc_ac = @import("schema_dc_ac.zig");
const time = @import("schema_time.zig");
const runs = @import("schema_runs.zig");
const meas = @import("schema_meas.zig");
const calls = @import("schema_calls.zig");

// ---- slot vocabulary ----

/// What a unit measures. The members and their order are number.zig's
/// `Quantity` (asserted where both are imported).
pub const Q = enum(u8) { none, voltage, current, time, frequency, resistance, conductance, capacitance, inductance, length, temperature, angle, ratio };

/// What an expression in the slot may read. The members and their order
/// are expr.zig's `Mode`.
pub const Reads = enum(u2) { value, behavioural, signal, meas_value };

/// How a value slot is checked.
pub const ValueSlot = struct {
    /// The unit a literal may carry besides none.
    q: Q = .none,
    /// A literal may carry `%` (a `real`, a threshold).
    pct: bool = false,
    /// A literal has no fraction.
    int: bool = false,
    /// Any unit on a literal is read and not checked.
    any_unit: bool = false,
    /// A literal's unit is the enclosing source's: volts or amperes.
    source_unit: bool = false,
    /// Signs and a number only: no name, no expression.
    literal: bool = false,
    reads: Reads = .value,
};

/// Which probes a probe slot takes.
pub const ProbeKind = enum(u8) {
    /// `v(a)` or `v(a, b)`.
    v,
    /// `v(a)`, `v(a, b)` or `i(x)`.
    vi,
    /// `v(a)` only.
    single,
    /// `v`, `i`, `op` and the AC forms `vdb vm vp vr vi`.
    any,
    /// What only a measurement's signal takes as a probe and no
    /// expression can hold: `vdb vm vp vr vi` and `lstb(part)`.
    meas,
};

/// A probe's function.
pub const ProbeFn = enum(u8) { v, i, op, vdb, vm, vp, vr, vi, lstb };

/// What a reference names; resolved when the deck is built.
pub const RefKind = enum(u8) { instance, source, vsource, model, subckt, param, meas, data, sweepable };

/// The range forms a slot takes: `lin(a, b, step=)`, `lin(a, b, n=)`,
/// `dec(a, b, n=)`, `oct(a, b, n=)`, `[v1, v2]`.
pub const RangeForms = packed struct(u8) { lin_step: bool = false, lin_n: bool = false, dec: bool = false, oct: bool = false, list: bool = false, _: u3 = 0 };

/// How a slot type is read. Every slot type has `pub const slot: Slot`.
pub const Slot = union(enum) {
    /// An expression (`Value`): stores an expr.zig `Val` as its `u32` bits.
    value: ValueSlot,
    /// `"text"`: stores the byte range of the text between the quotes.
    string,
    /// A name: a word or a quoted name.
    name,
    /// A node: a name or digits.
    node,
    /// A name of something the deck defines.
    ref: RefKind,
    probe: ProbeKind,
    range: RangeForms,
    /// `[a, b]` of `Elem`, `min` to `max` elements.
    list: Count,
    /// `(a, b)` of `Elem`, comma-separated.
    tuple: Count,
    /// `(a b c)` of `Elem`, blank-separated: a port list.
    group,
    /// Positional values of `Elem` to the statement's end, at least one.
    many,
    /// `(a, b)`: an `A` and a `B`.
    pair,
    /// An `A` when the token admits one, else a `B`.
    either,
    /// `name(args)`: a union whose member names are the call names; the
    /// arguments are read into the member's struct.
    calls,
    /// The `key = value` settings no field names: `Key` and `Val`,
    /// `min` to `max` of them.
    open: Count,
    /// `name(a, b) = expr`: a `.func` definition.
    func_def,

    /// An element count's bounds.
    pub const Count = struct { min: u32 = 0, max: u32 = std.math.maxInt(u32) };
};

/// An absent row index or name (a probe's second node).
pub const none: u32 = std.math.maxInt(u32);

/// A number with no unit or `%`, or an expression.
pub const Real = Value(.{ .pct = true });
/// A whole number, or an expression.
pub const Int = Value(.{ .int = true });
/// Any expression; a literal's unit is not checked.
pub const Expr = Value(.{ .any_unit = true });
/// An expression that may read the circuit (a behavioural source).
pub const Behav = Value(.{ .any_unit = true, .reads = .behavioural });
/// A measurement's level, time or goal: no waveform.
pub const MeasVal = Value(.{ .any_unit = true, .reads = .meas_value });
/// A measurement's signal written as an expression of probes and names.
pub const SignalExpr = Value(.{ .any_unit = true, .reads = .signal });

/// A literal whole number.
pub const LitInt = Value(.{ .int = true, .literal = true });
/// A wave's value: the unit is the source's.
pub const SourceValue = Value(.{ .source_unit = true });
/// A threshold: a voltage, or a share of the swing written with `%`.
pub const Threshold = Value(.{ .q = .voltage, .pct = true });

/// The bare key: `uic`.
pub const Flag = bool;

/// `"text"`: bytes `at..at + len` of the file, without the quotes.
pub const String = struct {
    at: u32,
    len: u32,
    pub const slot: Slot = .string;
};

/// A name the statement introduces or uses as written.
pub const Name = struct {
    n: core.Name,
    pub const slot: Slot = .name;
};

/// A node: a name or digits.
pub const Node = struct {
    n: core.Name,
    pub const slot: Slot = .node;
};

/// `name(a, b) = expr`: a function's name, its formals and its body.
pub const FuncDef = struct {
    name: core.Name,
    formals_start: u32,
    formals_len: u32,
    body: u32,
    pub const slot: Slot = .func_def;
};

/// No upper bound on a count.
pub const unbounded: u32 = std.math.maxInt(u32);

// ---- rules and placement ----

/// A rule over a statement's keys that its struct cannot say. A struct
/// lists its rules as `pub const rules = .{ .{ kind, a, b }, ... }`, `a`
/// and `b` each a key name or a tuple of key names (`b` absent for the
/// one-set kinds).
pub const RuleKind = enum(u8) {
    /// If any key of `a` is given, every key of `b` must be.
    requires,
    /// If any key of `a` is given, at least one key of `b` must be.
    requires_any,
    /// If any key of `a` is given, no key of `b` may be.
    excludes,
    /// The keys of `a` are all given or all absent.
    together,
    /// Exactly one key of `a` is given.
    one_of,
    /// At most one key of `a` is given.
    at_most_one,
};

/// Where a directive may stand; checked by the driver.
pub const Place = struct {
    /// Only in the deck's own file, never in an included one.
    top_file: bool = false,
    /// Not inside a block.
    top_level: bool = false,
    /// At most once in a deck.
    once: bool = false,
    /// The statement before it in its block is one of these.
    follows: []const Directive = &.{},
    /// Only these may come after it in its block.
    only_before: []const Directive = &.{},
};

// ---- aliases ----

/// A time.
pub const Time = Quantity(.time);
/// A frequency.
pub const Freq = Quantity(.frequency);
/// A voltage.
pub const Volt = Quantity(.voltage);
/// A resistance.
pub const Ohms = Quantity(.resistance);
/// `v(a)` or `v(a, b)`.
pub const Vout = Probe(.v);
/// `v(a)`, `v(a, b)` or `i(x)`.
pub const Out = Probe(.vi);
/// `v(a)`.
pub const One = Probe(.single);
/// A frequency grid: `dec`, `oct`, `lin` by count, or a list.
pub const Grid = Range(.{ .dec = true, .oct = true, .lin_n = true, .list = true });
/// A frequency grid that takes no list.
pub const GridNL = Range(.{ .dec = true, .oct = true, .lin_n = true });
/// A sweep axis: every range form.
pub const Axis = Range(.{ .lin_step = true, .lin_n = true, .dec = true, .oct = true, .list = true });
/// A `.step` axis: no `lin` by count.
pub const StepAxis = Range(.{ .lin_step = true, .dec = true, .oct = true, .list = true });
/// A range of times: `lin` by count, `dec`, `oct` or a list.
pub const Times = Range(.{ .lin_n = true, .dec = true, .oct = true, .list = true });
/// A V or I source.
pub const Src = Ref(.source);
/// A V source.
pub const Vsrc = Ref(.vsource);
/// A model.
pub const Mod = Ref(.model);
/// A rising or a falling edge.
pub const Edge = enum(u8) { rise, fall };
/// A node by name, or a `v()` or `i()` probe.
pub const NodeOrProbe = Either(Out, Node);
/// A measurement's signal: an AC or loop-gain probe, or an expression of
/// probes, `time` and names.
pub const Signal = Either(Probe(.meas), SignalExpr);
/// An event count, or `last`.
pub const EventCount = Either(enum(u8) { last }, Int);

// ---- the directives ----

/// Every directive of the language.
pub const Directive = enum(u8) {
    title,
    param,
    func,
    model,
    subckt,
    global,
    connect,
    @"if",
    elseif,
    @"else",
    include,
    lib,
    section,
    hdl,
    verilog,
    load,
    save,
    alter,
    option,
    ic,
    nodeset,
    probe,
    @"error",
    op,
    dc,
    tf,
    sens,
    dcmatch,
    dcsens,
    dcxf,
    dcinc,
    mc,
    ac,
    noise,
    pz,
    disto,
    sp,
    lin,
    net,
    stb,
    lstb,
    acmatch,
    acxf,
    tran,
    four,
    fft,
    trannoise,
    envelope,
    matex,
    pss,
    pac,
    pxf,
    pnoise,
    ptdnoise,
    qpss,
    hb,
    hbac,
    hbxf,
    hbnoise,
    hblin,
    phasenoise,
    step,
    data,
    wcd,
    variation,
    meas,
    slew,
    setup,
    hold,
    edge,
    irdrop,
    levels,
    dout,
    biaschk,
    stim,
    stimdata,
    mosra,
    appendmodel,
    sample,
};

comptime {
    assert(@sizeOf(Q) == 1);
    assert(@sizeOf(RangeForms) == 1);
    assert(@sizeOf(Real) == 4);
    assert(@sizeOf(Probe(.v)) == 12);
    assert(@typeInfo(Directive).@"enum".field_names.len == 79);
}

// ---- the type constructors ----

// ---- slot types ----

/// A value slot checked as `d` says. `v` holds an expr.zig `Val`'s bits.
pub fn Value(comptime d: ValueSlot) type {
    return struct {
        v: u32,
        pub const slot: Slot = .{ .value = d };
    };
}

/// A number with its unit or none, or an expression.
pub fn Quantity(comptime q: Q) type {
    return Value(.{ .q = q });
}

/// A literal number with the unit of `q` or none: no expression.
pub fn Lit(comptime q: Q) type {
    return Value(.{ .q = q, .literal = true });
}

/// The name of something the deck defines, of kind `kind`.
pub fn Ref(comptime kind: RefKind) type {
    return struct {
        n: core.Name,
        pub const slot: Slot = .{ .ref = kind };
    };
}

/// A probe: its function and one or two names (`b` is `none` for one).
pub fn Probe(comptime kind: ProbeKind) type {
    return struct {
        f: ProbeFn,
        a: u32,
        b: u32,
        pub const slot: Slot = .{ .probe = kind };
    };
}

/// A range of the given forms: `id` is its row in the file's ranges.
pub fn Range(comptime forms: RangeForms) type {
    return struct {
        id: u32,
        pub const slot: Slot = .{ .range = forms };
    };
}

/// `[a, b]`: `len` elements of `T` from row `start` of the file's lists.
pub fn List(comptime E: type, comptime min: u32, comptime max: u32) type {
    return struct {
        start: u32,
        len: u32,
        pub const Elem = E;
        pub const slot: Slot = .{ .list = .{ .min = min, .max = max } };
    };
}

/// `(a, b)`, comma-separated: stored as a list.
pub fn Tuple(comptime E: type, comptime min: u32, comptime max: u32) type {
    return struct {
        start: u32,
        len: u32,
        pub const Elem = E;
        pub const slot: Slot = .{ .tuple = .{ .min = min, .max = max } };
    };
}

/// `(a b c)`, blank-separated: a port list.
pub fn Group(comptime E: type) type {
    return struct {
        start: u32,
        len: u32,
        pub const Elem = E;
        pub const slot: Slot = .group;
    };
}

/// Positional values to the statement's end, at least one.
pub fn Many(comptime E: type) type {
    return struct {
        start: u32,
        len: u32,
        pub const Elem = E;
        pub const slot: Slot = .many;
    };
}

/// `(a, b)`.
pub fn Pair(comptime First: type, comptime Second: type) type {
    return struct {
        a: First,
        b: Second,
        pub const A = First;
        pub const B = Second;
        pub const slot: Slot = .pair;
    };
}

/// An `A` when the token admits one, else a `B`.
pub fn Either(comptime First: type, comptime Second: type) type {
    return union(enum) {
        a: First,
        b: Second,
        pub const A = First;
        pub const B = Second;
        pub const slot: Slot = .either;
    };
}

/// The `key = value` settings no field names: `len` rows from `start` of
/// the file's settings.
pub fn Open(comptime K: type, comptime V: type, comptime min: u32, comptime max: u32) type {
    return struct {
        start: u32,
        len: u32,
        pub const Key = K;
        pub const Val = V;
        pub const slot: Slot = .{ .open = .{ .min = min, .max = max } };
    };
}

/// The struct a directive's statement is read into. A directive with no
/// prong here does not compile.
pub fn SpecOf(comptime d: Directive) type {
    return switch (d) {
        .title => structure.Title,
        .param => structure.Param,
        .func => structure.Func,
        .model => structure.Model,
        .subckt => structure.Subckt,
        .global => structure.Global,
        .connect => structure.Connect,
        .@"if" => structure.If,
        .elseif => structure.Elseif,
        .@"else" => structure.Else,
        .include => structure.Include,
        .lib => structure.Lib,
        .section => structure.Section,
        .hdl => structure.Hdl,
        .verilog => structure.Verilog,
        .load => structure.Load,
        .save => structure.Save,
        .alter => structure.Alter,
        .option => structure.Option,
        .ic => structure.Ic,
        .nodeset => structure.Nodeset,
        .probe => structure.ProbeD,
        .@"error" => structure.ErrorD,
        .op => dc_ac.Op,
        .dc => dc_ac.Dc,
        .tf => dc_ac.Tf,
        .sens => dc_ac.Sens,
        .dcmatch => dc_ac.Dcmatch,
        .dcsens => dc_ac.Dcsens,
        .dcxf => dc_ac.Dcxf,
        .dcinc => dc_ac.Dcinc,
        .mc => dc_ac.Mc,
        .ac => dc_ac.Ac,
        .noise => dc_ac.Noise,
        .pz => dc_ac.Pz,
        .disto => dc_ac.Disto,
        .sp => dc_ac.Sp,
        .lin => dc_ac.Lin,
        .net => dc_ac.Net,
        .stb => dc_ac.Stb,
        .lstb => dc_ac.Lstb,
        .acmatch => dc_ac.Acmatch,
        .acxf => dc_ac.Acxf,
        .tran => time.Tran,
        .four => time.Four,
        .fft => time.Fft,
        .trannoise => time.Trannoise,
        .envelope => time.Envelope,
        .matex => time.Matex,
        .pss => time.Pss,
        .pac => time.Pac,
        .pxf => time.Pxf,
        .pnoise => time.Pnoise,
        .ptdnoise => time.Ptdnoise,
        .qpss => time.Qpss,
        .hb => time.Hb,
        .hbac => time.Hbac,
        .hbxf => time.Hbxf,
        .hbnoise => time.Hbnoise,
        .hblin => time.Hblin,
        .phasenoise => time.Phasenoise,
        .step => runs.Step,
        .data => runs.Data,
        .wcd => runs.Wcd,
        .variation => runs.Variation,
        .meas => meas.Meas,
        .slew => meas.Slew,
        .setup => meas.Setup,
        .hold => meas.Hold,
        .edge => meas.EdgeCheck,
        .irdrop => meas.Irdrop,
        .levels => meas.Levels,
        .dout => meas.Dout,
        .biaschk => meas.Biaschk,
        .stim => meas.Stim,
        .stimdata => meas.Stimdata,
        .mosra => runs.Mosra,
        .appendmodel => runs.Appendmodel,
        .sample => runs.Sample,
    };
}
