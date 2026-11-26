//! Tests of `subtree.Plan`: its lanes plus the tail against the serial refactor, bitwise.
//! Test code only. In: nothing. Out: test verdicts. Cites nothing.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const SparseLu = @import("sparse_lu.zig").SparseLu;
const Plan = @import("subtree.zig").Plan;

// ---- private ----

/// The plan on `a` (lever C1 when `panels`) against the lever-off serial
/// refactor on `b`, bitwise, over random bordered block systems.
fn checkPlan(panels: bool) !void {
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x5b7);
    const rnd = prng.random();
    // `blocks` random sparse blocks of `bs` rows plus a border of `nb` rows
    // and columns coupled to every block: the components the plan deals out
    // and the tail it runs last.
    const blocks = 6;
    const bs = 40;
    const nb = 3;
    const n: u32 = blocks * bs + nb;
    var col_ptr: std.ArrayList(u32) = .empty;
    defer col_ptr.deinit(gpa);
    var row_idx: std.ArrayList(u32) = .empty;
    defer row_idx.deinit(gpa);
    try col_ptr.append(gpa, 0);
    for (0..n) |j| {
        const blk = j / bs;
        for (0..n) |i| {
            const ib = i / bs;
            const border = i >= blocks * bs or j >= blocks * bs;
            const keep = i == j or (border and rnd.float(f64) < 0.1) or (!border and ib == blk and rnd.float(f64) < 0.12);
            if (keep) try row_idx.append(gpa, @intCast(i));
        }
        try col_ptr.append(gpa, @intCast(row_idx.items.len));
    }
    const nnz = row_idx.items.len;
    const vals = try gpa.alloc(f64, nnz);
    defer gpa.free(vals);
    const fill = struct {
        fn f(cp: []const u32, ri: []const u32, v: []f64, rr: std.Random) void {
            for (0..cp.len - 1) |j| for (cp[j]..cp[j + 1]) |p| {
                v[p] = if (ri[p] == j) 4 + rr.float(f64) else rr.float(f64) - 0.5;
            };
        }
    }.f;
    const q = try gpa.alloc(u32, n);
    defer gpa.free(q);
    for (q, 0..) |*v, i| v.* = @intCast(i);
    var a = try SparseLu.init(gpa, n, col_ptr.items, q);
    defer a.deinit(gpa);
    var b = try SparseLu.init(gpa, n, col_ptr.items, q);
    defer b.deinit(gpa);
    a.runs_on = panels;
    fill(col_ptr.items, row_idx.items, vals, rnd);
    try a.factor(gpa, col_ptr.items, row_idx.items, vals, 1e-3);
    try b.factor(gpa, col_ptr.items, row_idx.items, vals, 1e-3);
    try testing.expect(a.tv.items.len == 0);
    try testing.expectEqual(panels, a.runs.run_ptr.items.len != 0);
    // Admitted regardless of `lu_runs.admit_share`: the panel lanes are
    // the code under test.
    a.runs.admitted = panels;
    var tail_steps: [n]u32 = undefined;
    const seen = try gpa.alloc(bool, n);
    defer gpa.free(seen);
    // The tail pipelined (no hop cost), then serial (a prohibitive one);
    // inline tasks and four real ones each.
    for ([_]u64{ 0, 1 << 40 }) |hop| for ([_]std.Io.Limit{ .nothing, .limited(4) }) |limit| {
        var plan = (try Plan.init(gpa, &a, col_ptr.items, 4, .{ .min_speedup = 0, .spawn = 0, .hop = hop })).?;
        defer plan.deinit(gpa);
        try testing.expect(plan.cut > 0 and plan.cut < n and plan.phases() >= 1);
        try testing.expectEqual(hop == 0, plan.done.len != 0);
        @memset(seen, false);
        for (plan.steps) |k| {
            try testing.expect(k < plan.cut and !seen[k]);
            seen[k] = true;
        }
        for (tail_steps[0 .. n - plan.cut], plan.cut..) |*k, step| k.* = @intCast(step);
        var threaded = std.Io.Threaded.init(gpa, .{ .async_limit = limit });
        defer threaded.deinit();
        for (0..5) |round| {
            fill(col_ptr.items, row_idx.items, vals, rnd);
            // Rounds 2 and 3 grow an L entry 1e20 past its pivot in the
            // first column that has one: in the first lane, then in the tail.
            const grow: []const u32 = switch (round) {
                2 => plan.steps[plan.lane_ptr[0]..plan.lane_ptr[1]],
                3 => tail_steps[0 .. n - plan.cut],
                else => &.{},
            };
            for (grow) |k| {
                var hit = false;
                for (col_ptr.items[q[k]]..col_ptr.items[q[k] + 1]) |p| if (a.prow[p] > k) {
                    vals[p] *= 1e20;
                    hit = true;
                };
                if (hit) break;
            }
            const ref = b.refactor(col_ptr.items, vals, 1e-12);
            const got = plan.run(&a, col_ptr.items, vals, 1e-12, threaded.io());
            if (ref) |_| {
                try got;
                try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(b.ux.items), std.mem.sliceAsBytes(a.ux.items));
                try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(b.udiag), std.mem.sliceAsBytes(a.udiag));
                try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(b.lx.items), std.mem.sliceAsBytes(a.lx.items));
                try testing.expectEqual(b.replay_mult.?, a.replay_mult.?);
                // The recorded max is the scan's, floored at 1.
                var scan: f64 = 1;
                for (0..n) |k| if (!b.scaled_pivot[k]) for (b.lx.items[b.lp[k]..b.lp[k + 1]]) |v| {
                    scan = @max(scan, @abs(v));
                };
                try testing.expectEqual(scan, b.replay_mult.?);
            } else |e| {
                try testing.expect(round == 2 or round == 3);
                try testing.expectError(e, got);
            }
            // The accumulators are clean after every run.
            for (plan.w) |v| try testing.expectEqual(0, v);
            for (a.w) |v| try testing.expectEqual(0, v);
        }
    };
}

test "Plan: lanes plus the serial tail are bitwise refactor, failures included" {
    try checkPlan(false);
}

test "Plan: with C1 panels, lanes plus the serial tail are bitwise refactor, failures included" {
    // Oracle: `b`, the lever-off serial refactor (`refactorColumns`).
    try checkPlan(true);
}
