//! The elaborator's test root: the language twins of the docs examples
//! read by the reader, and every test file of `elab/`, in one binary. It
//! sits beside `esp/` and `elab/` because one module holds both: a file
//! of `elab/` imports the reader's by path. In: nothing. Out: nothing but
//! the tests. Run from the top of the worktree: the twins are read from
//! `tests/lang/examples/`.
//!
//! Contents: one test over the 25 twin files, and one `test` block that
//! names the test files of `elab/`.

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const esp = @import("esp/root.zig");

test "every language twin of the docs examples reads with no problem" {
    // Oracle: the reader, whose own tests pin every spelling the twins
    // use (esp/statements_test.zig, esp/regressions_test.zig,
    // esp/root_test.zig "every example of the language guide reads with
    // no problem"). Names are compared, never counts: the 25 files are
    // listed here, and each reads with no row at all, not even a warning.
    const names = [_][]const u8{
        "bjt_bias.esp",
        "cmos_inverter.esp",
        "controlled.esp",
        "diode_iv.esp",
        "diode_rectifier.esp",
        "divider.esp",
        "divider.esp.inc",
        "expressions.esp",
        "hdl_divider.esp",
        "include_lib.esp",
        "measure.esp",
        "models.esp.lib",
        "monte_agauss.esp",
        "monte_carlo.esp",
        "monte_sss.esp",
        "monte_tran.esp",
        "noise.esp",
        "opamp_subckt.esp",
        "periodic.esp",
        "rc_ic.esp",
        "rc_lowpass.esp",
        "sources.esp",
        "step_param.esp",
        "two_port.esp",
        "wcd_ota.esp",
    };
    try testing.expectEqual(25, names.len);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (names) |name| {
        const path = try std.fmt.allocPrint(a, "tests/lang/examples/{s}", .{name});
        const deck = try esp.parse(a, testing.io, .{ .path = path });
        for (deck.diags.items) |d| {
            const place = core.diag.lineCol(deck.files.items(.bytes)[@backingInt(d.file)], d.at);
            std.debug.print("{s}: file {d}, line {d}, column {d}: {t}\n", .{ name, @backingInt(d.file), place[0], place[1], d.code });
        }
        try testing.expectEqual(0, deck.diags.items.len);
        try testing.expect(deck.stmts.len >= 1);
    }
}

test {
    _ = @import("elab/declare_test.zig");
    _ = @import("elab/root_test.zig");
    _ = @import("elab/globals_test.zig");
    _ = @import("elab/template_test.zig");
    _ = @import("elab/expand_test.zig");
    _ = @import("elab/publish_test.zig");
    _ = @import("elab/sources_test.zig");
    _ = @import("elab/refs_test.zig");
    _ = @import("elab/filters_test.zig");
    _ = @import("elab/ports_test.zig");
    _ = @import("elab/tapes_test.zig");
    _ = @import("elab/models_test.zig");
}
