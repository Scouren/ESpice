//! The `.model` statements of a deck and the master a modelled instance
//! names. In: the `template.Compiler` of the template being compiled,
//! the device table and the template's `.model` statements; per
//! instance, the master's name. Out: per statement a `TModel` row with
//! its family's device row and its settings as `Templates.keys` rows
//! (its polarity write first, a reserved key as `reserved_base + k`
//! and, where the row declares it, as its own write too);
//! its problems kept in `Templates.model_diags` and reported the first
//! time an instance asks for it, so a model no instance uses is never
//! reported; per modelled instance a run of candidate models in
//! `Templates.cands`: its template's bins, the exact model, the top
//! level's bins. `variants.zig` makes the `core.Design` models.
//! Cites: docs/using/language.md "Models" (families, `type=`, `level=`,
//! the multiplier), "Subcircuits" (a body's own model);
//! "Models" (bins); handoff/spec/E7-models.md sections 2.1, 2.2 and
//! 2.5; the old passes: src/frontend/Netlist/reader_models.zig:128-160
//! (a bin is an M card's `base.N`, a local set's fallbacks),
//! src/frontend/lang/model.zig:95-126 (`missing_key` and
//! `unknown_family` on `type=`, `retired` on `level=`),
//! src/frontend/Circuit/net_devices.zig:203-208 (`to_mfactor`),
//! net_cards.zig:86-89 (the keys no card binds), and the binder's
//! `polarityWrite` (src/device/catalog/binder.zig:129).
//!
//! Contents:
//! - `pub const reserved`, `pub const reserved_base`, `pub const later`, `pub const geometry`
//! - `pub const TModel = struct`, `pub const TypeWrite = struct`, `pub const Found = struct`
//! - `pub fn compile(c: *template.Compiler, devices: anytype, t: u32, stmts: []const u32) Allocator.Error!void`
//! - `pub fn master(c: *template.Compiler, devices: anytype, t: u32, name: u32, stmt: u32) Allocator.Error!?Found`
//! - `pub fn multiplierOf(row: anytype) ?core.design.ParamId`
//! - `pub fn typeWrite(row: anytype, word: []const u8) ?TypeWrite`
//! - `pub fn isBinOf(name: []const u8, base: []const u8) bool`

const std = @import("std");
const core = @import("core");
const rows = @import("../esp/rows.zig");
const expr = @import("../esp/expr.zig");
const template = @import("template.zig");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const ParamId = core.design.ParamId;

/// The keys a `.model` takes for the frontend: the bin bounds and the
/// SOA limits, whose one reader is the SOA check (net_cards.zig:86-89).
/// Key k is kept as the key row `reserved_base + k`. A row that declares
/// the key also takes it as its own write, as the legacy binds it: bsim4
/// and the CMC resistors declare the bounds (bsim4va.va:748-763,
/// r2_cmc.va:760-771).
pub const reserved = [_][]const u8{ "lmin", "lmax", "wmin", "wmax", "vgs_max", "vgd_max", "vgb_max", "vds_max", "vbs_max", "vbd_max", "vbe_max", "vbc_max", "vce_max", "bv_max" };

/// `Key.key` of reserved key 0; no ordinal, slot, plan value or
/// `template.multiplier` reaches it.
pub const reserved_base: u32 = rows.none - 16;

/// The families the guide documents that no device row elaborates yet:
/// a `.model` of one is `not_expressible`, not `unknown_family`.
pub const later = [_][]const u8{ "ltra", "cpl", "urc", "sparam", "wline", "opt", "mosra" };

/// The instance keys `.option scale` multiplies on a row whose card
/// letter is 'm' (reader_finish.zig:94-97): lengths, then the two areas,
/// which it multiplies twice.
pub const geometry = [_][]const u8{ "l", "w", "pd", "ps", "sa", "sb", "sd", "ad", "as" };

