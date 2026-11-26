//! Tests of the ESPice language's schema. Oracle: a second transcription
//! of the language, typed here by hand from docs/using/language.md as the
//! language review decided it (keyed settings, own directives, `sweep=`,
//! removed keys), compared with the schema as name lists, never as
//! counts: the directives, each directive's keys with which are required,
//! its positional subjects, the block owners, the calls and the word sets.

const std = @import("std");
const testing = std.testing;
const schema = @import("schema.zig");
const calls = @import("schema_calls.zig");
const meas = @import("schema_meas.zig");
const runs = @import("schema_runs.zig");
const Directive = schema.Directive;

/// One directive as the guide writes it: its keys in order, a `!` after
/// each required one; its positional subjects; whether it owns a block.
const Row = struct { d: Directive, keys: []const u8, pos: []const u8 = "", block: bool = false };

const rows = [_]Row{
    // Structure, parameters, files.
    .{ .d = .title, .keys = "text!", .pos = "text" },
    .{ .d = .param, .keys = "defs" },
    .{ .d = .func, .keys = "def!", .pos = "def" },
    .{ .d = .model, .keys = "name! family! params", .pos = "name family" },
    .{ .d = .subckt, .keys = "name! ports! params", .pos = "name ports", .block = true },
    .{ .d = .global, .keys = "nodes!", .pos = "nodes" },
    .{ .d = .connect, .keys = "a! b!", .pos = "a b" },
    .{ .d = .@"if", .keys = "cond!", .pos = "cond", .block = true },
    .{ .d = .elseif, .keys = "cond!", .pos = "cond", .block = true },
    .{ .d = .@"else", .keys = "", .block = true },
    .{ .d = .include, .keys = "file!", .pos = "file" },
    .{ .d = .lib, .keys = "file! section!", .pos = "file section" },
    .{ .d = .section, .keys = "name!", .pos = "name", .block = true },
    .{ .d = .hdl, .keys = "file!", .pos = "file" },
    .{ .d = .verilog, .keys = "file!", .pos = "file" },
    .{ .d = .load, .keys = "file" },
    .{ .d = .save, .keys = "type file level time" },
    .{ .d = .alter, .keys = "", .block = true },
    .{ .d = .option, .keys = "reltol abstol vntol chgtol gmin itl1 itl2 itl4 dv trtol method maxord xmu temp tnom delmax tran_ceiling gshunt cshunt rshunt scale wnflag seed sampling_method runlvl accurate fast em_recovery search soa maxwarns soalimits vpi emirfile" },
    .{ .d = .ic, .keys = "values" },
    .{ .d = .nodeset, .keys = "values" },
    .{ .d = .probe, .keys = "probes!", .pos = "probes" },
    .{ .d = .@"error", .keys = "text!", .pos = "text" },
    // DC.
    .{ .d = .op, .keys = "at sweep" },
    .{ .d = .dc, .keys = "axes sweep" },
    .{ .d = .tf, .keys = "out! src! sweep" },
    .{ .d = .sens, .keys = "out! freq sweep" },
    .{ .d = .dcmatch, .keys = "out! sweep" },
    .{ .d = .dcsens, .keys = "out! sweep" },
    .{ .d = .dcxf, .keys = "out! tf sweep" },
    .{ .d = .dcinc, .keys = "sweep" },
    .{ .d = .mc, .keys = "trials! sigma sweep" },
    // Small signal.
    .{ .d = .ac, .keys = "freq! sweep" },
    .{ .d = .noise, .keys = "out! src freq! contributions sweep" },
    .{ .d = .pz, .keys = "in out drive find sweep" },
    .{ .d = .disto, .keys = "freq! f2overf1 sweep" },
    .{ .d = .sp, .keys = "freq! noise sweep" },
    .{ .d = .lin, .keys = "noisecalc gdcalc format filename mixedmode2port sweep" },
    .{ .d = .net, .keys = "out src! rin rout sweep" },
    .{ .d = .stb, .keys = "probe! freq! sweep" },
    .{ .d = .lstb, .keys = "vsource vp vn mode localgnd freq sweep" },
    .{ .d = .acmatch, .keys = "out! sweep" },
    .{ .d = .acxf, .keys = "out! freq! tf sweep" },
    // Transient.
    .{ .d = .tran, .keys = "stop! step! start maxstep uic sweep" },
    .{ .d = .four, .keys = "out! f0! nharm sweep" },
    .{ .d = .fft, .keys = "out! start stop np format window alfa sweep" },
    .{ .d = .trannoise, .keys = "stop step out method seed samples fmin fmax scale time sweep" },
    .{ .d = .envelope, .keys = "period! stop! sweep" },
    .{ .d = .matex, .keys = "stop! step! sweep" },
    // Periodic steady state.
    .{ .d = .pss, .keys = "f0! points osc settle tstab harmonics sciter steadycoeff uic sweep" },
    .{ .d = .pac, .keys = "f0! freq! sweep" },
    .{ .d = .pxf, .keys = "out f0! freq! sweep" },
    .{ .d = .pnoise, .keys = "out! src! freq! f0! sidebands sweep" },
    .{ .d = .ptdnoise, .keys = "out! time! tdelta freq! sweep" },
    .{ .d = .qpss, .keys = "f1! f2! nharms sweep" },
    // Harmonic balance.
    .{ .d = .hb, .keys = "f0 harmonics osc tones nharms intmodmax subharms ss_tone sweep" },
    .{ .d = .hbac, .keys = "freq! f0 harmonics sweep" },
    .{ .d = .hbxf, .keys = "out! freq! f0 harmonics sweep" },
    .{ .d = .hbnoise, .keys = "out! src freq! f0 harmonics sidebands sweep" },
    .{ .d = .hblin, .keys = "freq! noisecalc filename dataformat sweep" },
    .{ .d = .phasenoise, .keys = "out! freq! f0 harmonics method carrierindex sweep" },
    // Sweeps and runs, statistics.
    .{ .d = .step, .keys = "axis" },
    .{ .d = .data, .keys = "name! columns! rows!", .pos = "name columns" },
    .{ .d = .wcd, .keys = "bounds maxiter tol top" },
    .{ .d = .variation, .keys = "part! target! sigmas", .pos = "part target" },
    // Measurements and checks.
    .{ .d = .meas, .keys = "kind! def goal goal_bound weight minval", .pos = "kind" },
    .{ .d = .slew, .keys = "edge! min! max! nodes! hi lo hi_th lo_th" },
    .{ .d = .setup, .keys = "ref! ref_edge! limit! edge! nodes! hi lo hi_th lo_th" },
    .{ .d = .hold, .keys = "ref! ref_edge! limit! edge! nodes! hi lo hi_th lo_th" },
    .{ .d = .edge, .keys = "ref! ref_edge! min! max! edge! nodes! hi lo hi_th lo_th" },
    .{ .d = .irdrop, .keys = "level! duration! nodes!" },
    .{ .d = .levels, .keys = "hi! lo! hi_th! lo_th!" },
    .{ .d = .dout, .keys = "nodes! vth vlo vhi states!" },
    .{ .d = .biaschk, .keys = "expr! max min tstart tstop", .pos = "expr" },
    .{ .d = .stim, .keys = "signal! name p n kind file from to npoints times" },
    .{ .d = .stimdata, .keys = "table! columns file from to npoints times indepout" },
    // Reliability.
    .{ .d = .mosra, .keys = "reltotaltime! relstarttime relstep simmode relmode agingstart agingstop hcithreshold nbtithreshold degf" },
    .{ .d = .appendmodel, .keys = "from! to! type!" },
    .{ .d = .sample, .keys = "fs! maxfld beta" },
};

