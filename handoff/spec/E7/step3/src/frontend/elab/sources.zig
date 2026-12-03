//! Independent sources: what a `vsource` or `isource` statement writes,
//! and the rules the old card pass applied to the values once they were
//! known. In: a source statement's typed settings. Out: its layout (the
//! device writes `dc`, `waveform`, the wave's fields and the parked pulse
//! delay, in that order; then its plan values, `ac`, `acphase`, the two
//! distortion tones, a pwl's points and a port's number, `z0` and band, as
//! `aux_base + k` keys the expansion keeps beside the instance); `finish`,
//! the `.tran` defaults
//! applied to one expanded instance's writes; and how a pwl past the
//! source models' 64 points splits into the sources of its tail. A wave's
//! keys map onto the device fields the old reader's positional arguments
//! did, so both paths bind the same numbers, except where the old pass
//! contradicts the guide, which wins (E6a-sources.md section 2.6): `dc`
//! is 0 when not given, a default replaces a value left out or 0 and
//! nothing else, and a current sffm's phases take isource.va's slots.
//! Cites: docs/using/language.md "Sources", "Waveforms"; models/vsource.va
//! and models/isource.va (the fields, their defaults, the `waveform`
//! codes, the 64-point table, isource.va:108-121 the sffm slots); the old
//! pass this replaces: src/frontend/Circuit/net_sources.zig `bindSource`,
//! net_waves.zig `applyWaveArgs` and `pwlTail`, net_publish.zig
//! `resolvePulseDefaults`, net_builder.zig (the first `.tran`'s step and
//! stop, 1e-9 and 1e30 without one).
//!
//! Contents:
//! - `pub const aux_base`, `pub const aux_fixed`, `pub const port_width`, `pub const port_max`, `pub const pwl_cap`, `pub const tran_default`
//! - `pub const Wave`, `pub const Field`, `pub fn fieldsOf(comptime w: Wave, comptime current: bool) []const Field`
//! - `pub const Shape = struct`: `prefix`, `auxWidth`, `segWrites`
//! - `pub fn shapeOf(deck: *const Deck, stmt: u32) ?Shape`
//! - `pub fn reads(comptime p: Primitive, comptime key: []const u8) bool`
//! - `pub fn finish(s: Shape, tran: [2]f64, v: []f64) ?[]const u8`
//! - `pub fn segments(points: u32) u32`, `pub fn segment(g: u32, points: u32) [2]u32`
//! - `pub fn repeats(pts: []const f64, r: f64, segs: u32) bool`

const std = @import("std");
const core = @import("core");
const rows = @import("../esp/rows.zig");
const calls = @import("../esp/schema_calls.zig");
const prims = @import("../esp/schema_devices.zig");
const models = @import("models.zig");
const assert = std.debug.assert;
const Deck = rows.Deck;
const Primitive = prims.Primitive;

/// `template.Key.key` of a source's plan value k: `aux_base + k`. Above
/// every device ordinal (`core.design.ParamId` is 16 bits) and below
/// `template.multiplier` and `models.reserved_base`. The expansion keeps each instance's plan
/// values in a run of its own: 0 `ac`, 1 `acphase`, 2 and 3 `distof1`'s
/// magnitude and phase, 4 and 5 `distof2`'s, then a pwl's points, time
/// then value (`aux_fixed + 2i`, `aux_fixed + 2i + 1`), then a port's
/// `port_width` values. One not given is NaN.
pub const aux_base: u32 = 1 << 16;

/// The plan values every source instance has before its pwl's points.
pub const aux_fixed: u32 = 6;

/// The plan values a port source keeps last, after its pwl's points: its
/// number, `z0` (50 Ω when not given), `hblin_h` (0) and `hblin_s` (1).
pub const port_width: u32 = 4;

/// The highest port number, and the largest `hblin_h` either way (the old
/// pass: net_cards.zig `sourcePort`): the port list has one row per
/// number up to the highest given.
pub const port_max: u32 = 1024;

/// Points of the source models' pwl table, `pwl_times[0:63]`
/// (models/vsource.va:100, isource.va:103). A pwl with more continues in
/// the sources of its tail; the binder refuses a list past an array.
pub const pwl_cap: u32 = 64;

