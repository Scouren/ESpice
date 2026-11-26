//! Measurements and checks of the ESPice language's schema: one struct per
//! statement or call, its fields its keys. In: nothing. Out: types
//! schema.zig's `SpecOf` and the other schema files name.
//! Cites: docs/using/language.md (the statements' signatures).
//!
//! Contents:
//! - `MeasKind`, `Meas`, `pos`, `rules`, `MeasFn`, `slot`, `Cross`,
//!   `CrossOrAt`, `Delay`, `WhenCall`, `FindAt`, `Window`, `Err`,
//!   `FftFig`, `Jitter`, `Margin`, `At`, `Slew`, `Setup`, `Hold`,
//!   `EdgeCheck`, `Irdrop`, `Levels`, `Dout`, `Biaschk`, `Stim`,
//!   `Stimdata`

const schema = @import("schema.zig");
const Real = schema.Real;
const Int = schema.Int;
const Expr = schema.Expr;
const MeasVal = schema.MeasVal;
const Lit = schema.Lit;
const LitInt = schema.LitInt;
const Threshold = schema.Threshold;
const Flag = schema.Flag;
const String = schema.String;
const Name = schema.Name;
const Node = schema.Node;
const List = schema.List;
const Pair = schema.Pair;
const Either = schema.Either;
const Open = schema.Open;
const unbounded = schema.unbounded;
const Slot = schema.Slot;
const Time = schema.Time;
const Volt = schema.Volt;
const Edge = schema.Edge;
const NodeOrProbe = schema.NodeOrProbe;
const Signal = schema.Signal;
const EventCount = schema.EventCount;

// ---- measurements ----

/// The result a measurement reads.
pub const MeasKind = enum(u8) { tran, ac, dc, op, sp, fft, trannoise, dcmatch, acmatch, lstb, phasenoise, ptdnoise, tran_cont, ac_cont, dc_cont };

/// `.meas kind name = call-or-arithmetic [goal=] [goal_bound=] [weight=]
/// [minval=]`.
pub const Meas = struct {
    kind: MeasKind,
    def: Open(Name, Either(MeasFn, MeasVal), 1, 1),
    goal: ?MeasVal,
    goal_bound: ?enum(u8) { equal, below, above },
    weight: ?Real,
    minval: ?MeasVal,
    pub const pos = .{"kind"};
    pub const rules = .{.{ .requires, "goal_bound", "goal" }};
};

/// The measurement functions: the call's name picks the member.
pub const MeasFn = union(enum) {
    cross: Cross,
    delay: Delay,
    find: FindAt,
    deriv: FindAt,
    avg: Window,
    rms: Window,
    integ: Window,
    min: Window,
    max: Window,
    pp: Window,
    min_at: Window,
    max_at: Window,
    err: Err,
    err1: Err,
    err2: Err,
    err3: Err,
    thd: FftFig,
    snr: FftFig,
    sndr: FftFig,
    enob: FftFig,
    sfdr: FftFig,
    em_avg: Window,
    jitter: Jitter,
    gain_margin: Margin,
    phase_margin: Margin,
    phase_crossover_freq: Margin,
    unity_gain_freq: Margin,
    loop_gain_minifreq: Margin,
    pub const slot: Slot = .calls;
};

/// `cross(sig, level, rise=|fall=|cross=, td=, from=, to=)`.
pub const Cross = struct {
    sig: Signal,
    level: Signal,
    rise: ?EventCount,
    fall: ?EventCount,
    cross: ?EventCount,
    td: ?MeasVal,
    from: ?MeasVal,
    to: ?MeasVal,
    pub const pos = .{ "sig", "level" };
    pub const rules = .{.{ .at_most_one, .{ "rise", "fall", "cross" } }};
};

/// One side of a `delay`: a crossing, or the point `at(x)`.
pub const CrossOrAt = union(enum) {
    cross: Cross,
    at: At,
    pub const slot: Slot = .calls;
};

/// `delay(target, trigger, [gated])`: the time from the trigger to the
/// target; `gated` counts the target's events only after the trigger.
pub const Delay = struct {
    target: CrossOrAt,
    trigger: CrossOrAt,
    gated: Flag,
    pub const pos = .{ "target", "trigger" };
};

/// The crossing a `when=` names.
pub const WhenCall = union(enum) {
    cross: Cross,
    pub const slot: Slot = .calls;
};

/// `find(sig, at=x)`, `find(sig, when=cross(...))`, `find(column)`;
/// `deriv` the same.
pub const FindAt = struct {
    sig: Signal,
    at: ?MeasVal,
    when: ?WhenCall,
    pub const pos = .{"sig"};
    pub const rules = .{.{ .excludes, "at", "when" }};
};

/// `avg rms integ min max pp min_at max_at em_avg (sig, from=, to=)`.
pub const Window = struct {
    sig: Signal,
    from: ?MeasVal,
    to: ?MeasVal,
    pub const pos = .{"sig"};
};

/// `err err1 err2 err3 (a, b, from=, to=, ymin=, ymax=)`.
pub const Err = struct {
    a: Signal,
    b: Signal,
    from: ?MeasVal,
    to: ?MeasVal,
    ymin: ?MeasVal,
    ymax: ?MeasVal,
    pub const pos = .{ "a", "b" };
};

