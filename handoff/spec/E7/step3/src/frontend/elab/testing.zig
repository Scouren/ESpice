//! Test support of the elaborator: no product code. In: a scope and a
//! span of the rows it keeps; one instance's parameter values. Out: the
//! rows as words a test compares, the environment `core.expr.eval` reads
//! those values through, and a small device table in place of the
//! catalog's.
//! Cites: none.
//!
//! Contents:
//! - `pub const Frame`: `leaf`, `draw`
//! - `pub const Fake`: `resolve`; `pub const fakes`, `pub const sources`
//! - `pub fn words(a: std.mem.Allocator, s: *const globals.Scope, span: core.expr.Span) ![]const u8`

const std = @import("std");
const core = @import("core");
const globals = @import("globals.zig");

/// What a tape reads of one instance of a subcircuit: `slots[k]` is the
/// value of its parameter slot k. Every other leaf is NaN, and a
/// distribution is its nominal.
pub const Frame = struct {
    slots: []const f64,

    /// The value of leaf row `op`: a `slot`'s value, NaN for any other.
    pub fn leaf(f: Frame, op: core.expr.Op, index: usize) f64 {
        _ = index;
        return if (op.code == .slot) f.slots[op.a] else std.math.nan(f64);
    }

    /// The nominal value of a distribution call, `args[0]`.
    pub fn draw(f: Frame, index: usize, code: core.expr.Code, args: []const f64) f64 {
        _ = .{ f, index, code };
        return args[0];
    }
};

/// A device as the catalog's `Descriptor` shows it: the fields and the
/// method the elaborator reads. A key's ordinal is its place in `keys`;
/// an array's elements after its first are keys "", which no card names.
pub const Fake = struct {
    /// The model's name, "" for a row only its primitive selects.
    name: []const u8 = "",
    primitive: []const u8,
    pins_shown: u8,
    pins_required: u8,
    keys: []const []const u8,
    /// A model's fields (`models.zig`): the `.model` family that selects
    /// the row, "" for none; which `type` words it takes and the
    /// parameter they write; the ordinal its card's `m` is (a grading or
    /// a knee, not the multiplier); its legacy card letter.
    family: []const u8 = "",
    polarity: enum { none, np, bjt } = .none,
    polarity_param: core.design.ParamId = .none,
    card_m: core.design.ParamId = .none,
    card_letter: u8 = 0,

    /// The ordinal of `key`, its place in `keys`; null for none.
    pub fn resolve(d: *const Fake, key: []const u8) ?core.design.ParamId {
        for (d.keys, 0..) |k, i| {
            const id: core.design.ParamId = @fromBackingInt(@as(u16, @intCast(i)));
            if (std.mem.eql(u8, k, key)) return id;
        }
        return null;
    }
};