/// The `.tran` step and stop the defaults read when the deck has no
/// `.tran` (the old pass: net_builder.zig `tran_step`, `tran_stop`).
pub const tran_default: [2]f64 = .{ 1e-9, 1e30 };

/// A source's wave, by the call's name; its tag + 1 is the models'
/// `waveform` code (1 pulse, 2 sin, 3 exp, 4 pwl, 5 sffm, 6 am).
pub const Wave = std.meta.Tag(calls.Wave);

/// One field a wave's argument writes: the device parameter, "" for an
/// argument the device has no field for (refused when given), and the
/// value written when the statement leaves the argument out (a default
/// that reads the `.tran` replaces it in `finish`).
pub const Field = struct { []const u8, f64 };

/// What one source statement writes, read off its row once.
pub const Shape = struct {
    /// Null for a source with no `wave=`.
    wave: ?Wave,
    /// An `isource`'s; else a `vsource`'s.
    current: bool,
    /// Bit k: the statement gives the wave's argument k (the call's
    /// field order). A pwl's are not used.
    given: u8 = 0,
    /// A pwl's points and whether it gives `r=`; 0 and false otherwise.
    points: u32 = 0,
    repeat: bool = false,
    /// A voltage source given `port=`.
    port: bool = false,

    /// The device writes the statement makes before its `m`: `dc`,
    /// `waveform` and the wave's fields, then `pulse_td` for a wave that
    /// is no pulse. 0 for no wave (its writes are E5's: `dc` when given,
    /// then `pulse_td`).
    pub fn prefix(s: Shape) u32 {
        const w = s.wave orelse return 0;
        const n: u32 = switch (w) {
            inline else => |t| if (s.current) comptime written(t, true) else comptime written(t, false),
        };
        assert(n >= 3);
        assert(n <= 8);
        return 2 + n + @intFromBool(w != .pulse);
    }

    /// How many plan values one instance of the statement keeps.
    pub fn auxWidth(s: Shape) u32 {
        assert(s.points == 0 or s.wave == .pwl);
        assert(s.points < std.math.maxInt(u32) / 2 - aux_fixed - port_width);
        return aux_fixed + 2 * s.points + if (s.port) port_width else 0;
    }

    /// The number writes of each source of the statement's pwl tail:
    /// `waveform`, `pwl_len`, `pwl_td`, and a current source's multiplier.
    pub fn segWrites(s: Shape) u32 {
        assert(s.wave == .pwl);
        assert(s.points > pwl_cap);
        return 3 + @as(u32, @intFromBool(s.current));
    }
};

comptime {
    assert(aux_base + aux_fixed + 2 * pwl_cap + port_width < models.reserved_base);
    for (@typeInfo(calls.Wave).@"union".field_names, [_][]const u8{ "pulse", "sin", "exp", "pwl", "sffm", "am" }, 0..) |name, want, k| {
        assert(std.mem.eql(u8, name, want));
        assert(@backingInt(@field(Wave, name)) == k);
    }
}

