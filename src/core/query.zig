//! Resolved query descriptions: the contract between the frontend, which
//! fills them from analysis cards (keywords in frontend/Netlist.zig `cards`),
//! and the analysis drivers. A card in, one `Query` row out. This file owns
//! the tag (`Kind`) and the union (`Query`); each family of options structs
//! lives in `query/` and is re-exported here, so `core.query.X` names every
//! one. Node and branch fields are MNA rows; `validate.zig` checks the
//! numeric fields and row indices before a driver runs.
//! Cites: the ngspice sources and HSPICE manual sections each family file
//! names; include/espice.h (the `Kind` tag values are its C ABI).
//!
//! Contents:
//! - `pub const QueryId = enum(u32) { _ }`, `pub const invalid_query: QueryId`
//! - `pub const Kind = enum(u8)`, `Kind.transient(kind: Kind) bool`,
//!   `Kind.recordsPoints(kind: Kind) bool`, `Kind.measurable(kind: Kind) bool`,
//!   `Kind.streamsRows(kind: Kind) bool`
//! - `pub const Query = union(Kind)`, `Query.uic(job: Query) bool`,
//!   `Query.header(job: *const Query) *const Tolerances`,
//!   `Query.headerMut(job: *Query) *Tolerances`
//! - `pub const FreqSweep`, `pub const SweepKind` (`freq_sweep.zig`)
//! - small signal (`query/small_signal.zig`): `Port`, `Ac`, `Noise`,
//!   `NoiseSample`, `Sp`, `Stb`, `Lstb`, `XfSource`, `Dcxf`, `Acxf`, `Tf`, `Pz`, `Disto`
//! - DC (`query/dc.zig`): `Op`, `Dc`, `Dcinc`, `Mc`, `Temp`, `gridCount`
//! - mismatch (`query/sensitivity.zig`): `Variations`, `Dcmatch`, `Acmatch`, `Dcsens`, `Sens`
//! - periodic (`query/periodic.zig`): `Pss`, `Hb`, `Pac`, `Pnoise`, `HbLptv`,
//!   `Hblin`, `PhaseNoise`, `Qpss`
//! - time domain (`query/transient.zig`): `Method`, `Tran`, `PointOptions`,
//!   `TranNoise`, `Envelope`, `Matex`, `Four`, `Fft`
//! - labels (`query/card_names.zig`): `CardRef`, `CardNames`

const std = @import("std");
const freq_sweep = @import("freq_sweep.zig");
const Tolerances = @import("numerics.zig").Tolerances;
const small_signal = @import("query/small_signal.zig");
const dc = @import("query/dc.zig");
const sensitivity = @import("query/sensitivity.zig");
const periodic = @import("query/periodic.zig");
const transient = @import("query/transient.zig");
const card_names = @import("query/card_names.zig");

/// Dense id of a query within one session.
pub const QueryId = enum(u32) { _ };
/// Sentinel `QueryId` that names no query.
pub const invalid_query: QueryId = @fromBackingInt(std.math.maxInt(u32));

/// Re-exported so a query reads its sweep type from one place.
pub const FreqSweep = freq_sweep.FreqSweep;
/// Reachable by embedders only here: `espice.requests` exports `query`, not `numerics`.
pub const SweepKind = freq_sweep.SweepKind;

pub const Port = small_signal.Port;
pub const Ac = small_signal.Ac;
pub const Noise = small_signal.Noise;
pub const NoiseSample = small_signal.NoiseSample;
pub const Sp = small_signal.Sp;
pub const Stb = small_signal.Stb;
pub const Lstb = small_signal.Lstb;
pub const XfSource = small_signal.XfSource;
pub const Dcxf = small_signal.Dcxf;
pub const Acxf = small_signal.Acxf;
pub const Tf = small_signal.Tf;
pub const Pz = small_signal.Pz;
pub const Disto = small_signal.Disto;

