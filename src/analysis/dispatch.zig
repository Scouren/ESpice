//! The query kind to analysis leaf table, and the per-kind facts the
//! executor reads off a query without running it: the simulation state its
//! devices see, the temperature and variant it overrides, and a guess at
//! its device evaluations.
//! In: a query. Out: its leaf module, its run, its kind's facts.
//! Cites VAMS LRM Table 4-22; ngspice osdiload.c:165 (the small-signal
//! `analysis()` kind).
//!
//! Contents:
//! - `pub const SimKind`
//! - `pub const Facts = struct` (`Sim`, `Evals`, `Gpu`)
//! - `pub const facts: std.EnumArray(requests.Kind, Facts)`
//! - `pub fn run(ctx: *const RunCtx, job: requests.Query) !Result`
//! - `pub fn module(comptime kind: requests.Kind) type`
//! - `pub fn freqLaneKind(kind: requests.Kind) bool`
//! - `pub fn gpuFreqLaneKind(kind: requests.Kind) bool`
//! - `pub fn simKind(job: requests.Query) SimKind`
//! - `pub fn queryTemp(job: requests.Query) ?f64`
//! - `pub fn queryVariant(job: requests.Query) ?u32`
//! - `pub fn expectedEvals(job: requests.Query) f64`

const std = @import("std");
const assert = std.debug.assert;
const requests = @import("core").query;
const types = @import("types.zig");
const op = @import("dc/op.zig");

/// The analysis kind a device's `analysis()` reads.
pub const SimKind = @FieldType(@import("device").abi.SimState, "kind");

/// What the frame knows about a kind without running it: one row of
/// `facts`. No invariant between the fields.
pub const Facts = struct {
    /// The analysis state its devices see (`simKind`).
    sim: Sim,
    /// How `expectedEvals` counts its device evaluations.
    evals: Evals,
    /// AC family (`freqLaneKind`): a small-signal analysis at its own
    /// operating point, which a lane batch may hold.
    ac_family: bool = false,
    /// How it runs as GPU lanes under `Config.gpu_lanes`.
    gpu: Gpu = .none,
    /// Its result carries the deck's device operating-point variables
    /// after the probes (#236).
    opvars: bool = false,

    /// `.ac` and `.noise` are the small-signal linearizations (LRM Table
    /// 4-22); `.dc` reads as `.ic` off a transient operating point.
    pub const Sim = enum(u8) { dc, ac, noise };
    /// `.op`, `.dc` and `.tran` are counted from the query's own options;
    /// `.one` linearizes once; `.many` has no count and is priced at 200.
    pub const Evals = enum(u8) { op, dc, tran, one, many };
    /// `.wave`: a lane driver per kind (`runGpuLanes`), in waves.
    /// `.static`: the same, only under `Config.gpu_static`. `.freq`: the
    /// (point, frequency) provider over the kind's `plan`.
    pub const Gpu = enum(u8) { none, wave, static, freq };
};

/// One row per kind. A kind added to `core.query.Kind` without a row here
/// does not compile.
pub const facts: std.EnumArray(requests.Kind, Facts) = .init(.{
    .op = .{ .sim = .dc, .evals = .op, .gpu = .static, .opvars = true },
    .dc = .{ .sim = .dc, .evals = .dc, .gpu = .static, .opvars = true },
    .tf = .{ .sim = .dc, .evals = .one, .ac_family = true },
    .dcmatch = .{ .sim = .dc, .evals = .one, .ac_family = true },
    .dcsens = .{ .sim = .dc, .evals = .one, .ac_family = true },
    .acmatch = .{ .sim = .dc, .evals = .one, .ac_family = true },
    .ac = .{ .sim = .ac, .evals = .one, .ac_family = true, .gpu = .freq },
    .noise = .{ .sim = .noise, .evals = .one, .ac_family = true, .gpu = .freq },
    .sp = .{ .sim = .ac, .evals = .one, .ac_family = true, .gpu = .freq },
    .stb = .{ .sim = .ac, .evals = .one, .ac_family = true, .gpu = .freq },
    .lstb = .{ .sim = .ac, .evals = .one, .ac_family = true, .gpu = .freq },
    .acxf = .{ .sim = .ac, .evals = .one, .ac_family = true, .gpu = .freq },
    .dcxf = .{ .sim = .dc, .evals = .one, .ac_family = true },
    .dcinc = .{ .sim = .dc, .evals = .one, .ac_family = true },
    .tran = .{ .sim = .dc, .evals = .tran, .gpu = .wave, .opvars = true },
    .tran_noise = .{ .sim = .dc, .evals = .many },
    .envelope = .{ .sim = .dc, .evals = .many },
    .matex = .{ .sim = .dc, .evals = .many },
    .pss = .{ .sim = .dc, .evals = .many, .gpu = .wave },
    .pac = .{ .sim = .dc, .evals = .many },
    .pnoise = .{ .sim = .dc, .evals = .many },
    .hb = .{ .sim = .dc, .evals = .many, .gpu = .wave },
    .pxf = .{ .sim = .dc, .evals = .many },
    .hbac = .{ .sim = .dc, .evals = .many },
    .hbxf = .{ .sim = .dc, .evals = .many },
    .hbnoise = .{ .sim = .dc, .evals = .many },
    .hblin = .{ .sim = .dc, .evals = .many },
    .phasenoise = .{ .sim = .dc, .evals = .many },
    .qpss = .{ .sim = .dc, .evals = .many },
    .four = .{ .sim = .dc, .evals = .one },
    .disto = .{ .sim = .ac, .evals = .one },
    .fft = .{ .sim = .dc, .evals = .many },
    .sens = .{ .sim = .dc, .evals = .one, .ac_family = true },
    .mc = .{ .sim = .dc, .evals = .many },
    .temp = .{ .sim = .dc, .evals = .many },
    .pz = .{ .sim = .ac, .evals = .one },
});