/// The device fields of wave `w`'s arguments, in the order the call
/// declares them (schema_calls.zig), with each one's value when left out;
/// `current` for an `isource`. A pwl's are its own: `pwl_len`, `pwl_td`,
/// `pwl_repeat`. A current sffm has no delay (isource.va:108-112: TD is
/// never applied), its modulation phase is `sffm_td` and its carrier
/// phase `sffm_phasem` (isrcload.c reads them one slot early).
pub fn fieldsOf(comptime w: Wave, comptime current: bool) []const Field {
    if (current and w == .sffm) return &.{ .{ "sffm_vo", 0 }, .{ "sffm_va", 0 }, .{ "sffm_fm", 0 }, .{ "sffm_mdi", 90 }, .{ "sffm_fc", 0 }, .{ "", 0 }, .{ "sffm_td", 0 }, .{ "sffm_phasem", 0 } };
    return switch (w) {
        .pulse => &.{ .{ "pulse_v1", 0 }, .{ "pulse_v2", 0 }, .{ "pulse_td", 0 }, .{ "pulse_tr", 0 }, .{ "pulse_tf", 0 }, .{ "pulse_pw", 0 }, .{ "pulse_per", 0 }, .{ "pulse_phase", 0 } },
        .sin => &.{ .{ "sin_vo", 0 }, .{ "sin_va", 0 }, .{ "sin_freq", 0 }, .{ "sin_td", 0 }, .{ "sin_theta", 0 }, .{ "sin_phase", 0 } },
        .exp => &.{ .{ "exp_v1", 0 }, .{ "exp_v2", 0 }, .{ "exp_td1", 0 }, .{ "exp_tau1", 0 }, .{ "exp_td2", 0 }, .{ "exp_tau2", 0 } },
        .pwl => &.{ .{ "pwl_len", 0 }, .{ "pwl_td", 0 }, .{ "pwl_repeat", -1 } },
        .sffm => &.{ .{ "sffm_vo", 0 }, .{ "sffm_va", 0 }, .{ "sffm_fm", 0 }, .{ "sffm_mdi", 90 }, .{ "sffm_fc", 0 }, .{ "sffm_td", 0 }, .{ "sffm_phasem", 0 }, .{ "sffm_phasec", 0 } },
        .am => &.{ .{ "am_va", 0 }, .{ "am_vo", 0 }, .{ "am_mf", 0 }, .{ "am_fc", 0 }, .{ "am_td", 0 }, .{ "am_phasec", 0 }, .{ "am_phases", 0 }, .{ "am_off", 0 } },
    };
}

/// The shape of statement `stmt`; null when it is no `vsource` or
/// `isource` instance.
pub fn shapeOf(deck: *const Deck, stmt: u32) ?Shape {
    assert(stmt < deck.stmts.len);
    if (deck.stmts.items(.kind)[stmt] != .instance) return null;
    const i = deck.stmts.items(.row)[stmt];
    switch (deck.instances.items(.prim)[i]) {
        inline .vsource, .isource => |p| {
            const s = deck.settings(p, i);
            var out: Shape = .{ .wave = if (s.wave) |w| std.meta.activeTag(w) else null, .current = p == .isource, .port = p == .vsource and s.port != null };
            if (s.wave) |w| switch (w) {
                .pwl => |pw| {
                    out.points = pw.points.len;
                    out.repeat = pw.r != null;
                },
                inline else => |call| inline for (@typeInfo(@TypeOf(call)).@"struct".field_names, 0..) |name, k| {
                    const F = @FieldType(@TypeOf(call), name);
                    if (@typeInfo(F) != .optional or @field(call, name) != null) out.given |= @as(u8, 1) << k;
                },
            };
            assert(out.points == 0 or out.wave == .pwl);
            return out;
        },
        else => return null, // else: no other master is a source
    }
}

/// Whether the elaborator reads the optional setting `key` of primitive
/// `p` (root.zig `reads`). A current source's `distof*` are not read yet:
/// see E6a-sources.md "Plan corrections".
pub fn reads(comptime p: Primitive, comptime key: []const u8) bool {
    const read = [_][]const u8{ "dc", "wave", "ac", "acphase", "distof1", "distof2", "port", "z0", "hblin_h", "hblin_s" };
    const n: usize = switch (p) {
        .vsource => read.len,
        .isource => 4,
        else => 0, // else: no other primitive's optional setting is read
    };
    inline for (read[0..n]) |k| {
        if (comptime std.mem.eql(u8, k, key)) return true;
    }
    return false;
}