pub const Op = dc.Op;
pub const Dc = dc.Dc;
pub const Dcinc = dc.Dcinc;
pub const Mc = dc.Mc;
pub const Temp = dc.Temp;
/// The point count of a linear start, stop, step grid; 0 for none.
pub const gridCount = dc.gridCount;

pub const Variations = sensitivity.Variations;
pub const Dcmatch = sensitivity.Dcmatch;
pub const Acmatch = sensitivity.Acmatch;
pub const Dcsens = sensitivity.Dcsens;
pub const Sens = sensitivity.Sens;

pub const Pss = periodic.Pss;
pub const Hb = periodic.Hb;
pub const Pac = periodic.Pac;
pub const Pnoise = periodic.Pnoise;
pub const HbLptv = periodic.HbLptv;
pub const Hblin = periodic.Hblin;
pub const PhaseNoise = periodic.PhaseNoise;
pub const Qpss = periodic.Qpss;

pub const Method = transient.Method;
pub const Tran = transient.Tran;
pub const PointOptions = transient.PointOptions;
pub const TranNoise = transient.TranNoise;
pub const Envelope = transient.Envelope;
pub const Matex = transient.Matex;
pub const Four = transient.Four;
pub const Fft = transient.Fft;

pub const CardRef = card_names.CardRef;
pub const CardNames = card_names.CardNames;

/// Tag of `Query`: one per analysis.
pub const Kind = enum(u8) {
    ac,
    dc,
    dcmatch,
    disto,
    envelope,
    four,
    hb,
    matex,
    mc,
    noise,
    op,
    pac,
    pnoise,
    pss,
    pxf,
    pz,
    qpss,
    sens,
    sp,
    stb,
    temp,
    tf,
    tran,
    tran_noise,
    // Appended after the alphabetical block: the tag values are the C ABI
    // (include/espice.h).
    hbac,
    hbnoise,
    hbxf,
    phasenoise,
    lstb,
    acxf,
    dcxf,
    dcinc,
    fft,
    acmatch,
    dcsens,
    hblin,

    /// Runs off a transient operating point (ngspice MODETRANOP) and starts
    /// its devices in `.ic` rather than `.dc` state.
    pub fn transient(kind: Kind) bool {
        return switch (kind) {
            .tran, .four, .fft, .tran_noise, .envelope, .matex, .pss, .pnoise, .pac, .pxf => true,
            // `.qpss` is a two-tone harmonic balance: static, as `.hb` is.
            .ac, .dc, .dcmatch, .disto, .hb, .mc, .noise, .op, .pz, .qpss, .sens, .sp, .stb, .temp, .tf, .hbac, .hbnoise, .hbxf, .phasenoise, .lstb, .acxf, .dcxf, .dcinc, .acmatch, .dcsens, .hblin => false,
        };
    }

    /// Publishes every accepted point as a row with its solution: an
    /// operating point, a DC sweep, a transient. `.option soa`, `--emir`
    /// and the device operating-point variables read exactly these.
    pub fn recordsPoints(kind: Kind) bool {
        return switch (kind) {
            .op, .dc, .tran => true,
            .ac, .dcmatch, .disto, .envelope, .four, .hb, .matex, .mc, .noise, .pac, .pnoise, .pss, .pxf, .pz, .qpss, .sens, .sp, .stb, .temp, .tf, .tran_noise, .hbac, .hbnoise, .hbxf, .phasenoise, .lstb, .acxf, .dcxf, .dcinc, .fft, .acmatch, .dcsens, .hblin => false,
        };
    }

    /// A `.meas` card can read this kind's result, so the driver prints a
    /// `.meas` block for it.
    pub fn measurable(kind: Kind) bool {
        return switch (kind) {
            .op, .tran, .ac, .dc, .fft, .tran_noise, .dcmatch, .acmatch, .lstb, .phasenoise, .pnoise, .sp => true,
            .disto, .envelope, .four, .hb, .matex, .mc, .noise, .pac, .pss, .pxf, .pz, .qpss, .sens, .stb, .temp, .tf, .hbac, .hbnoise, .hbxf, .acxf, .dcxf, .dcinc, .dcsens, .hblin => false,
        };
    }

    /// A sweep whose rows can go to the output as the run produces them: a
    /// transient or an AC sweep.
    pub fn streamsRows(kind: Kind) bool {
        return switch (kind) {
            .tran, .ac => true,
            .dc, .dcmatch, .disto, .envelope, .four, .hb, .matex, .mc, .noise, .op, .pac, .pnoise, .pss, .pxf, .pz, .qpss, .sens, .sp, .stb, .temp, .tf, .tran_noise, .hbac, .hbnoise, .hbxf, .phasenoise, .lstb, .acxf, .dcxf, .dcinc, .fft, .acmatch, .dcsens, .hblin => false,
        };
    }
};