/// `thd snr sndr enob sfdr (sig, nbharm=, minfreq=, maxfreq=, binsiz=)`.
pub const FftFig = struct {
    sig: Signal,
    nbharm: ?Int,
    minfreq: ?MeasVal,
    maxfreq: ?MeasVal,
    binsiz: ?Int,
    pub const pos = .{"sig"};
};

/// `jitter(sig, level, rise=|fall=|cross=, td=)`.
pub const Jitter = struct {
    sig: Signal,
    level: MeasVal,
    rise: ?EventCount,
    fall: ?EventCount,
    cross: ?EventCount,
    td: ?MeasVal,
    pub const pos = .{ "sig", "level" };
    pub const rules = .{.{ .at_most_one, .{ "rise", "fall", "cross" } }};
};

/// The loop-gain margins take no argument.
pub const Margin = struct {};

/// `at(x)`: a point, in a `delay`.
pub const At = struct {
    x: MeasVal,
    pub const pos = .{"x"};
};

// ---- checks ----

/// `.slew edge=rise|fall|both min= max= nodes=[...] [hi= lo= hi_th= lo_th=]`.
pub const Slew = struct {
    edge: enum(u8) { rise, fall, both },
    min: Time,
    max: Time,
    nodes: List(NodeOrProbe, 1, unbounded),
    hi: ?Volt,
    lo: ?Volt,
    hi_th: ?Threshold,
    lo_th: ?Threshold,
    pub const rules = .{.{ .together, .{ "hi", "lo", "hi_th", "lo_th" } }};
};

/// `.setup ref= ref_edge= limit= edge= nodes=[...] [hi= lo= hi_th= lo_th=]`.
pub const Setup = struct {
    ref: NodeOrProbe,
    ref_edge: Edge,
    limit: Time,
    edge: Edge,
    nodes: List(NodeOrProbe, 1, unbounded),
    hi: ?Volt,
    lo: ?Volt,
    hi_th: ?Threshold,
    lo_th: ?Threshold,
    pub const rules = .{.{ .together, .{ "hi", "lo", "hi_th", "lo_th" } }};
};

/// `.hold`: the keys of `.setup`.
pub const Hold = Setup;

/// `.edge ref= ref_edge= min= max= edge= nodes=[...] [hi= lo= hi_th= lo_th=]`.
pub const EdgeCheck = struct {
    ref: NodeOrProbe,
    ref_edge: Edge,
    min: Time,
    max: Time,
    edge: Edge,
    nodes: List(NodeOrProbe, 1, unbounded),
    hi: ?Volt,
    lo: ?Volt,
    hi_th: ?Threshold,
    lo_th: ?Threshold,
    pub const rules = .{.{ .together, .{ "hi", "lo", "hi_th", "lo_th" } }};
};

/// `.irdrop level= duration= nodes=[...]`.
pub const Irdrop = struct {
    level: Volt,
    duration: Time,
    nodes: List(NodeOrProbe, 1, unbounded),
};

/// `.levels hi= lo= hi_th= lo_th=`: the thresholds of the checks with
/// none of their own.
pub const Levels = struct {
    hi: Volt,
    lo: Volt,
    hi_th: Threshold,
    lo_th: Threshold,
};

/// `.dout nodes=[...] [vth= | vlo= vhi=] states=[(t, "10"), ...]`.
pub const Dout = struct {
    nodes: List(NodeOrProbe, 1, unbounded),
    vth: ?Volt,
    vlo: ?Volt,
    vhi: ?Volt,
    states: List(Pair(Time, String), 1, unbounded),
    pub const rules = .{ .{ .excludes, "vth", .{ "vlo", "vhi" } }, .{ .together, .{ "vlo", "vhi" } } };
};

/// `.biaschk expr [max= min= tstart= tstop=]`.
pub const Biaschk = struct {
    expr: Signal,
    max: ?Expr,
    min: ?Expr,
    tstart: ?Time,
    tstop: ?Time,
    pub const pos = .{"expr"};
};

/// `.stim signal= [name= p= n= kind= file= from= to= npoints= | times=]`:
/// writes one transient signal as a PWL source.
pub const Stim = struct {
    signal: Signal,
    name: ?Name,
    p: ?Node,
    n: ?Node,
    kind: ?enum(u8) { voltage, current },
    file: ?String,
    from: ?Lit(.time),
    to: ?Lit(.time),
    npoints: ?LitInt,
    times: ?List(Lit(.time), 1, unbounded),
    pub const rules = .{.{ .excludes, "times", .{ "from", "to", "npoints" } }};
};

/// `.stimdata table= column=signal... [file= from= to= npoints= | times=]
/// [indepout]`: writes transient signals as a `.data` table.
pub const Stimdata = struct {
    table: Name,
    columns: Open(Name, Signal, 1, unbounded),
    file: ?String,
    from: ?Lit(.time),
    to: ?Lit(.time),
    npoints: ?LitInt,
    times: ?List(Lit(.time), 1, unbounded),
    indepout: Flag,
    pub const rules = .{.{ .excludes, "times", .{ "from", "to", "npoints" } }};
};
