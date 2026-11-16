//! DC and small-signal analyses of the ESPice language's schema: one struct per
//! statement or call, its fields its keys. In: nothing. Out: types
//! schema.zig's `SpecOf` and the other schema files name.
//! Cites: docs/using/language.md (the statements' signatures).
//!
//! Contents:
//! - `Op`, `Dc`, `Tf`, `Sens`, `Dcmatch`, `Dcsens`, `Dcxf`, `Dcinc`,
//!   `Mc`, `Ac`, `Noise`, `Pz`, `rules`, `Disto`, `Sp`, `Lin`, `Net`,
//!   `Stb`, `Lstb`, `Acmatch`, `Acxf`

const schema = @import("schema.zig");
const runs = @import("schema_runs.zig");
const Sweep = runs.Sweep;
const Real = schema.Real;
const Int = schema.Int;
const Flag = schema.Flag;
const String = schema.String;
const Node = schema.Node;
const Ref = schema.Ref;
const List = schema.List;
const Open = schema.Open;
const unbounded = schema.unbounded;
const Time = schema.Time;
const Ohms = schema.Ohms;
const Vout = schema.Vout;
const Out = schema.Out;
const Grid = schema.Grid;
const GridNL = schema.GridNL;
const Axis = schema.Axis;
const Src = schema.Src;
const Vsrc = schema.Vsrc;

// ---- DC ----

/// `.op [at=[t1, t2]]`.
pub const Op = struct {
    at: ?List(Time, 1, unbounded),
    sweep: ?Sweep,
};

/// `.dc target=range [target2=range]`.
pub const Dc = struct {
    axes: Open(Ref(.sweepable), Axis, 0, 2),
    sweep: ?Sweep,
};

/// `.tf out= src=`.
pub const Tf = struct {
    out: Out,
    src: Src,
    sweep: ?Sweep,
};

/// `.sens out= [freq=]`.
pub const Sens = struct {
    out: Vout,
    freq: ?GridNL,
    sweep: ?Sweep,
};

/// `.dcmatch out=`.
pub const Dcmatch = struct {
    out: Vout,
    sweep: ?Sweep,
};

/// `.dcsens out=`.
pub const Dcsens = struct {
    out: Vout,
    sweep: ?Sweep,
};

/// `.dcxf out= [tf]`.
pub const Dcxf = struct {
    out: Out,
    tf: Flag,
    sweep: ?Sweep,
};

/// `.dcinc`.
pub const Dcinc = struct {
    sweep: ?Sweep,
};

/// `.mc trials= [sigma=]`.
pub const Mc = struct {
    trials: Int,
    sigma: ?Real,
    sweep: ?Sweep,
};

// ---- small signal ----

/// `.ac freq=`.
pub const Ac = struct {
    freq: Grid,
    sweep: ?Sweep,
};

/// `.noise out= [src=] freq= [contributions]`.
pub const Noise = struct {
    out: Vout,
    src: ?Src,
    freq: Grid,
    contributions: Flag,
    sweep: ?Sweep,
};

/// `.pz [in= out= drive= find=]`: the four keys come together.
pub const Pz = struct {
    in: ?Vout,
    out: ?Vout,
    drive: ?enum(u8) { voltage, current },
    find: ?enum(u8) { poles, zeros, both },
    sweep: ?Sweep,
    pub const rules = .{.{ .together, .{ "in", "out", "drive", "find" } }};
};

/// `.disto freq= [f2overf1=]`.
pub const Disto = struct {
    freq: GridNL,
    f2overf1: ?Real,
    sweep: ?Sweep,
};

/// `.sp freq= [noise]`.
pub const Sp = struct {
    freq: GridNL,
    noise: Flag,
    sweep: ?Sweep,
};

/// `.lin [noisecalc] [gdcalc] [format=] [filename=] [mixedmode2port=]`.
pub const Lin = struct {
    noisecalc: Flag,
    gdcalc: Flag,
    format: ?enum(u8) { touchstone },
    filename: ?String,
    mixedmode2port: ?enum(u8) { ss, sd, sc, ds, dd, dc, cs, cd, cc },
    sweep: ?Sweep,
};

/// `.net [out=] src= [rin=] [rout=]`.
pub const Net = struct {
    out: ?Out,
    src: Src,
    rin: ?Ohms,
    rout: ?Ohms,
    sweep: ?Sweep,
    pub const rules = .{.{ .requires, "rout", "out" }};
};

/// `.stb probe= freq=`.
pub const Stb = struct {
    probe: Vsrc,
    freq: GridNL,
    sweep: ?Sweep,
};

/// `.lstb vsource=` for a single loop, or `vp= vn= mode=diff|comm`.
pub const Lstb = struct {
    vsource: ?Vsrc,
    vp: ?Vsrc,
    vn: ?Vsrc,
    mode: ?enum(u8) { diff, comm },
    localgnd: ?Node,
    freq: ?GridNL,
    sweep: ?Sweep,
    pub const rules = .{ .{ .one_of, .{ "vsource", "vp" } }, .{ .together, .{ "vp", "vn", "mode" } } };
};

/// `.acmatch out=`.
pub const Acmatch = struct {
    out: Vout,
    sweep: ?Sweep,
};

/// `.acxf out= freq= [tf]`.
pub const Acxf = struct {
    out: Out,
    freq: GridNL,
    tf: Flag,
    sweep: ?Sweep,
};
