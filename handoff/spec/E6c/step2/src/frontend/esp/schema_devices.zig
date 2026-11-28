//! The instance settings of the ESPice language's schema: one struct per
//! primitive (a master that needs no model), its fields the keys the
//! language types, requires or rules; and one struct for every other
//! master. In: nothing. Out: types the generic filler reads an instance's
//! settings into. A key no field names goes to the struct's open field
//! and is checked against the device when the circuit is built.
//! Cites: docs/using/language.md "Instances", "Primitives", "Sources",
//! "Behavioural sources" (`r`, `c`, `l`, `k`, `gain`, `gm`, `z0` and each
//! `probe` are required; a `tline` takes exactly one of `td` and `f`,
//! `nl` needs `f`; `acphase` needs `ac`; `z0`, `hblin_h` and `hblin_s`
//! need `port`; a `bsource` takes exactly one of `v` and `i`).
//!
//! Contents:
//! - `pub const Primitive = enum(u8)`
//! - `pub const Rest`, `pub const Disto`, `pub const Behavioural`
//! - `pub const Resistor`, `Capacitor`, `Inductor`, `Mutual`, `Vsource`,
//!   `Isource`, `Vcvs`, `Vccs`, `Cccs`, `Ccvs`, `Bsource`, `Tline`, `Modelled`
//! - `pub fn SpecOf(comptime p: Primitive) type`

const std = @import("std");
const schema = @import("schema.zig");
const calls = @import("schema_calls.zig");
const assert = std.debug.assert;
const Quantity = schema.Quantity;
const Real = schema.Real;
const Int = schema.Int;
const Expr = schema.Expr;
const Behav = schema.Behav;
const Flag = schema.Flag;
const String = schema.String;
const Name = schema.Name;
const List = schema.List;
const Pair = schema.Pair;
const Either = schema.Either;
const Open = schema.Open;
const Ref = schema.Ref;
const unbounded = schema.unbounded;
const Time = schema.Time;
const Freq = schema.Freq;
const Volt = schema.Volt;
const Ohms = schema.Ohms;
const Vsrc = schema.Vsrc;

/// The masters that need no model, by their lower-case name; `modelled`
/// is every other master (a model, a subcircuit, a module) and is never
/// matched by name.
pub const Primitive = enum(u8) { resistor, capacitor, inductor, mutual, vsource, isource, vcvs, vccs, cccs, ccvs, bsource, tline, modelled };

/// The settings no field names: the device's own parameters.
pub const Rest = Open(Name, Expr, 0, unbounded);
/// A `.disto` drive tone: a magnitude, or `(magnitude, phase)`.
pub const Disto = Either(Pair(Real, Real), Real);
/// A behavioural source's value: a stand-alone form, or an expression
/// that may read the circuit.
pub const Behavioural = Either(calls.Form, Behav);

/// `name (p n) resistor r= ...`.
pub const Resistor = struct {
    r: Ohms,
    rest: Rest,
};

/// `name (p n) capacitor c= [ic=] ...`.
pub const Capacitor = struct {
    c: Quantity(.capacitance),
    ic: ?Volt,
    rest: Rest,
};

/// `name (p n) inductor l= [ic=] ...`.
pub const Inductor = struct {
    l: Quantity(.inductance),
    ic: ?Quantity(.current),
    rest: Rest,
};

/// `name () mutual k= inductors=[L1, L2]`.
pub const Mutual = struct {
    k: Real,
    inductors: List(Ref(.instance), 2, unbounded),
    rest: Rest,
};

/// `name (p n) vsource [dc=] [wave=] [ac=] [acphase=] [port= z0=] ...`.
pub const Vsource = struct {
    dc: ?Volt,
    wave: ?calls.Wave,
    ac: ?Volt,
    acphase: ?Quantity(.angle),
    port: ?Int,
    z0: ?Ohms,
    distof1: ?Disto,
    distof2: ?Disto,
    hblin_h: ?Int,
    hblin_s: ?Int,
    rest: Rest,
    pub const rules = .{ .{ .requires, "acphase", "ac" }, .{ .requires, .{ "z0", "hblin_h", "hblin_s" }, "port" } };
};

/// `name (p n) isource [dc=] [wave=] [ac=] [acphase=] ...`.
pub const Isource = struct {
    dc: ?Quantity(.current),
    wave: ?calls.Wave,
    ac: ?Quantity(.current),
    acphase: ?Quantity(.angle),
    distof1: ?Disto,
    distof2: ?Disto,
    rest: Rest,
    pub const rules = .{.{ .requires, "acphase", "ac" }};
};

/// `name (p n cp cn) vcvs gain=`.
pub const Vcvs = struct {
    gain: Real,
    rest: Rest,
};

/// `name (p n cp cn) vccs gm=`.
pub const Vccs = struct {
    gm: Quantity(.conductance),
    rest: Rest,
};

/// `name (p n) cccs gain= probe=`.
pub const Cccs = struct {
    gain: Real,
    probe: Vsrc,
    rest: Rest,
};

/// `name (p n) ccvs r= probe=`.
pub const Ccvs = struct {
    r: Ohms,
    probe: Vsrc,
    rest: Rest,
};

/// `name (p n) bsource v=|i= ...`.
pub const Bsource = struct {
    v: ?Behavioural,
    i: ?Behavioural,
    rest: Rest,
    pub const rules = .{.{ .one_of, .{ "v", "i" } }};
};

/// `name (a1 b1 a2 b2) tline z0= td=|f= [nl=]`.
pub const Tline = struct {
    z0: Ohms,
    td: ?Time,
    f: ?Freq,
    nl: ?Real,
    rest: Rest,
    pub const rules = .{ .{ .one_of, .{ "td", "f" } }, .{ .requires, "nl", "f" } };
};

/// Every other master: its instance parameters, a string where the
/// device takes one, and the flag `off`.
pub const Modelled = struct {
    off: Flag,
    params: Open(Name, Either(String, Expr), 0, unbounded),
};

comptime {
    assert(@sizeOf(Primitive) == 1);
    assert(@typeInfo(Primitive).@"enum".field_names.len == 13);
}

/// The struct an instance's settings are read into, by its master. A
/// primitive with no prong here does not compile.
pub fn SpecOf(comptime p: Primitive) type {
    return switch (p) {
        .resistor => Resistor,
        .capacitor => Capacitor,
        .inductor => Inductor,
        .mutual => Mutual,
        .vsource => Vsource,
        .isource => Isource,
        .vcvs => Vcvs,
        .vccs => Vccs,
        .cccs => Cccs,
        .ccvs => Ccvs,
        .bsource => Bsource,
        .tline => Tline,
        .modelled => Modelled,
    };
}
