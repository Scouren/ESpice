//! Tests of `gcrodr.zig`. Oracles: a recomputed residual ||b - A x||,
//! plain GMRES(m) on the same systems for the operator-application count,
//! and the allocator's leak check.
//!
//! Contents (test fixtures only): `TestOp` (with `matvec` and `precond`)

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const num = @import("core").numerics;
const Gcrodr = @import("gcrodr.zig").Gcrodr;

/// A dense nonsymmetric test operator with a cluster of small eigenvalues,
/// the shape restarted GMRES stalls on, and a Jacobi preconditioner.
const TestOp = struct {
    n: usize,
    a: []f64,
    diag: []f64,
    pub fn matvec(self: *TestOp, v: []const f64, w: []f64) void {
        for (0..self.n) |i| {
            var s: f64 = 0;
            for (0..self.n) |j| s += self.a[i * self.n + j] * v[j];
            w[i] = s;
        }
    }
    pub fn precond(self: *TestOp, r: []f64) void {
        for (r, self.diag) |*e, dg| e.* /= dg;
    }
};

test "Gcrodr solves a sequence of drifting systems to tolerance, recycling cuts the operator applications" {
    const gpa = testing.allocator;
    const n = 120;
    var prng = std.Random.DefaultPrng.init(0x9c0d);
    const rnd = prng.random();
    const a = try gpa.alloc(f64, n * n);
    defer gpa.free(a);
    const base = try gpa.alloc(f64, n * n);
    defer gpa.free(base);
    const diag = try gpa.alloc(f64, n);
    defer gpa.free(diag);
    for (0..n) |i| for (0..n) |j| {
        base[i * n + j] = if (i == j) (if (i < 8) 1e-3 * @as(f64, @floatFromInt(i + 1)) else 1 + @as(f64, @floatFromInt(i)) / n) else 0.3 * (rnd.float(f64) - 0.5) / @sqrt(@as(f64, n));
    };
    const b = try gpa.alloc(f64, n);
    defer gpa.free(b);
    const x = try gpa.alloc(f64, n);
    defer gpa.free(x);
    const ax = try gpa.alloc(f64, n);
    defer gpa.free(ax);
    for (b) |*e| e.* = rnd.float(f64) - 0.5;
    var rec = try Gcrodr.init(gpa, n, 20, 8);
    defer rec.deinit(gpa);
    var plain = try @import("gmres.zig").Gmres.init(gpa, n, 20);
    defer plain.deinit(gpa);
    var total_rec: u32 = 0;
    var total_plain: u32 = 0;
    for (0..6) |step| {
        const drift = 1 + 0.01 * @as(f64, @floatFromInt(step));
        for (a, base) |*e, bv| e.* = bv * drift;
        for (diag, 0..) |*dg, i| dg.* = a[i * n + i] + 0.5;
        var op: TestOp = .{ .n = n, .a = a, .diag = diag };
        @memset(x, 0);
        const res = rec.solve(&op, b, x, 1e-10, 50);
        try testing.expect(res.converged);
        op.matvec(x, ax);
        for (ax, b) |*e, bv| e.* -= bv;
        try testing.expect(num.norm2(ax) <= 1e-9 * num.norm2(b));
        total_rec += res.iterations;
        @memset(x, 0);
        const pres = plain.solve(&op, b, x, 1e-10, 50);
        try testing.expect(pres.converged);
        total_plain += pres.iterations;
    }
    try testing.expect(rec.have > 0);
    try testing.expect(total_rec < total_plain);
}

test "Gcrodr returns at once on a zero right-hand side and on a start that already solves" {
    const gpa = testing.allocator;
    var rec = try Gcrodr.init(gpa, 3, 3, 1);
    defer rec.deinit(gpa);
    var a = [_]f64{ 2, 0, 0, 0, 3, 0, 0, 0, 4 };
    var diag = [_]f64{ 1, 1, 1 };
    var op: TestOp = .{ .n = 3, .a = &a, .diag = &diag };
    var x = [_]f64{ 1, 1, 1 };
    const zero = [_]f64{ 0, 0, 0 };
    try testing.expect(rec.solve(&op, &zero, &x, 1e-12, 3).converged);
    try testing.expectEqualSlices(f64, &zero, &x);
    const b = [_]f64{ 2, 3, 4 };
    x = .{ 1, 1, 1 };
    const res = rec.solve(&op, &b, &x, 1e-12, 3);
    try testing.expect(res.converged);
    try testing.expectEqual(@as(u32, 0), res.iterations);
}

test "Gcrodr.init frees what it took on every allocation failure" {
    // Oracle: std.testing.allocator's leak and double-free detection, each of
    // init's three allocations failing once.
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(gpa: Allocator) !void {
            var g = try Gcrodr.init(gpa, 9, 6, 2);
            g.deinit(gpa);
        }
    }.run, .{});
}