comptime {
    // Every leaf has the one entry shape, and the frequency provider's
    // kinds are exactly the leaves with a `plan`.
    @setEvalBranchQuota(10_000);
    for (std.enums.values(requests.Kind)) |kind| {
        const M = module(kind);
        const params = @typeInfo(@TypeOf(M.run)).@"fn".param_types;
        assert(M.Options == @FieldType(requests.Query, @tagName(kind)));
        assert(params.len == 2 and params[0].? == *const types.RunCtx and params[1].? == M.Options);
        assert((facts.get(kind).gpu == .freq) == @hasDecl(M, "plan"));
    }
}

/// Runs `job`'s analysis leaf on `ctx`.
pub fn run(ctx: *const types.RunCtx, job: requests.Query) !types.Result {
    switch (job) {
        inline else => |opts, tag| return module(tag).run(ctx, opts),
    }
}

/// Returns the analysis leaf that runs queries of `kind`.
pub fn module(comptime kind: requests.Kind) type {
    return switch (kind) {
        .op => op,
        .dc => @import("dc/dc.zig"),
        .tf => @import("dc/tf.zig"),
        .dcmatch => @import("dc/dcmatch.zig"),
        .dcsens => @import("dc/dcmatch.zig").Sens,
        .acmatch => @import("ac/acmatch.zig"),
        .ac => @import("ac/ac.zig"),
        .noise => @import("ac/noise.zig"),
        .sp => @import("ac/sp.zig"),
        .stb => @import("ac/stb.zig"),
        .lstb => @import("ac/lstb.zig"),
        .acxf => @import("ac/xf.zig"),
        .dcxf => @import("dc/xf.zig"),
        .dcinc => @import("dc/xf.zig").Inc,
        .tran => @import("tran/tran.zig"),
        .tran_noise => @import("tran/tran_noise.zig"),
        .envelope => @import("tran/envelope.zig"),
        .matex => @import("tran/matex.zig"),
        .pss => @import("pss/pss.zig"),
        .pac => @import("pss/pac.zig"),
        .pnoise => @import("pss/pnoise.zig"),
        .hb => @import("pss/hb.zig"),
        .pxf => @import("pss/pxf.zig"),
        .hbac => @import("pss/hb_lptv.zig").Ac,
        .hbxf => @import("pss/hb_lptv.zig").Xf,
        .hbnoise => @import("pss/hb_lptv.zig").Noise,
        .hblin => @import("pss/hb_lptv.zig").Lin,
        .phasenoise => @import("pss/phasenoise.zig"),
        .qpss => @import("pss/qpss.zig"),
        .four => @import("post/four.zig"),
        .disto => @import("post/disto.zig"),
        .fft => @import("post/fft.zig"),
        .sens => @import("sweep/sens.zig"),
        .mc => @import("sweep/mc.zig"),
        .temp => @import("sweep/temp_sweep.zig"),
        .pz => @import("eigen/pz.zig"),
    };
}

/// The AC-family kinds (`Facts.ac_family`): small-signal analyses at their
/// own operating point, each lane bitwise its query run alone
/// (lane-batched-simulation.md §6, the AC family rows).
pub fn freqLaneKind(kind: requests.Kind) bool {
    return facts.get(kind).ac_family;
}

/// Sweeps with a GPU (point, frequency) provider (`Facts.Gpu.freq`). LSTB
/// margins keep their live solvers across the leading sweep and crossover
/// refinements.
pub fn gpuFreqLaneKind(kind: requests.Kind) bool {
    return facts.get(kind).gpu == .freq;
}

/// Returns the analysis state a query's devices see while it runs (`runQuery`).
/// Small-signal linearizations run as analysis("ac") or ("noise"), LRM
/// Table 4-22, as ngspice's MODEINITSMSIG load sets ANALYSIS_AC for ac,
/// noise, pz and disto (osdiload.c:165).
pub fn simKind(job: requests.Query) SimKind {
    const transient = if (job == .op) job.op.tran_op else @as(requests.Kind, job).transient();
    return switch (facts.get(job).sim) {
        .ac => .ac,
        .noise => .noise,
        .dc => if (transient) .ic else .dc,
    };
}

/// Returns the temperature `job` runs at when it overrides the deck's.
pub fn queryTemp(job: requests.Query) ?f64 {
    return switch (job) {
        inline else => |o| o.tol.temp_c,
    };
}

/// The variant row `job` runs, when it names one.
pub fn queryVariant(job: requests.Query) ?u32 {
    return switch (job) {
        inline else => |o| o.tol.variant,
    };
}

/// Returns a rough count of the device evals `job` runs, for the GPU cost model:
/// four per transient step (measured 4.3 on mos1_2000 and 5.2 on
/// vacask_ring) at the step the deck asks for, three per dc point, and a
/// Newton solve's worth for an operating point. Small-signal analyses
/// linearize once.
/// ponytail: a static guess; count evals as the query runs and move to the
/// GPU mid-run if a guess ever misprices a deck.
pub fn expectedEvals(job: requests.Query) f64 {
    return switch (facts.get(job).evals) {
        .op => 30,
        .dc => blk: {
            const d = job.dc;
            const inner = @abs(d.stop - d.start) / @max(@abs(d.step), 1e-300) + 1;
            const outer = if (d.target2 != null) @abs(d.stop2 - d.start2) / @max(@abs(d.step2), 1e-300) + 1 else 1;
            break :blk 3 * inner * outer;
        },
        .tran => 4 * job.tran.t_stop / @min(job.tran.dt_init, job.tran.requestedCeiling(.api)),
        .one => 1,
        .many => 200,
    };
}