/// One resolved analysis request. Slices inside borrow from the deck's arena.
pub const Query = union(Kind) {
    ac: Ac,
    dc: Dc,
    dcmatch: Dcmatch,
    disto: Disto,
    envelope: Envelope,
    four: Four,
    hb: Hb,
    matex: Matex,
    mc: Mc,
    noise: Noise,
    op: Op,
    pac: Pac,
    pnoise: Pnoise,
    pss: Pss,
    pxf: Pac,
    pz: Pz,
    qpss: Qpss,
    sens: Sens,
    sp: Sp,
    stb: Stb,
    temp: Temp,
    tf: Tf,
    tran: Tran,
    tran_noise: TranNoise,
    hbac: HbLptv,
    hbnoise: HbLptv,
    hbxf: HbLptv,
    phasenoise: PhaseNoise,
    lstb: Lstb,
    acxf: Acxf,
    dcxf: Dcxf,
    dcinc: Dcinc,
    fft: Fft,
    acmatch: Acmatch,
    dcsens: Dcsens,
    hblin: Hblin,

    /// The run starts from the `.ic` values with no operating point: a
    /// `.tran ... uic`, a `.four` over one, or ngspice's `.pss ... uic`. An
    /// `.fft` carries its own transient but always runs it from an
    /// operating point.
    pub fn uic(job: Query) bool {
        return switch (job) {
            .tran => |o| o.uic,
            .four => |o| if (o.tran_opts) |t| t.uic else false,
            .pss => |o| o.uic,
            .ac, .dc, .dcmatch, .disto, .envelope, .hb, .matex, .mc, .noise, .op, .pac, .pnoise, .pxf, .pz, .qpss, .sens, .sp, .stb, .temp, .tf, .tran_noise, .hbac, .hbnoise, .hbxf, .phasenoise, .lstb, .acxf, .dcxf, .dcinc, .fft, .acmatch, .dcsens, .hblin => false,
        };
    }

    /// The tolerances every option struct starts with. They also hold the
    /// query's coordinates: its variant row (`variant`), its own
    /// temperature (`temp_c`) and its warm start (`warm_op`).
    pub fn header(job: *const Query) *const Tolerances {
        return switch (job.*) {
            inline else => |*o| &o.tol,
        };
    }

    /// `header`, to write: where a caller sets the variant row or the warm
    /// start of a query it is about to append.
    pub fn headerMut(job: *Query) *Tolerances {
        return switch (job.*) {
            inline else => |*o| &o.tol,
        };
    }
};

test "every transient-family query runs off the transient operating point" {
    // MATEX integrates in time like .tran, so it starts from MODETRANOP (#27).
    inline for (.{ Kind.tran, Kind.matex, Kind.envelope, Kind.pss }) |k| try std.testing.expect(k.transient());
    try std.testing.expect(!Kind.dc.transient());
}