// ---- private ----

/// Whether a field must be given: not optional, not a flag, not an `Open`.
fn required(comptime F: type) bool {
    if (@typeInfo(F) == .optional or F == bool) return false;
    if (@hasDecl(F, "slot") and F.slot == .open) return false;
    return true;
}

/// A struct's keys as the rows above write them.
fn keysOf(comptime S: type) []const u8 {
    comptime {
        @setEvalBranchQuota(200_000);
        const info = @typeInfo(S).@"struct";
        var out: []const u8 = "";
        for (info.field_names, info.field_types, 0..) |name, F, i| {
            if (i > 0) out = out ++ " ";
            out = out ++ name ++ (if (required(F)) "!" else "");
        }
        return out;
    }
}

/// A struct's positional subjects, blank-separated.
fn posOf(comptime S: type) []const u8 {
    comptime {
        if (!@hasDecl(S, "pos")) return "";
        var out: []const u8 = "";
        for (S.pos, 0..) |name, i| out = out ++ (if (i > 0) " " else "") ++ name;
        return out;
    }
}

/// The member names of an enum or a union, blank-separated.
fn members(comptime U: type) []const u8 {
    comptime {
        @setEvalBranchQuota(200_000);
        const names = switch (@typeInfo(U)) {
            .@"enum" => |e| e.field_names,
            .@"union" => |u| u.field_names,
            else => unreachable,
        };
        var out: []const u8 = "";
        for (names, 0..) |name, i| out = out ++ (if (i > 0) " " else "") ++ name;
        return out;
    }
}