/// One `.model` statement, compiled once in its template. Cold.
pub const TModel = struct {
    stmt: u32,
    /// Its family's device row; `rows.none` when refused.
    dev: u32,
    /// The template whose statement it is: 0 for the top level.
    template: u32,
    /// Its settings: rows `keys..keys + n_keys` of `Templates.keys`.
    keys: u32,
    n_keys: u32,
    /// The first of its refusals in `Templates.model_diags`; they run to
    /// the next row's.
    diags: u32,
};

/// The write a `type=` word makes: +1 for the first word of its
/// family's pair, -1 for the second, into its polarity parameter.
pub const TypeWrite = struct { param: ParamId, value: f64 };

/// A modelled instance's master: the device row of its candidates and
/// their run in `Templates.cands`, `tiers[0] + tiers[1] + tiers[2]` long
/// (local bins, the exact model, global bins). `dev` is `rows.none` for
/// a model refused at its statement.
pub const Found = struct { dev: u32, cands: u32, tiers: [3]u32 };

comptime {
    assert(@sizeOf(TModel) == 24);
    assert(reserved.len <= 16);
}

/// Appends a `TModel` row for each `.model` statement of `stmts`, the
/// statements of template `t` (another kind is skipped), with its
/// settings as rows of `Templates.keys`. A family that is no row's
/// `family` (case ignored) is `unknown_family`, one of `later`
/// `not_expressible`, each with the word as argument. On a family with a
/// polarity, `type=` is a word or a string `typeWrite` maps (else
/// `unknown_family` with the value: a number's text, else no argument),
/// written first; a missing one is `missing_key` `type`. A reserved key
/// is kept, and written as well where the row declares it; `level=` on a
/// row with no `level` is `retired`; `mfactor`, the row's multiplier and
/// a key it does not declare are `unknown_parameter`. A value is
/// `Compiler.value`'s, a tolerance its nominal; a list or a string, and a
/// value that reads `temper` or a swept name, is `not_expressible`, its
/// argument the key. A bin (a row whose card letter is 'm', named
/// `base.<digits>`) without all four of `lmin lmax wmin wmax` is
/// `missing_key`, the first missing. Every problem goes to
/// `Templates.model_diags`, for `master` to report.
pub fn compile(c: *template.Compiler, devices: anytype, t: u32, stmts: []const u32) Allocator.Error!void {
    const deck = c.deck;
    assert(t < c.out.list.len);
    for (stmts) |s| {
        if (deck.stmts.items(.kind)[s] != rows.Kind.of(.model)) continue;
        const m = deck.row(.model, s);
        const before = c.out.diags.items.len;
        const keys: u32 = @intCast(c.out.keys.len);
        const dev = try family(c, devices, s, m.family.n);
        if (dev != rows.none) try settings(c, &devices[dev], s, m.params);
        if (dev != rows.none and devices[dev].card_letter == 'm') try bounds(c, s, keys);
        const diags: u32 = @intCast(c.out.model_diags.items.len);
        try c.out.model_diags.appendSlice(c.arena, c.out.diags.items[before..]);
        c.out.diags.shrinkRetainingCapacity(before);
        if (t == 0) c.asked[@backingInt(m.name.n)] = @intCast(c.out.models.len);
        try c.out.models.append(c.arena, .{ .stmt = s, .dev = dev, .template = t, .keys = keys, .n_keys = @intCast(c.out.keys.len - keys), .diags = diags });
        try c.told.append(c.arena, false);
        assert(c.told.items.len == c.out.models.len);
    }
}