/// Applies the guide's `.tran` defaults to one expanded instance of a
/// source with a wave: `v` is its writes, `prefix()` long; `tran` the
/// step, then the stop. A field "left out or 0" is one the statement does
/// not give, or gives as 0 (language.md "Waveforms"): a pulse's `tr`, `tf`
/// so are the step, its `pw`, `per` the stop; a sin's `freq` 1/stop; an
/// exp's `td1`, `tau1`, `tau2` the step and its `td2` `td1` plus the step;
/// an sffm's `fm` left out 5/stop, its `fc` left out or 0 500/stop. `dc`
/// is not touched: 0 when not given ("Sources"), the model's operating
/// point; a transient's own starts from the wave at t = 0 (vsource.va).
/// Returns the argument whose value is below 0, which no default
/// replaces and the caller refuses: a pulse's `tr tf pw per` (vsource.va:52
/// reads a negative `pw` as "never falls") or an sffm's `fm` (vsource.va:314
/// divides by it); null when there is none.
pub fn finish(s: Shape, tran: [2]f64, v: []f64) ?[]const u8 {
    const step, const stop = tran;
    const f = v[2..];
    assert(v.len == s.prefix() and s.wave != null);
    assert(s.points == 0 or s.wave == .pwl);
    switch (s.wave.?) {
        .pulse => for ([_]u3{ 3, 4, 5, 6 }, [_][]const u8{ "tr", "tf", "pw", "per" }) |k, name| {
            if (f[k] < 0) return name;
        },
        .sffm => if (f[2] < 0) return "fm",
        else => {}, // else: no other wave's argument has a sentinel below 0
    }
    switch (s.wave.?) {
        .pulse => {
            if (unset(s, 3, f[3])) f[3] = step;
            if (unset(s, 4, f[4])) f[4] = step;
            if (unset(s, 5, f[5])) f[5] = stop;
            if (unset(s, 6, f[6])) f[6] = stop;
        },
        .sin => if (unset(s, 2, f[2])) {
            f[2] = 1.0 / stop;
        },
        .exp => {
            if (unset(s, 2, f[2])) f[2] = step;
            if (unset(s, 3, f[3])) f[3] = step;
            if (unset(s, 4, f[4])) f[4] = f[2] + step;
            if (unset(s, 5, f[5])) f[5] = step;
        },
        .sffm => {
            if (s.given & (1 << 2) == 0) f[2] = 5.0 / stop;
            if (unset(s, 4, f[4])) f[4] = 500.0 / stop;
        },
        .pwl, .am => {},
    }
    return null;
}

/// How many sources a pwl of `points` points (0 for no pwl) continues in
/// past the first's `pwl_cap`: segment g (1, 2, ...) starts on point 63g, and one
/// starts while a point follows its start (net_waves.zig `pwlTail`).
pub fn segments(points: u32) u32 {
    assert(pwl_cap >= 2);
    if (points <= pwl_cap) return 0;
    assert(points - 1 + pwl_cap - 2 > points);
    return (points - 1 + pwl_cap - 2) / (pwl_cap - 1) - 1;
}

/// The first point and the point count of segment `g` of a pwl of
/// `points` points: segment 0 is the statement's own source.
pub fn segment(g: u32, points: u32) [2]u32 {
    assert(g <= segments(points));
    const start = g * (pwl_cap - 1);
    assert(start < points);
    return .{ start, @min(pwl_cap, points - start) };
}

/// Whether `r` may start a pwl's repeat, `pts` its points as time then
/// value: one of its times, before its last, and no tail to split
/// (net_sources.zig:158-170, net_waves.zig:202-205).
pub fn repeats(pts: []const f64, r: f64, segs: u32) bool {
    assert(pts.len >= 2 and pts.len % 2 == 0);
    var on = false;
    var i: usize = 0;
    // Bound: one pass per point.
    while (i < pts.len) : (i += 2) on = on or pts[i] == r;
    assert(i == pts.len);
    return segs == 0 and on and r < pts[pts.len - 2];
}

// ---- private ----

/// Whether argument `k` of the wave is left out or 0, its value `x`.
fn unset(s: Shape, comptime k: u3, x: f64) bool {
    assert(s.wave != null and s.wave != .pwl);
    assert(k < 8);
    return s.given & (@as(u8, 1) << k) == 0 or x == 0;
}

/// How many device fields wave `w`'s arguments write (`fieldsOf`).
fn written(comptime w: Wave, comptime current: bool) u32 {
    comptime var n: u32 = 0;
    inline for (comptime fieldsOf(w, current)) |f| n += @intFromBool(f[0].len > 0);
    assert(n >= 3);
    assert(n <= 8);
    return n;
}
