//! The elaborator's spine: a deck's rows to the tables the device module,
//! the analysis and the output are handed. In: a deck read with no error
//! (`esp/root.zig` `parse`). Out: `Elaborated`: `core.Design`,
//! `core.Plan`, `core.Report` and every problem as a `core.Diag` row. One
//! stage so far, `declare`; each later stage is one more call here.
//! Cites: docs/using/language.md "What is checked, and when" (what needs
//! the whole deck is checked when the circuit is built).
//!
//! Contents:
//! - `pub const Elaborated = struct`
//! - `pub fn elaborate(arena: Allocator, deck: *const Deck) Allocator.Error!Elaborated`

const std = @import("std");
const core = @import("core");
const rows = @import("../esp/rows.zig");
const declare = @import("declare.zig");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Deck = rows.Deck;

/// What `elaborate` returns. When `diags` holds an error
/// (`core.diag.hasError`) the deck does not simulate and the other three
/// are not to be used.
pub const Elaborated = struct {
    design: core.Design = .{},
    plan: core.Plan = .{},
    report: core.Report = .{},
    /// Every problem elaboration found, in the order found. The reader's
    /// own rows stay in `Deck.diags`.
    diags: []const core.Diag = &.{},
};

/// Elaborates `deck`. All memory is `arena`'s, which must outlive the
/// result; a name in the result is an id of `deck.names`, the pool that
/// travels beside it. Fails only with `OutOfMemory`: a problem of the
/// deck is a row of `Elaborated.diags`. Asserts that `deck` read with no
/// error row (`core.diag.hasError`).
pub fn elaborate(arena: Allocator, deck: *const Deck) Allocator.Error!Elaborated {
    assert(deck.files.len >= 1);
    assert(!core.diag.hasError(deck.diags.items));
    const declared = try declare.declare(arena, deck);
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
    return out;
}