/// The master `name` names in template `t`, asked by instance statement
/// `stmt`: `t`'s own `.model` of that name; else `t`'s bins of base
/// `name` (tier 0), then the top level's `.model` `name` (tier 1), else
/// its bins (tier 2); null when it names none. Candidates on more than
/// one device row are `wrong_kind` at `stmt`, and `dev` is then
/// `rows.none`. The first ask of a model reports its problems. One run
/// of `Templates.cands` per template and name.
pub fn master(c: *template.Compiler, devices: anytype, t: u32, name: u32, stmt: u32) Allocator.Error!?Found {
    assert(c.deck.stmts.items(.kind)[stmt] == .instance);
    assert(name < c.asked.len);
    const memo = try c.found.getOrPut(c.arena, .{ t, name });
    if (memo.found_existing) return if (memo.value_ptr.cands == rows.none) null else memo.value_ptr.*;
    memo.value_ptr.* = .{ .dev = rows.none, .cands = rows.none, .tiers = .{ 0, 0, 0 } };
    const start: u32 = @intCast(c.out.cands.items.len);
    var tiers: [3]u32 = .{ 0, 0, 0 };
    if (local(c, t, name)) |row| {
        try c.out.cands.append(c.arena, row);
        tiers[1] = 1;
    } else {
        if (t != 0) tiers[0] = try bins(c, devices, t, name);
        if (top(c, name)) |row| try c.out.cands.append(c.arena, row);
        tiers[1] = @intCast(c.out.cands.items.len - start - tiers[0]);
        if (tiers[1] == 0) tiers[2] = try bins(c, devices, 0, name);
    }
    const run = c.out.cands.items[start..];
    if (run.len == 0) return null;
    const devs = c.out.models.items(.dev);
    for (run) |r| try tell(c, r);
    const one = for (run) |r| {
        if (devs[r] != devs[run[0]]) break false;
    } else true;
    if (!one) try c.report(.wrong_kind, stmt, name);
    memo.value_ptr.* = .{ .dev = if (one) devs[run[0]] else rows.none, .cands = start, .tiers = tiers };
    return memo.value_ptr.*;
}

/// The ordinal an instance's or a subcircuit's `m` writes on device row
/// `row` (the legacy `to_mfactor`, net_devices.zig:203-208): `mfactor`
/// when the row's own `m` is its card's (`card_m`: a diode's grading, an
/// HFET's knee), else `m`, else `mfactor`; null for none.
pub fn multiplierOf(row: anytype) ?ParamId {
    const m = row.resolve("m");
    if (row.card_m != .none and m != null and m.? == row.card_m) return row.resolve("mfactor");
    return m orelse row.resolve("mfactor");
}

/// The write the `type=` word `word` makes on row `row`, case ignored;
/// null for a row with no polarity and for a word not of its pair.
/// Equal to `binder.polarityWrite` over lowercase words.
pub fn typeWrite(row: anytype, word: []const u8) ?TypeWrite {
    const words: [2][]const u8 = switch (row.polarity) {
        .none => return null,
        .np => .{ "n", "p" },
        .bjt => .{ "npn", "pnp" },
    };
    assert(row.polarity_param != .none);
    if (std.ascii.eqlIgnoreCase(word, words[0])) return .{ .param = row.polarity_param, .value = 1 };
    if (std.ascii.eqlIgnoreCase(word, words[1])) return .{ .param = row.polarity_param, .value = -1 };
    return null;
}

/// Whether `name` is `base.<digits>`, case ignored (reader_models.zig:
/// 136: the suffix reads as a whole number).
pub fn isBinOf(name: []const u8, base: []const u8) bool {
    if (base.len == 0 or name.len < base.len + 2 or name[base.len] != '.') return false;
    if (!std.ascii.eqlIgnoreCase(name[0..base.len], base)) return false;
    for (name[base.len + 1 ..]) |ch| {
        if (!std.ascii.isDigit(ch)) return false;
    }
    return true;
}

// ---- private ----

/// The device row whose family is `word`, case ignored; else
/// `rows.none`, with `not_expressible` (a `later` family) or
/// `unknown_family` reported at `stmt`.
fn family(c: *template.Compiler, devices: anytype, stmt: u32, word: core.Name) Allocator.Error!u32 {
    const text = c.deck.names.str(word);
    assert(text.len > 0);
    for (devices, 0..) |*d, k| {
        if (d.family.len > 0 and std.ascii.eqlIgnoreCase(d.family, text)) return @intCast(k);
    }
    const code: core.diag.Code = for (later) |l| {
        if (std.ascii.eqlIgnoreCase(l, text)) break .not_expressible;
    } else .unknown_family;
    try c.report(code, stmt, @backingInt(word));
    return rows.none;
}

