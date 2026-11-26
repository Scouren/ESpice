//! Transient, periodic steady-state and harmonic-balance analyses of the ESPice language's schema: one struct per
//! statement or call, its fields its keys. In: nothing. Out: types
//! schema.zig's `SpecOf` and the other schema files name.
//! Cites: docs/using/language.md (the statements' signatures).
//!
//! Contents:
//! - `Tran`, `Four`, `Fft`, `Trannoise`, `rules`, `Envelope`, `Matex`,
//!   `Pss`, `Pac`, `Pxf`, `Pnoise`, `Ptdnoise`, `Qpss`, `Hb`, `Hbac`,
//!   `Hbxf`, `Hbnoise`, `Hblin`, `Phasenoise`

const schema = @import("schema.zig");
const runs = @import("schema_runs.zig");
const Sweep = runs.Sweep;
const Real = schema.Real;
const Int = schema.Int;
const Flag = schema.Flag;
const String = schema.String;
const List = schema.List;
const Either = schema.Either;
const unbounded = schema.unbounded;
const Time = schema.Time;
const Freq = schema.Freq;
const Vout = schema.Vout;
const One = schema.One;
const Grid = schema.Grid;
const GridNL = schema.GridNL;
const Times = schema.Times;
const Src = schema.Src;

// ---- transient ----

/// `.tran stop= step= [start=] [maxstep=] [uic]`.
pub const Tran = struct {
    stop: Time,
    step: Time,
    start: ?Time,
    maxstep: ?Time,
    uic: Flag,
    sweep: ?Sweep,
};

/// `.four out= f0= [nharm=]`.
pub const Four = struct {
    out: Vout,
    f0: Freq,
    nharm: ?Int,
    sweep: ?Sweep,
};

/// `.fft out= [start= stop= np= format= window= alfa=]`.
pub const Fft = struct {
    out: Vout,
    start: ?Time,
    stop: ?Time,
    np: ?Int,
    format: ?enum(u8) { norm, unorm },
    window: ?enum(u8) { rect, bart, hann, hamm, black, harris, gauss, kaiser },
    alfa: ?Real,
    sweep: ?Sweep,
};

/// `.trannoise stop= step=`, or `.trannoise out= [method= seed= samples=
/// fmin= fmax= scale= time=]` on the deck's `.tran`.
pub const Trannoise = struct {
    stop: ?Time,
    step: ?Time,
    out: ?Vout,
    method: ?enum(u8) { mc, sde },
    seed: ?Int,
    samples: ?Int,
    fmin: ?Freq,
    fmax: ?Freq,
    scale: ?Real,
    time: ?Either(enum(u8) { all }, Time),
    sweep: ?Sweep,
    pub const rules = .{
        .{ .one_of, .{ "out", "stop" } },
        .{ .together, .{ "stop", "step" } },
        .{ .requires, .{ "method", "seed", "samples", "fmin", "fmax", "scale", "time" }, "out" },
    };
};

/// `.envelope period= stop=`.
pub const Envelope = struct {
    period: Time,
    stop: Time,
    sweep: ?Sweep,
};

/// `.matex stop= step=`.
pub const Matex = struct {
    stop: Time,
    step: Time,
    sweep: ?Sweep,
};

// ---- periodic steady state ----

/// `.pss f0= [points=] [osc=] [settle=]`, or with `tstab=` ngspice's
/// oscillator form, which needs `osc points harmonics sciter steadycoeff`.
pub const Pss = struct {
    f0: Freq,
    points: ?Int,
    osc: ?One,
    settle: ?Int,
    tstab: ?Time,
    harmonics: ?Int,
    sciter: ?Int,
    steadycoeff: ?Real,
    uic: Flag,
    sweep: ?Sweep,
    pub const rules = .{
        .{ .requires, "settle", "osc" },
        .{ .requires, "tstab", .{ "osc", "points", "harmonics", "sciter", "steadycoeff" } },
        .{ .excludes, "tstab", "settle" },
        .{ .requires, .{ "harmonics", "sciter", "steadycoeff", "uic" }, "tstab" },
    };
};

