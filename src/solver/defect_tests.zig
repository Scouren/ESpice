//! Regression tests of solver defects found by review: each was red before
//! its fix. In: small written-out systems. Out: nothing. Every test names
//! its oracle in its first comment.
//!
//! Contents (test fixtures only): none

const std = @import("std");
const testing = std.testing;
const num = @import("core").numerics;
const direct = @import("direct.zig");

test "Solver.reset: admitted_lanes returns to 0, as on a fresh solver" {
    // Oracle: the state `init` leaves, read off the fresh solver below (0);
    // `reset`'s doc promises that state. Non-zero before the reset is
    // observed, not assumed: one replay with two LU threads judges the
    // pivot epoch.
    const gpa = testing.allocator;
    // The 4-node ring of direct.zig's tests: the general LU.
    const col_ptr = [_]u32{ 0, 3, 6, 9, 12 };
    const row_idx = [_]u32{ 0, 1, 3, 0, 1, 2, 1, 2, 3, 0, 2, 3 };
    var vals = [_]f64{ 4, 1, 1, 1, 4, 1, 1, 4, 1, 1, 1, 4 };
    var threaded = std.Io.Threaded.init(gpa, .{ .async_limit = .nothing });
    defer threaded.deinit();
    const exec: num.Execution = .{ .io = threaded.io(), .lu_threads = 2 };
    var s = try direct.Solver.init(gpa, 4, &col_ptr, &row_idx, null, .{});
    defer s.deinit();
    try testing.expectEqual(@as(u32, 0), s.admitted_lanes);
    try s.factor(&vals, exec);
    vals[0] = 5;
    try s.factor(&vals, exec);
    try testing.expect(s.admitted_lanes != 0);
    try s.reset(null);
    try testing.expectEqual(@as(u32, 0), s.admitted_lanes);
}
