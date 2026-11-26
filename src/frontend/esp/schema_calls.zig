//! Waves, ranges and behavioural forms of the ESPice language's schema: one struct per
//! statement or call, its fields its keys. In: nothing. Out: types
//! schema.zig's `SpecOf` and the other schema files name.
//! Cites: docs/using/language.md (the statements' signatures).
//!
//! Contents:
//! - `Wave`, `slot`, `Pulse`, `pos`, `Sin`, `Exp`, `Pwl`, `Sffm`,
//!   `rules`, `Am`, `RangeCall`, `Lin2`, `Geo`, `Form`, `Laplace`,
//!   `Pole`, `Table`, `DelayForm`

const schema = @import("schema.zig");
const Quantity = schema.Quantity;
const Real = schema.Real;
const Int = schema.Int;
const Expr = schema.Expr;
const Behav = schema.Behav;
const SourceValue = schema.SourceValue;
const List = schema.List;
const Pair = schema.Pair;
const unbounded = schema.unbounded;
const Slot = schema.Slot;
const Time = schema.Time;
const Freq = schema.Freq;
const Vout = schema.Vout;

// ---- waves, ranges, behavioural forms ----

/// A source's wave: the call's name picks the member.
pub const Wave = union(enum) {
    pulse: Pulse,
    sin: Sin,
    exp: Exp,
    pwl: Pwl,
    sffm: Sffm,
    am: Am,
    pub const slot: Slot = .calls;
};

/// `pulse(v1, v2, td=, tr=, tf=, pw=, per=, phase=)`.
pub const Pulse = struct {
    v1: SourceValue,
    v2: SourceValue,
    td: ?Time,
    tr: ?Time,
    tf: ?Time,
    pw: ?Time,
    per: ?Time,
    phase: ?Quantity(.angle),
    pub const pos = .{ "v1", "v2" };
};

/// `sin(vo, va, freq=, td=, theta=, phase=)`.
pub const Sin = struct {
    vo: SourceValue,
    va: SourceValue,
    freq: ?Freq,
    td: ?Time,
    theta: ?Real,
    phase: ?Quantity(.angle),
    pub const pos = .{ "vo", "va" };
};

/// `exp(v1, v2, td1=, tau1=, td2=, tau2=)`.
pub const Exp = struct {
    v1: SourceValue,
    v2: SourceValue,
    td1: ?Time,
    tau1: ?Time,
    td2: ?Time,
    tau2: ?Time,
    pub const pos = .{ "v1", "v2" };
};

/// `pwl(points=[(t1, v1), (t2, v2)], r=, td=)`.
pub const Pwl = struct {
    points: List(Pair(Time, SourceValue), 1, unbounded),
    r: ?Time,
    td: ?Time,
};

/// `sffm(vo, va, fm=, mdi=, fc=, td=, phasem=, phasec=)`.
pub const Sffm = struct {
    vo: SourceValue,
    va: SourceValue,
    fm: ?Freq,
    mdi: ?Real,
    fc: ?Freq,
    td: ?Time,
    phasem: ?Quantity(.angle),
    phasec: ?Quantity(.angle),
    pub const pos = .{ "vo", "va" };
    pub const rules = .{.{ .requires, .{ "mdi", "fc", "td", "phasem", "phasec" }, "fm" }};
};

/// `am(va, vo, fm=, fc=, td=, phasec=, phasem=, off=)`.
pub const Am = struct {
    va: SourceValue,
    vo: Real,
    fm: ?Freq,
    fc: ?Freq,
    td: ?Time,
    phasec: ?Quantity(.angle),
    phasem: ?Quantity(.angle),
    off: ?SourceValue,
    pub const pos = .{ "va", "vo" };
};

/// A range written as a call.
pub const RangeCall = union(enum) {
    lin: Lin2,
    dec: Geo,
    oct: Geo,
    pub const slot: Slot = .calls;
};

/// `lin(start, stop, step=s)` or `lin(start, stop, n=k)`.
pub const Lin2 = struct {
    start: Expr,
    stop: Expr,
    step: ?Expr,
    n: ?Int,
    pub const pos = .{ "start", "stop" };
    pub const rules = .{.{ .one_of, .{ "step", "n" } }};
};

/// `dec(start, stop, n=k)`, `oct(start, stop, n=k)`.
pub const Geo = struct {
    start: Expr,
    stop: Expr,
    n: Int,
    pub const pos = .{ "start", "stop" };
};

/// The forms that stand alone as a behavioural source's value.
pub const Form = union(enum) {
    laplace: Laplace,
    pole: Pole,
    table: Table,
    delay: DelayForm,
    pub const slot: Slot = .calls;
};

/// `laplace(v(a,b), num=[...], den=[...])`.
pub const Laplace = struct {
    ctl: Vout,
    num: List(Expr, 1, unbounded),
    den: List(Expr, 1, unbounded),
    pub const pos = .{"ctl"};
};

/// `pole(v(a,b), gain, zeros=[(alpha, f), ...], poles=[...])`.
pub const Pole = struct {
    ctl: Vout,
    gain: Expr,
    zeros: ?List(Pair(Expr, Expr), 0, unbounded),
    poles: ?List(Pair(Expr, Expr), 0, unbounded),
    pub const pos = .{ "ctl", "gain" };
};

/// `table(expr, points=[(x1, y1), (x2, y2)])`.
pub const Table = struct {
    x: Behav,
    points: List(Pair(Expr, Expr), 1, unbounded),
    pub const pos = .{"x"};
};

/// `delay(v(a,b), td=)`.
pub const DelayForm = struct {
    ctl: Vout,
    td: Time,
    pub const pos = .{"ctl"};
};
