//! The elaborator's spine: a deck's rows to the tables the device module,
//! the analysis and the output are handed. In: a deck read with no error
//! (`esp/root.zig` `parse`) and the device table. Out: `Elaborated`:
//! `core.Design`, `core.Plan`, `core.Report` and every problem as a
//! `core.Diag` row. Stages, each run only when the ones before it found
//! no error: `declare`, `template.compile`, `expand.expand`, then the
//! analyses. The rows binding gives names are filled after binding
//! (`publish.zig`). Until every statement is read, `Elaborated.unread`
//! names the first one no stage reads yet.
//! Cites: docs/using/language.md "What is checked, and when" (what needs
//! the whole deck is checked when the circuit is built), "Analyses"
//! (`.op`).
//!
//! Contents:
//! - `pub const Elaborated = struct`
//! - `pub fn elaborate(arena: Allocator, deck: *Deck, devices: anytype) Allocator.Error!Elaborated`

const std = @import("std");
const core = @import("core");
const rows = @import("../esp/rows.zig");
const declare = @import("declare.zig");
const template = @import("template.zig");
const expand = @import("expand.zig");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Deck = rows.Deck;

/// What `elaborate` returns. When `diags` holds an error
/// (`core.diag.hasError`) the deck does not simulate and the other
/// fields are not to be used.
pub const Elaborated = struct {
    design: core.Design = .{},
    plan: core.Plan = .{},
    report: core.Report = .{},
    /// Per batch of `design`, the statement each of its instances stands
    /// for (`expand.Expanded.stmts`).
    stmts: []const []const u32 = &.{},
    /// Every problem elaboration found, in the order found. The reader's
    /// own rows stay in `Deck.diags`.
    diags: []const core.Diag = &.{},
    /// The first statement, the top level's in include order and then
    /// each template's instances, that no stage reads yet: a directive
    /// other than `.title .param .func .model .subckt .global .option`
    /// and an `.op` with neither `at=` nor `sweep=`; an instance of a
    /// `mutual`, `cccs`, `ccvs`, `bsource` or `tline`; an instance that
    /// gives an optional setting other than a source's `dc`. `rows.none`
    /// when every statement is read. Publishing a deck with one would
    /// drop what that statement says.
    unread: u32 = rows.none,
};

/// Elaborates `deck` over the device table `devices` (`template.compile`
/// says what a row has: the catalog's `Descriptor`, or a test's). All
/// memory is `arena`'s, which must be the allocator `deck` was read with
/// (the flattened names join `deck.names`) and must outlive the result;
/// a name in the result is an id of `deck.names`. Fails only with
/// `OutOfMemory`: a problem of the deck is a row of `Elaborated.diags`.
/// Asserts that `deck` read with no error row (`core.diag.hasError`).
pub fn elaborate(arena: Allocator, deck: *Deck, devices: anytype) Allocator.Error!Elaborated {
    assert(deck.files.len >= 1);
    assert(!core.diag.hasError(deck.diags.items));
    var declared = try declare.declare(arena, deck);
    const o = declared.options;
    var out: Elaborated = .{ .diags = declared.diags };
    out.design.tnom_c = o.tnom_c;
    out.plan.defaults = o.defaults;
    out.report.title = declared.title;
    out.report.temp_c = o.defaults.temp_c;
    out.report.em_recovery = o.em_recovery;
    out.report.emir_file = o.emir_file;
    if (o.soa) out.report.soa.max_warns = o.max_warns;
    assert(out.report.soa.limits.len == 0);
    if (core.diag.hasError(out.diags)) return out;
    const tm = try template.compile(arena, deck, &declared, devices);
    out.diags = try std.mem.concat(arena, core.Diag, &.{ out.diags, tm.diags.items });
    if (core.diag.hasError(out.diags)) return out;
    const x = try expand.expand(expand.width, arena, deck, &declared, &tm, devices);
    out.diags = try std.mem.concat(arena, core.Diag, &.{ out.diags, x.diags });
    if (core.diag.hasError(out.diags)) return out;
    out.design = x.design;
    out.design.tnom_c = o.tnom_c;
    out.stmts = x.stmts;
    var queries: std.ArrayList(core.query.Query) = .empty;
    for (declared.order) |s| {
        if (deck.stmts.items(.kind)[s] == rows.Kind.of(.op)) try queries.append(arena, .{ .op = .{ .tol = o.defaults.tol } });
    }
    out.plan.queries = queries.items;
    out.unread = firstUnread(deck, declared.order, tm.insts.items(.stmt));
    assert(out.stmts.len == out.design.batches.len);
    return out;
}

// ---- private ----

/// The first statement of `order`, then of `insts`, that `reads` says no
/// stage reads yet; `rows.none` when there is none.
fn firstUnread(deck: *const Deck, order: []const u32, insts: []const u32) u32 {
    assert(order.len <= deck.stmts.len);
    assert(insts.len <= deck.stmts.len);
    for ([_][]const u32{ order, insts }) |stmts| {
        for (stmts) |s| if (!reads(deck, s)) return s;
    }
    return rows.none;
}

/// Whether a stage reads statement `stmt` (`Elaborated.unread` lists what
/// it reads).
fn reads(deck: *const Deck, stmt: u32) bool {
    assert(stmt < deck.stmts.len);
    const kind = deck.stmts.items(.kind)[stmt];
    if (kind.directive()) |d| return switch (d) {
        .title, .param, .func, .model, .subckt, .global, .option => true,
        .op => deck.row(.op, stmt).at == null and deck.row(.op, stmt).sweep == null,
        else => false, // else: the stages still to come read the rest
    };
    const i = deck.stmts.items(.row)[stmt];
    assert(kind == .instance);
    switch (deck.instances.items(.prim)[i]) {
        .mutual, .cccs, .ccvs, .bsource, .tline => return false,
        inline else => |p| {
            const s = deck.settings(p, i);
            const info = @typeInfo(@TypeOf(s)).@"struct";
            inline for (info.field_names, info.field_types) |name, F| {
                if (comptime @typeInfo(F) == .optional and !std.mem.eql(u8, name, "dc")) {
                    if (@field(s, name) != null) return false;
                }
            }
            return true;
        },
    }
}