/// `.pac f0= freq=`.
pub const Pac = struct {
    f0: Freq,
    freq: Grid,
    sweep: ?Sweep,
};

/// `.pxf [out=] f0= freq=`.
pub const Pxf = struct {
    out: ?One,
    f0: Freq,
    freq: Grid,
    sweep: ?Sweep,
};

/// `.pnoise out= src= freq= f0= [sidebands=]`.
pub const Pnoise = struct {
    out: Vout,
    src: Src,
    freq: Grid,
    f0: Freq,
    sidebands: ?Int,
    sweep: ?Sweep,
};

/// `.ptdnoise out= time= [tdelta=] freq=`: `time` is a time or a range.
pub const Ptdnoise = struct {
    out: Vout,
    time: Either(Times, Time),
    tdelta: ?Time,
    freq: Grid,
    sweep: ?Sweep,
};

/// `.qpss f1= f2= [nharms=[k1, k2]]`.
pub const Qpss = struct {
    f1: Freq,
    f2: Freq,
    nharms: ?List(Int, 1, 2),
    sweep: ?Sweep,
};

// ---- harmonic balance ----

/// `.hb f0= [harmonics=] [osc=]`, or `.hb tones=[...] [nharms=[...]]
/// [intmodmax= subharms= ss_tone=]`.
pub const Hb = struct {
    f0: ?Freq,
    harmonics: ?Int,
    osc: ?One,
    tones: ?List(Freq, 1, unbounded),
    nharms: ?List(Int, 1, unbounded),
    intmodmax: ?Int,
    subharms: ?Int,
    ss_tone: ?Int,
    sweep: ?Sweep,
    pub const rules = .{
        .{ .one_of, .{ "tones", "f0" } },
        .{ .excludes, "tones", .{ "harmonics", "osc" } },
        .{ .requires, .{ "nharms", "intmodmax", "subharms", "ss_tone" }, "tones" },
        .{ .requires_any, "tones", .{ "nharms", "intmodmax" } },
    };
};

/// `.hbac freq= [f0=] [harmonics=]`.
pub const Hbac = struct {
    freq: GridNL,
    f0: ?Freq,
    harmonics: ?Int,
    sweep: ?Sweep,
    pub const rules = .{.{ .requires, "harmonics", "f0" }};
};

/// `.hbxf out= freq= [f0=] [harmonics=]`.
pub const Hbxf = struct {
    out: One,
    freq: GridNL,
    f0: ?Freq,
    harmonics: ?Int,
    sweep: ?Sweep,
    pub const rules = .{.{ .requires, "harmonics", "f0" }};
};

/// `.hbnoise out= [src=] freq= [f0=] [harmonics=] [sidebands=]`.
pub const Hbnoise = struct {
    out: Vout,
    src: ?Src,
    freq: GridNL,
    f0: ?Freq,
    harmonics: ?Int,
    sidebands: ?Int,
    sweep: ?Sweep,
    pub const rules = .{ .{ .requires, "harmonics", "f0" }, .{ .requires, "sidebands", "harmonics" } };
};

/// `.hblin freq= [noisecalc] [filename=] [dataformat=]`.
pub const Hblin = struct {
    freq: Grid,
    noisecalc: Flag,
    filename: ?String,
    dataformat: ?enum(u8) { ri, ma, db },
    sweep: ?Sweep,
};

/// `.phasenoise out= freq= [f0=] [harmonics=] [method=] [carrierindex=]`.
pub const Phasenoise = struct {
    out: One,
    freq: GridNL,
    f0: ?Freq,
    harmonics: ?Int,
    method: ?enum(u8) { nlp, pac, bpn },
    carrierindex: ?Int,
    sweep: ?Sweep,
    pub const rules = .{.{ .requires, "harmonics", "f0" }};
};