/// Appends the settings `params` of `.model` statement `stmt` on device
/// row `d` (`compile` states the rules).
fn settings(c: *template.Compiler, d: anytype, stmt: u32, params: anytype) Allocator.Error!void {
    const deck = c.deck;
    assert(deck.stmts.items(.kind)[stmt] == rows.Kind.of(.model));
    if (d.polarity != .none) try polarity(c, d, stmt, params);
    for (0..params.len) |k| {
        const kv = deck.item(@TypeOf(params), params, @intCast(k));
        const text = deck.names.str(kv.key.n);
        const arg = @backingInt(kv.key.n);
        if (d.polarity != .none and std.ascii.eqlIgnoreCase(text, "type")) continue;
        const ordinal = ordinalOf(d, text) catch |e| {
            try c.report(if (e == error.Retired) .retired else .unknown_parameter, stmt, arg);
            continue;
        };
        const bits = switch (kv.val) {
            .a => |call| call.tol.value.v,
            .b => |rest| switch (rest) {
                .a => 0,
                .b => |either| switch (either) {
                    .a => 0,
                    .b => |e| e.v,
                },
            },
        };
        if (bits == 0) try c.report(.not_expressible, stmt, arg);
        if (bits == 0) continue;
        const v = try c.value(stmt, bits) orelse continue;
        const r = core.expr.reads(c.declared.scope.kept.items[v.tape.start..][0..v.tape.len]);
        if (r.live or r.temper) try c.report(.not_expressible, stmt, arg);
        if (r.live or r.temper) continue;
        try c.out.keys.append(c.arena, .{ .key = ordinal, .number = v.number, .tape = v.tape });
        const own = if (ordinal >= reserved_base) d.resolve(text) else null;
        if (own) |id| try c.out.keys.append(c.arena, .{ .key = @backingInt(id), .number = v.number, .tape = v.tape });
    }
}

/// Appends the polarity write of `.model` statement `stmt` on row `d`,
/// from its first `type=`, or reports why not.
fn polarity(c: *template.Compiler, d: anytype, stmt: u32, params: anytype) Allocator.Error!void {
    const deck = c.deck;
    assert(d.polarity != .none);
    const val = for (0..params.len) |k| {
        const kv = deck.item(@TypeOf(params), params, @intCast(k));
        if (std.ascii.eqlIgnoreCase(deck.names.str(kv.key.n), "type")) break kv.val;
    } else return c.report(.missing_key, stmt, @backingInt(try deck.names.intern(c.arena, "type")));
    // The word: a bare name or a string. Anything else is refused with
    // its text: a number's, as written to the shortest form; an
    // expression's is not kept, so it has no argument.
    var word: ?[]const u8 = null;
    var arg: u32 = 0;
    if (val == .b and val.b == .b) switch (val.b.b) {
        .a => |s| word = deck.text(template.diagAt(deck, .unknown_family, stmt, 0).file, s),
        .b => |e| {
            const v: expr.Val = @bitCast(e.v);
            if (v.tag == .name) word = deck.names.str(@fromBackingInt(v.ix));
            if (deck.number(e.v)) |n| arg = @backingInt(try deck.names.intern(c.arena, try std.fmt.allocPrint(c.arena, "{d}", .{n.value})));
        },
    };
    const w = if (word) |text| typeWrite(d, text) else null;
    if (w == null and word != null) arg = @backingInt(try deck.names.intern(c.arena, word.?));
    if (w == null) return c.report(.unknown_family, stmt, arg);
    try c.out.keys.append(c.arena, .{ .key = @backingInt(w.?.param), .number = w.?.value });
}

