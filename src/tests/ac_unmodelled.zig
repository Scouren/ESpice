//! `.sens ... ac` on a deck whose resistor carries an `ac=` value: the
//! override is bound through the batch's `param_layout` / `isolate_rows`
//! hooks (`Executor.bindAcOverrides`), so `acmatch.unmodelled` matches it
//! on its `.layout` path. Oracle: the rule "unsupported fails, never a
//! wrong number" (dy/dp of an `ac=` parameter is not in the planes, so it
//! gets no column), and the metamorphic control: the same deck without
//! `ac=` publishes `v(rl)`. The `[ac-unmodelled]` warning goes to std.log,
//! which the Problem API does not return, so only the columns are pinned.
const std = @import("std");
const decks = @import("deck.zig");
const t = std.testing;

test ".sens ac leaves out a resistor's ac= value and keeps every other column" {
    const head = "ac unmodelled\nvin in 0 dc 0 ac 1\nrs in b 50\ncl b 0 1p\n";
    const tail = ".sens v(b) ac lin 3 100meg 300meg\n.end\n";
    inline for (.{ "rl b 0 100 ac=200\n", "rl b 0 100\n" }, .{ false, true }) |rl, published| {
        const p = try decks.solve(head ++ rl ++ tail);
        defer p.deinit();
        const r = try decks.resultOf(p, .sens);
        try t.expect(r.is_complex);
        try t.expectEqual(@as(usize, 3), r.npoints);
        if (published) _ = try decks.column(r, "v(rl)") else try t.expectError(error.MissingColumn, decks.column(r, "v(rl)"));
        _ = try decks.column(r, "v(rs)");
        _ = try decks.column(r, "v(cl)");
    }
}