test "only a uic transient, a .four over one, or a uic .pss skips its operating point" {
    // Oracle: Query.uic's contract, read off the `.tran ... uic` card form.
    const t = std.testing;
    try t.expect((Query{ .tran = .{ .t_stop = 1, .uic = true } }).uic());
    try t.expect(!(Query{ .tran = .{ .t_stop = 1 } }).uic());
    try t.expect((Query{ .four = .{ .f_fundamental = 1, .tran_opts = .{ .t_stop = 1, .uic = true } } }).uic());
    try t.expect(!(Query{ .four = .{ .f_fundamental = 1 } }).uic());
    const fft: Fft = .{ .tran = .{ .t_stop = 1, .uic = true }, .out_pos = 1, .start = 0, .stop = 1, .label = "v(1)" };
    try t.expect(!(Query{ .fft = fft }).uic());
    try t.expect(!(Query{ .op = .{} }).uic());
    try t.expect((Query{ .pss = .{ .period = 1, .uic = true } }).uic());
    try t.expect(!(Query{ .pss = .{ .period = 1 } }).uic());
}

test "header reads and writes the tolerances of every kind" {
    // Oracle: the `tol` field itself, read through the union's payload, for
    // a kind of three family files; and the comptime walk, which fails to
    // compile for an option struct whose first field is not `tol`.
    const t = std.testing;
    var q: Query = .{ .tran = .{ .t_stop = 1, .tol = .{ .variant = 7, .temp_c = 85, .warm_op = true } } };
    try t.expectEqual(@as(?u32, 7), q.header().variant);
    try t.expectEqual(@as(?f64, 85), q.header().temp_c);
    try t.expect(q.header().warm_op);
    try t.expectEqual(&q.tran.tol, q.headerMut());
    q.headerMut().variant = null;
    try t.expectEqual(@as(?u32, null), q.tran.tol.variant);
    const op: Query = .{ .op = .{} };
    try t.expectEqual(@as(?u32, null), op.header().variant);
    const hb: Query = .{ .hbnoise = .{ .f0 = 1, .out_node = 1, .sweep = .{ .f_start = 1, .f_stop = 2 }, .tol = .{ .variant = 3 } } };
    try t.expectEqual(@as(?u32, 3), hb.header().variant);
    comptime for (@typeInfo(Query).@"union".field_types) |T| {
        if (!std.mem.eql(u8, @typeInfo(T).@"struct".field_names[0], "tol")) @compileError(@typeName(T) ++ ": tol is not the first field");
    };
}

test "the per-kind facts name the kinds their readers name" {
    // Oracle: the lists the readers hold today, copied by hand. `.option
    // soa` (espice/soa.zig `checked`), `--emir` (espice/emir_json.zig
    // `hasEmir`) and the operating-point variables (analysis/executor.zig
    // `recordsOpvars`) read op, dc and tran. A `.meas` block is printed for
    // the twelve kinds of espice/report.zig `printQueryMeasures`. A plot
    // streams for tran and ac (espice/publish.zig `openSide`).
    const t = std.testing;
    const points = [_]Kind{ .op, .dc, .tran };
    const measured = [_]Kind{ .op, .tran, .ac, .dc, .fft, .tran_noise, .dcmatch, .acmatch, .lstb, .phasenoise, .pnoise, .sp };
    const streamed = [_]Kind{ .tran, .ac };
    for (std.enums.values(Kind)) |k| {
        try t.expectEqual(std.mem.indexOfScalar(Kind, &points, k) != null, k.recordsPoints());
        try t.expectEqual(std.mem.indexOfScalar(Kind, &measured, k) != null, k.measurable());
        try t.expectEqual(std.mem.indexOfScalar(Kind, &streamed, k) != null, k.streamsRows());
    }
    try t.expectEqual(@as(usize, 36), std.enums.values(Kind).len);
}

test "a quasi-periodic steady state starts from a static operating point, as .hb does" {
    // Oracle: `.qpss` is solved as a two-tone harmonic balance
    // (analysis/pss/qpss.zig; validate.zig holds it to `.hb`'s box limits),
    // and harmonic balance starts from the static operating point, where
    // sources hold their DC values. `.hb` is the control.
    try std.testing.expect(!Kind.hb.transient());
    try std.testing.expect(!Kind.qpss.transient());
}