/// The tests' device table, rows 0 to 25. The resistor writes `noisy`,
/// as a port's z0 resistor needs (`expand.zig`). Every row that may take a
/// multiplier has one, so which devices take the product above them is
/// decided by the expansion's rule alone: `vcvs` and `vsource` have an
/// `mfactor` and still take none. `vccs` has its own `m`; `inductor`
/// has neither, and shows three pins where it needs two. Rows 8 to 10
/// show the pins select.zig leaves a current-controlled source and a
/// mutual inductance (their hidden ones are `device.build`'s); rows 11 to
/// 14 are the filter devices, by model name, with models/vcvs_laplace.va's
/// nine-element arrays and vcvs_delay.va's `td`; rows 15 to 18 the
/// behavioural source's four devices in the catalog's order, `bsource`,
/// `bsource_d`, `bsource_di`, `bsource_i`, with models/bsource.va's
/// parameters (`bsource_keys`), `bsource` without `tc2`, so a key
/// resolved on the wrong row shows. Rows 19 to 25 are models by family
/// (handoff/spec/E7-models.md section 6): a diode whose `m` is its
/// grading, a Gummel-Poon BJT whose substrate pin is optional, a level-1
/// MOSFET with models/mos1.va's geometry (no `nf`), an HFET whose `m` is
/// its knee, a varactor whose `type` is a number, a modelled inductor,
/// and a BSIM4 with models/bsim4va.va's `nf` and bin bounds; each named
/// as its model, its family as the `.model` writes it.
pub const fakes = [_]Fake{
    .{ .primitive = "resistor", .pins_shown = 2, .pins_required = 2, .keys = &.{ "r", "tc1", "mfactor", "noisy" } },
    .{ .primitive = "capacitor", .pins_shown = 2, .pins_required = 2, .keys = &.{ "c", "mfactor" } },
    .{ .primitive = "vcvs", .pins_shown = 4, .pins_required = 4, .keys = &.{ "gain", "mfactor" } },
    .{ .primitive = "vccs", .pins_shown = 4, .pins_required = 4, .keys = &.{ "gain", "m" } },
    .{ .primitive = "vsource", .pins_shown = 2, .pins_required = 2, .keys = &.{ "dc", "mfactor" } },
    .{ .primitive = "isource", .pins_shown = 2, .pins_required = 2, .keys = &.{ "dc", "mfactor" } },
    .{ .primitive = "inductor", .pins_shown = 3, .pins_required = 2, .keys = &.{"l"} },
    .{ .primitive = "tline", .pins_shown = 4, .pins_required = 4, .keys = &.{ "z0", "td", "f", "nl" } },
    .{ .primitive = "cccs", .pins_shown = 2, .pins_required = 2, .keys = &.{ "gain", "m" } },
    .{ .primitive = "ccvs", .pins_shown = 2, .pins_required = 2, .keys = &.{"gain"} },
    .{ .primitive = "mutual", .pins_shown = 0, .pins_required = 0, .keys = &.{"k"} },
    .{ .name = "vcvs_laplace", .primitive = "", .pins_shown = 4, .pins_required = 4, .keys = &laplace_keys },
    .{ .name = "vccs_laplace", .primitive = "", .pins_shown = 4, .pins_required = 4, .keys = &laplace_keys },
    .{ .name = "vcvs_delay", .primitive = "", .pins_shown = 4, .pins_required = 4, .keys = &.{ "gain", "td", "mfactor" } },
    .{ .name = "vccs_delay", .primitive = "", .pins_shown = 4, .pins_required = 4, .keys = &.{ "gain", "td", "mfactor" } },
    .{ .name = "bsource", .primitive = "bsource", .pins_shown = 2, .pins_required = 2, .keys = &([_][]const u8{"tc1"} ++ bsource_keys[2..].*) },
    .{ .name = "bsource_d", .primitive = "", .pins_shown = 2, .pins_required = 2, .keys = &bsource_keys },
    .{ .name = "bsource_di", .primitive = "", .pins_shown = 2, .pins_required = 2, .keys = &bsource_keys },
    .{ .name = "bsource_i", .primitive = "", .pins_shown = 2, .pins_required = 2, .keys = &bsource_keys },
    .{ .name = "diode", .primitive = "", .pins_shown = 2, .pins_required = 2, .keys = &.{ "is", "n", "m", "mfactor", "off", "level" }, .family = "diode", .card_m = @fromBackingInt(2), .card_letter = 'd' },
    .{ .name = "gummel_poon", .primitive = "", .pins_shown = 4, .pins_required = 3, .keys = &.{ "type", "is", "bf", "vaf", "m" }, .family = "gummel_poon", .polarity = .bjt, .polarity_param = @fromBackingInt(0), .card_letter = 'q' },
    .{ .name = "mos1", .primitive = "", .pins_shown = 4, .pins_required = 4, .keys = &.{ "type", "vto", "kp", "l", "w", "ad", "as", "m" }, .family = "mos1", .polarity = .np, .polarity_param = @fromBackingInt(0), .card_letter = 'm' },
    .{ .name = "hfet1", .primitive = "", .pins_shown = 3, .pins_required = 3, .keys = &.{ "type", "m", "mfactor" }, .family = "hfet1", .polarity = .np, .polarity_param = @fromBackingInt(0), .card_m = @fromBackingInt(1), .card_letter = 'z' },
    .{ .name = "mosvar", .primitive = "", .pins_shown = 3, .pins_required = 3, .keys = &.{ "type", "typep" }, .family = "mosvar" },
    .{ .name = "inductor", .primitive = "", .pins_shown = 2, .pins_required = 2, .keys = &.{ "l", "tc1", "m" }, .family = "inductor", .card_letter = 'l' },
    .{ .name = "bsim4va", .primitive = "", .pins_shown = 4, .pins_required = 4, .keys = &.{ "type", "u0", "l", "w", "nf", "ad", "as", "lmin", "lmax", "wmin", "wmax", "m" }, .family = "bsim4", .polarity = .np, .polarity_param = @fromBackingInt(0), .card_letter = 'm' },
};