/// The key row of the `.model` key `text` on row `d`: a reserved key's
/// `reserved_base + k`, else the ordinal the row declares.
fn ordinalOf(d: anytype, text: []const u8) error{ Retired, Unknown }!u32 {
    for (reserved, 0..) |r, k| {
        if (std.ascii.eqlIgnoreCase(text, r)) return reserved_base + @as(u32, @intCast(k));
    }
    if (std.ascii.eqlIgnoreCase(text, "mfactor")) return error.Unknown;
    const id = d.resolve(text) orelse return if (std.ascii.eqlIgnoreCase(text, "level")) error.Retired else error.Unknown;
    if (id == multiplierOf(d)) return error.Unknown;
    return @backingInt(id);
}

/// Template `t`'s own `.model` named `name`, else null. While `t`'s
/// instances compile its models are the last rows of `Templates.models`.
fn local(c: *template.Compiler, t: u32, name: u32) ?u32 {
    const ts = c.out.models.items(.template);
    const stmts = c.out.models.items(.stmt);
    if (t == 0) return null;
    var r = ts.len;
    // Bound: one pass per model row of `t`.
    while (r > 0 and ts[r - 1] == t) : (r -= 1) {
        if (@backingInt(c.deck.row(.model, stmts[r - 1]).name.n) == name) return @intCast(r - 1);
    }
    return null;
}

/// The top level's `.model` named `name`, else null.
fn top(c: *template.Compiler, name: u32) ?u32 {
    const s = c.declared.master[name];
    if (s == rows.none or c.deck.stmts.items(.kind)[s] != rows.Kind.of(.model)) return null;
    assert(c.asked[name] < c.out.models.len);
    return c.asked[name];
}

/// Appends to `Templates.cands` template `t`'s bins of base `name`, in
/// statement order: its `.model`s named `name.<digits>` whose row's card
/// letter is 'm', or refused at their statement; returns how many. The
/// top level's rows come first; `t`'s, while it compiles, last.
fn bins(c: *template.Compiler, devices: anytype, t: u32, name: u32) Allocator.Error!u32 {
    const ts = c.out.models.items(.template);
    const base = c.deck.names.str(@fromBackingInt(name));
    var r: usize = if (t == 0) 0 else ts.len;
    var n: u32 = 0;
    // Bound: back to `t`'s first row, then one pass over `t`'s rows.
    while (t != 0 and r > 0 and ts[r - 1] == t) r -= 1;
    while (r < ts.len and ts[r] == t) : (r += 1) {
        const dev = c.out.models.items(.dev)[r];
        if (!isBinOf(c.deck.names.str(c.deck.row(.model, c.out.models.items(.stmt)[r]).name.n), base)) continue;
        if (dev != rows.none and devices[dev].card_letter != 'm') continue;
        try c.out.cands.append(c.arena, @intCast(r));
        n += 1;
    }
    return n;
}

/// Reports `missing_key` at `.model` statement `stmt`, the first of
/// `lmin lmax wmin wmax` its key rows `keys..` do not give, when its name
/// is a bin's.
fn bounds(c: *template.Compiler, stmt: u32, keys: u32) Allocator.Error!void {
    const name = c.deck.names.str(c.deck.row(.model, stmt).name.n);
    const dot = std.mem.findScalarLast(u8, name, '.') orelse return;
    if (!isBinOf(name, name[0..dot])) return;
    for (reserved[0..4], 0..) |bound, k| {
        if (std.mem.findScalar(u32, c.out.keys.items(.key)[keys..], reserved_base + @as(u32, @intCast(k))) == null) {
            return c.report(.missing_key, stmt, @backingInt(try c.deck.names.intern(c.arena, bound)));
        }
    }
}

/// Reports model row `row`'s problems, the first time it is asked for.
fn tell(c: *template.Compiler, row: u32) Allocator.Error!void {
    const first = c.out.models.items(.diags)[row];
    const end = if (row + 1 < c.out.models.len) c.out.models.items(.diags)[row + 1] else c.out.model_diags.items.len;
    assert(first <= end);
    if (c.told.items[row]) return;
    c.told.items[row] = true;
    try c.out.diags.appendSlice(c.arena, c.out.model_diags.items[first..end]);
}