/// The word set of field `field` of `S` (an enum, or an optional one).
fn words(comptime S: type, comptime field: []const u8) []const u8 {
    const F = @FieldType(S, field);
    return members(if (@typeInfo(F) == .optional) @typeInfo(F).optional.child else F);
}

/// The number of key names in `S`'s rules; a name that is no field of `S`
/// does not compile.
fn ruleNames(comptime S: type) usize {
    comptime {
        @setEvalBranchQuota(200_000);
        if (!@hasDecl(S, "rules")) return 0;
        var n: usize = 0;
        for (S.rules) |rule| {
            for (1..rule.len) |i| {
                const set = rule[i];
                if (@typeInfo(@TypeOf(set)) == .pointer) {
                    if (!@hasField(S, set)) @compileError("rule names no key: " ++ set);
                    n += 1;
                } else for (set) |key| {
                    if (!@hasField(S, key)) @compileError("rule names no key: " ++ key);
                    n += 1;
                }
            }
        }
        return n;
    }
}

test "the directives are the guide's, in its order" {
    @setEvalBranchQuota(200_000);
    // Oracle: the directive names of language.md, group by group, after
    // the review (`.vec` gone; `.check` as six directives; `.section`,
    // `.stimdata` and `.error` added).
    const want = "title param func model subckt global connect if elseif else include lib section hdl verilog load save alter option ic nodeset probe error " ++
        "op dc tf sens dcmatch dcsens dcxf dcinc mc " ++
        "ac noise pz disto sp lin net stb lstb acmatch acxf " ++
        "tran four fft trannoise envelope matex " ++
        "pss pac pxf pnoise ptdnoise qpss " ++
        "hb hbac hbxf hbnoise hblin phasenoise " ++
        "step data wcd variation meas " ++
        "slew setup hold edge irdrop levels dout biaschk stim stimdata " ++
        "mosra appendmodel sample";
    try testing.expectEqualStrings(want, comptime members(Directive));
    // Every directive has one row above, in the same order.
    inline for (@typeInfo(Directive).@"enum".field_names, rows) |name, row| try testing.expectEqualStrings(name, @tagName(row.d));
    try testing.expectEqual(@typeInfo(Directive).@"enum".field_names.len, rows.len);
}

test "each directive's keys, which are required, its subjects and its block" {
    @setEvalBranchQuota(200_000);
    // Oracle: the signature of each statement in language.md, as the
    // review left it: a bracketed key is optional, a flag is a bare word.
    inline for (rows) |row| {
        const S = schema.SpecOf(row.d);
        try testing.expectEqualStrings(row.keys, comptime keysOf(S));
        try testing.expectEqualStrings(row.pos, comptime posOf(S));
        try testing.expectEqual(row.block, @hasDecl(S, "body"));
    }
}

