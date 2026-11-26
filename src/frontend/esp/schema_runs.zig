//! Sweeps and runs, statistics and reliability of the ESPice language's schema: one struct per
//! statement or call, its fields its keys. In: nothing. Out: types
//! schema.zig's `SpecOf` and the other schema files name.
//! Cites: docs/using/language.md (the statements' signatures).
//!
//! Contents:
//! - `Step`, `Data`, `pos`, `Wcd`, `BoundCall`, `slot`, `Bound`, `Sweep`,
//!   `SweepAxis`, `SweepData`, `Monte`, `rules`, `SweepOptimize`,
//!   `OptimizeCall`, `Optimize`, `Variation`, `TolCall`, `Tol`,
//!   `DistCall`, `Dist`, `Mosra`, `Appendmodel`, `Sample`

const schema = @import("schema.zig");
const Value = schema.Value;
const Real = schema.Real;
const Int = schema.Int;
const Expr = schema.Expr;
const LitInt = schema.LitInt;
const Name = schema.Name;
const Ref = schema.Ref;
const List = schema.List;
const Tuple = schema.Tuple;
const Pair = schema.Pair;
const Either = schema.Either;
const Open = schema.Open;
const unbounded = schema.unbounded;
const Slot = schema.Slot;
const Time = schema.Time;
const Freq = schema.Freq;
const Volt = schema.Volt;
const Axis = schema.Axis;
const StepAxis = schema.StepAxis;
const Mod = schema.Mod;

// ---- sweeps and runs ----

/// `.step target=range`: one target.
pub const Step = struct {
    axis: Open(Ref(.sweepable), StepAxis, 1, 1),
};

/// `.data name (p1, p2) rows=[(v11, v12), (v21, v22)]`.
pub const Data = struct {
    name: Name,
    columns: Tuple(Name, 1, unbounded),
    rows: List(Tuple(Expr, 1, unbounded), 1, unbounded),
    pub const pos = .{ "name", "columns" };
};

/// `.wcd measure=ge(bound) ... [maxiter=] [tol=] [top=]`.
pub const Wcd = struct {
    bounds: Open(Ref(.meas), BoundCall, 1, unbounded),
    maxiter: ?Int,
    tol: ?Real,
    top: ?Int,
};

/// A `.wcd` bound: the relation is the call's name.
pub const BoundCall = union(enum) {
    ge: Bound,
    gt: Bound,
    le: Bound,
    lt: Bound,
    pub const slot: Slot = .calls;
};

/// The one argument of a `.wcd` bound.
pub const Bound = struct {
    x: Expr,
    pub const pos = .{"x"};
};

/// The `sweep=` key of an analysis: one run per point, row or trial.
pub const Sweep = union(enum) {
    axis: SweepAxis,
    data: SweepData,
    monte: Monte,
    optimize: SweepOptimize,
    pub const slot: Slot = .calls;
};

/// `sweep=axis(target, range)`.
pub const SweepAxis = struct {
    target: Ref(.sweepable),
    range: Axis,
    pub const pos = .{ "target", "range" };
};

/// `sweep=data(name)`.
pub const SweepData = struct {
    name: Ref(.data),
    pub const pos = .{"name"};
};

/// `sweep=monte(n, first=)`, `monte(runs=[10, (20, 30)])`,
/// `monte(n, sigma_scale=[...], fail=expr)`.
pub const Monte = struct {
    n: ?Int,
    first: ?Int,
    runs: ?List(Either(Pair(LitInt, LitInt), LitInt), 1, unbounded),
    sigma_scale: ?List(Real, 1, unbounded),
    fail: ?Expr,
    pub const pos = .{"n"};
    pub const rules = .{
        .{ .one_of, .{ "n", "runs" } },
        .{ .requires, "first", "n" },
        .{ .excludes, "runs", .{ "first", "sigma_scale", "fail" } },
        .{ .together, .{ "sigma_scale", "fail" } },
    };
};

/// `sweep=optimize(name, results=[m1, m2], model=optmod)`.
pub const SweepOptimize = struct {
    name: Name,
    results: List(Ref(.meas), 1, unbounded),
    model: Mod,
    pub const pos = .{"name"};
};

/// A `.param` value that declares an optimized parameter.
pub const OptimizeCall = union(enum) {
    optimize: Optimize,
    pub const slot: Slot = .calls;
};

/// `optimize(name, init, lo=, hi=, [step=], [grid=])`.
pub const Optimize = struct {
    name: Name,
    init: Expr,
    lo: Expr,
    hi: Expr,
    step: ?Expr,
    grid: ?Expr,
    pub const pos = .{ "name", "init" };
};

// ---- statistics ----

/// `.variation global|local|element target sigma=value...`: `target` is
/// a model's name, or an element kind for `element`.
pub const Variation = struct {
    part: enum(u8) { global, local, element },
    target: Name,
    sigmas: Open(Name, Expr, 1, unbounded),
    pub const pos = .{ "part", "target" };
};

/// A model value with a Monte Carlo tolerance.
pub const TolCall = union(enum) {
    tol: Tol,
    pub const slot: Slot = .calls;
};

/// `tol(value, lot=gauss(5%), dev=unif(2%))`.
pub const Tol = struct {
    value: Expr,
    lot: ?DistCall,
    dev: ?DistCall,
    pub const pos = .{"value"};
};

/// A tolerance's distribution: the call's name.
pub const DistCall = union(enum) {
    gauss: Dist,
    unif: Dist,
    limit: Dist,
    pub const slot: Slot = .calls;
};

/// The one argument of a distribution: a number, relative with `%`.
pub const Dist = struct {
    x: Value(.{ .pct = true, .literal = true }),
    pub const pos = .{"x"};
};

// ---- reliability ----

/// `.mosra reltotaltime= [...]`.
pub const Mosra = struct {
    reltotaltime: Time,
    relstarttime: ?Time,
    relstep: ?Time,
    simmode: ?enum(u8) { aged, degradation },
    relmode: ?enum(u8) { both, hci, bti },
    agingstart: ?Time,
    agingstop: ?Time,
    hcithreshold: ?Volt,
    nbtithreshold: ?Volt,
    degf: ?Volt,
};

/// `.appendmodel from= to= type=nmos|pmos`.
pub const Appendmodel = struct {
    from: Mod,
    to: Mod,
    type: enum(u8) { nmos, pmos },
};

/// `.sample fs= [maxfld=] [beta=]`.
pub const Sample = struct {
    fs: Freq,
    maxfld: ?Int,
    beta: ?Real,
};