/// `fakes` with the source models' parameters on its `vsource` and
/// `isource` rows (rows 4 and 5): models/vsource.va's, in its order
/// (isource.va's are the same names), then the multiplier. A key's
/// ordinal is its place in this list.
pub const sources = blk: {
    var t = fakes;
    for (t[4..6]) |*row| row.keys = &source_keys;
    break :blk t;
};

/// The parameters of models/vcvs_laplace.va as the catalog numbers them:
/// `gain` 0, `num` 1 to 9, `den` 10 to 18, then the multiplier.
const laplace_keys = [_][]const u8{ "gain", "num", "", "", "", "", "", "", "", "", "den", "", "", "", "", "", "", "", "", "mfactor" };

/// The parameters of models/bsource.va as the catalog numbers them: the
/// temperature keys, `n_ops`, the three 64-element opcode arrays, the
/// 32 constants, then the multiplier.
const bsource_keys = blk: {
    var keys: [6 + 3 * 64 + 32 + 1][]const u8 = @splat("");
    keys[0..6].* = .{ "tc1", "tc2", "dtemp", "temp", "reciproctc", "n_ops" };
    for ([_][]const u8{ "op_code", "op_a", "op_b", "consts" }, 0..) |name, k| keys[6 + 64 * k] = name;
    keys[keys.len - 1] = "mfactor";
    break :blk keys;
};

/// The parameters of models/vsource.va and isource.va, as declared.
const source_keys = [_][]const u8{
    "dc",        "acmag",      "acphase",   "waveform",    "pulse_v1",    "pulse_v2", "pulse_td", "pulse_tr",
    "pulse_tf",  "pulse_pw",   "pulse_per", "pulse_phase", "sin_vo",      "sin_va",   "sin_freq", "sin_td",
    "sin_theta", "sin_phase",  "exp_v1",    "exp_v2",      "exp_td1",     "exp_tau1", "exp_td2",  "exp_tau2",
    "pwl_times", "pwl_values", "pwl_len",   "pwl_repeat",  "pwl_td",      "sffm_vo",  "sffm_va",  "sffm_fm",
    "sffm_mdi",  "sffm_fc",    "sffm_td",   "sffm_phasem", "sffm_phasec", "am_va",    "am_vo",    "am_mf",
    "am_fc",     "am_td",      "am_phasec", "am_phases",   "am_off",      "mfactor",
};

/// The rows `span` of `s.kept` as words separated by blanks: a constant
/// that is a whole number as that number, any other constant as `num`;
/// `slot` and `live` with their row; any other row as its code.
pub fn words(a: std.mem.Allocator, s: *const globals.Scope, span: core.expr.Span) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (s.kept.items[span.start..][0..span.len], 0..) |op, i| {
        if (i > 0) try out.append(a, ' ');
        const whole = op.code == .num and @floor(s.out.consts.items[op.a]) == s.out.consts.items[op.a] and @abs(s.out.consts.items[op.a]) < 1e15;
        switch (op.code) {
            .slot => try out.print(a, "slot{d}", .{op.a}),
            .live => try out.print(a, "live{d}", .{op.a}),
            else => if (whole) try out.print(a, "{d}", .{@as(i64, @intFromFloat(s.out.consts.items[op.a]))}) else try out.print(a, "{t}", .{op.code}),
        }
    }
    return out.items;
}