test "the calls a value may be" {
    @setEvalBranchQuota(200_000);
    // Oracle: language.md "Sweeps and runs", "Waveforms", "Ranges",
    // "Behavioural sources", "Measurements", "Models" (tol), by hand.
    try testing.expectEqualStrings("axis data monte optimize", comptime members(runs.Sweep));
    try testing.expectEqualStrings("ge gt le lt", comptime members(runs.BoundCall));
    try testing.expectEqualStrings("gauss unif limit", comptime members(runs.DistCall));
    try testing.expectEqualStrings("pulse sin exp pwl sffm am", comptime members(calls.Wave));
    try testing.expectEqualStrings("lin dec oct", comptime members(calls.RangeCall));
    try testing.expectEqualStrings("laplace pole table delay", comptime members(calls.Form));
    try testing.expectEqualStrings("cross delay find deriv avg rms integ min max pp min_at max_at err err1 err2 err3 thd snr sndr enob sfdr em_avg jitter gain_margin phase_margin phase_crossover_freq unity_gain_freq loop_gain_minifreq", comptime members(meas.MeasFn));
    try testing.expectEqualStrings("cross at", comptime members(meas.CrossOrAt));
    // Their arguments, required ones marked, and the positional ones.
    const args = [_]struct { type, []const u8, []const u8 }{
        .{ runs.SweepAxis, "target! range!", "target range" },
        .{ runs.SweepData, "name!", "name" },
        .{ runs.Monte, "n first runs sigma_scale fail", "n" },
        .{ runs.SweepOptimize, "name! results! model!", "name" },
        .{ runs.Optimize, "name! init! lo! hi! step grid", "name init" },
        .{ runs.Tol, "value! lot dev", "value" },
        .{ runs.Bound, "x!", "x" },
        .{ calls.Pulse, "v1! v2! td tr tf pw per phase", "v1 v2" },
        .{ calls.Sin, "vo! va! freq td theta phase", "vo va" },
        .{ calls.Exp, "v1! v2! td1 tau1 td2 tau2", "v1 v2" },
        .{ calls.Pwl, "points! r td", "" },
        .{ calls.Sffm, "vo! va! fm mdi fc td phasem phasec", "vo va" },
        .{ calls.Am, "va! vo! fm fc td phasec phasem off", "va vo" },
        .{ calls.Lin2, "start! stop! step n", "start stop" },
        .{ calls.Geo, "start! stop! n!", "start stop" },
        .{ calls.Laplace, "ctl! num! den!", "ctl" },
        .{ calls.Pole, "ctl! gain! zeros poles", "ctl gain" },
        .{ calls.Table, "x! points!", "x" },
        .{ calls.DelayForm, "ctl! td!", "ctl" },
        .{ meas.Cross, "sig! level! rise fall cross td from to", "sig level" },
        .{ meas.Delay, "target! trigger! gated", "target trigger" },
        .{ meas.FindAt, "sig! at when", "sig" },
        .{ meas.Window, "sig! from to", "sig" },
        .{ meas.Err, "a! b! from to ymin ymax", "a b" },
        .{ meas.FftFig, "sig! nbharm minfreq maxfreq binsiz", "sig" },
        .{ meas.Jitter, "sig! level! rise fall cross td", "sig level" },
        .{ meas.Margin, "", "" },
        .{ meas.At, "x!", "x" },
    };
    inline for (args) |row| {
        try testing.expectEqualStrings(row[1], comptime keysOf(row[0]));
        try testing.expectEqualStrings(row[2], comptime posOf(row[0]));
    }
}

test "the word sets" {
    @setEvalBranchQuota(200_000);
    // Oracle: the enum words of language.md's signatures, by hand, after
    // the review (`.lin format=` keeps `touchstone`, `.save level=` keeps
    // `all top`, `.lstb mode=` keeps `diff comm`).
    try testing.expectEqualStrings("trap gear", comptime words(schema.SpecOf(.option), "method"));
    try testing.expectEqualStrings("compatibility duration", comptime words(schema.SpecOf(.option), "tran_ceiling"));
    try testing.expectEqualStrings("lhs", comptime words(schema.SpecOf(.option), "sampling_method"));
    try testing.expectEqualStrings("ic nodeset", comptime words(schema.SpecOf(.save), "type"));
    try testing.expectEqualStrings("all top", comptime words(schema.SpecOf(.save), "level"));
    try testing.expectEqualStrings("voltage current", comptime words(schema.SpecOf(.pz), "drive"));
    try testing.expectEqualStrings("poles zeros both", comptime words(schema.SpecOf(.pz), "find"));
    try testing.expectEqualStrings("touchstone", comptime words(schema.SpecOf(.lin), "format"));
    try testing.expectEqualStrings("ss sd sc ds dd dc cs cd cc", comptime words(schema.SpecOf(.lin), "mixedmode2port"));
    try testing.expectEqualStrings("diff comm", comptime words(schema.SpecOf(.lstb), "mode"));
    try testing.expectEqualStrings("norm unorm", comptime words(schema.SpecOf(.fft), "format"));
    try testing.expectEqualStrings("rect bart hann hamm black harris gauss kaiser", comptime words(schema.SpecOf(.fft), "window"));
    try testing.expectEqualStrings("mc sde", comptime words(schema.SpecOf(.trannoise), "method"));
    try testing.expectEqualStrings("ri ma db", comptime words(schema.SpecOf(.hblin), "dataformat"));
    try testing.expectEqualStrings("nlp pac bpn", comptime words(schema.SpecOf(.phasenoise), "method"));
    try testing.expectEqualStrings("global local element", comptime words(schema.SpecOf(.variation), "part"));
    try testing.expectEqualStrings("tran ac dc op sp fft trannoise dcmatch acmatch lstb phasenoise ptdnoise tran_cont ac_cont dc_cont", comptime members(meas.MeasKind));
    try testing.expectEqualStrings("equal below above", comptime words(schema.SpecOf(.meas), "goal_bound"));
    try testing.expectEqualStrings("rise fall both", comptime words(schema.SpecOf(.slew), "edge"));
    try testing.expectEqualStrings("rise fall", comptime members(schema.Edge));
    try testing.expectEqualStrings("voltage current", comptime words(schema.SpecOf(.stim), "kind"));
    try testing.expectEqualStrings("aged degradation", comptime words(schema.SpecOf(.mosra), "simmode"));
    try testing.expectEqualStrings("both hci bti", comptime words(schema.SpecOf(.mosra), "relmode"));
    try testing.expectEqualStrings("nmos pmos", comptime words(schema.SpecOf(.appendmodel), "type"));
    try testing.expectEqualStrings("none voltage current time frequency resistance conductance capacitance inductance length temperature angle ratio", comptime members(schema.Q));
    try testing.expectEqualStrings("v i op vdb vm vp vr vi lstb", comptime members(schema.ProbeFn));
}

test "every analysis takes sweep=, and nothing else does" {
    @setEvalBranchQuota(200_000);
    // Oracle: language.md "Sweeps and runs": "Every analysis takes the
    // sweep clause"; the analyses are the five tables of "Analyses".
    const analyses = "op dc tf sens dcmatch dcsens dcxf dcinc mc ac noise pz disto sp lin net stb lstb acmatch acxf tran four fft trannoise envelope matex pss pac pxf pnoise ptdnoise qpss hb hbac hbxf hbnoise hblin phasenoise";
    comptime var got: []const u8 = "";
    inline for (@typeInfo(Directive).@"enum".field_names) |name| {
        const S = schema.SpecOf(@field(Directive, name));
        if (@hasField(S, "sweep")) {
            try testing.expect(@FieldType(S, "sweep") == ?runs.Sweep);
            got = got ++ (if (got.len > 0) " " else "") ++ name;
        }
    }
    try testing.expectEqualStrings(analyses, got);
}

test "every rule names keys of its own struct" {
    @setEvalBranchQuota(200_000);
    // Oracle: the rule rows' own contract: a name that is no field is a
    // typing slip. Checked for every directive and every call.
    const all = [_]type{
        runs.Monte, calls.Sffm, calls.Lin2, meas.Cross, meas.FindAt, meas.Jitter,
    };
    comptime var checked: usize = 0;
    inline for (@typeInfo(Directive).@"enum".field_names) |name| checked += comptime ruleNames(schema.SpecOf(@field(Directive, name)));
    inline for (all) |S| checked += comptime ruleNames(S);
    // The guide's rules that are rows (see the study's section 15): at
    // least one name was checked for each of these.
    try testing.expect(checked > 60);
}
