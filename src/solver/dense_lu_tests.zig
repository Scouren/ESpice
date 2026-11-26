//! Tests of `dense_lu.zig`. Oracles: LAPACK's scaled residual (LAWN 41),
//! exact solutions of scaled identities, the textbook elimination written
//! out, and the error itself for singular and non-finite inputs.
//!
//! Contents (test fixtures only): `scaledResidual`

const std = @import("std");
const testing = std.testing;
const dense_lu = @import("dense_lu.zig");
const factorize = dense_lu.factorize;
const factorizeSolve = dense_lu.factorizeSolve;
const factorizeSolveNeg = dense_lu.factorizeSolveNeg;
const solveFactored = dense_lu.solveFactored;
const solveFactoredT = dense_lu.solveFactoredT;
const pinVoid = dense_lu.pinVoid;
const backSubstitute = dense_lu.test_access.backSubstitute;
const blocked_min = dense_lu.test_access.blocked_min;
const block = dense_lu.test_access.block;
const singular_tol = dense_lu.test_access.singular_tol;

// ---- private ----

/// LAPACK's scaled residual ||A x - b|| / (||A|| ||x|| n eps) in max norms,
/// with n max|a_ij| bounding ||A||; `transpose` checks A^T x = b.
fn scaledResidual(n: usize, a: []const f64, x: []const f64, b: []const f64, transpose: bool) f64 {
    var rmax: f64 = 0;
    var amax: f64 = 0;
    var xmax: f64 = 0;
    for (0..n) |i| {
        var ri = b[i];
        for (0..n) |j| {
            const aij = if (transpose) a[j * n + i] else a[i * n + j];
            ri -= aij * x[j];
            amax = @max(amax, @abs(aij));
        }
        rmax = @max(rmax, @abs(ri));
        xmax = @max(xmax, @abs(x[i]));
    }
    const nf: f64 = @floatFromInt(n);
    return rmax / (nf * amax * xmax * nf * std.math.floatEps(f64));
}

test "every entry point solves random systems, blocked and unblocked, and agrees on singular ones" {
    // A wrong solve scores ~1/(n eps), 1e13 and up.
    const thresh = 1e4;
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0xde45e);
    const r = prng.random();
    // Past blocked_min, with every panel tail length.
    for (0..2 * blocked_min + block + 1) |n| {
        const buf = try gpa.alloc(f64, 2 * n * n + 3 * n);
        defer gpa.free(buf);
        const a0 = buf[0 .. n * n];
        const a = buf[n * n .. 2 * n * n];
        const b = buf[2 * n * n ..][0..n];
        const x = buf[2 * n * n + n ..][0..n];
        const x2 = buf[2 * n * n + 2 * n ..][0..n];
        const piv = try gpa.alloc(u32, n);
        defer gpa.free(piv);
        for (a0) |*v| v.* = 2 * r.float(f64) - 1;
        for (b) |*v| v.* = 2 * r.float(f64) - 1;

        @memcpy(a, a0);
        try factorize(n, a, piv);
        solveFactored(n, a, piv, b, x);
        @memcpy(x2, b);
        solveFactored(n, a, piv, x2, x2);
        try testing.expectEqualSlices(u64, @ptrCast(x), @ptrCast(x2));
        if (n > 0) try testing.expect(scaledResidual(n, a0, x, b, false) <= thresh);
        solveFactoredT(n, a, piv, b, x);
        if (n > 0) try testing.expect(scaledResidual(n, a0, x, b, true) <= thresh);

        @memcpy(a, a0);
        try factorizeSolve(n, a, b, x);
        if (n > 0) try testing.expect(scaledResidual(n, a0, x, b, false) <= thresh);
        @memcpy(a, a0);
        try factorizeSolveNeg(n, a, b, x2);
        for (x, x2) |p, m| try testing.expect(m == -p);

        if (n == 0) continue;
        @memset(a, 0);
        try testing.expectError(error.Singular, factorize(n, a, piv));
        @memset(a, 0);
        try testing.expectError(error.Singular, factorizeSolve(n, a, b, x));
    }
}

test "a void unknown solves to x_i = b_i, blocked and unblocked (#160)" {
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x160);
    const r = prng.random();
    for ([_]usize{ 3, 2 * blocked_min + 1 }) |n| {
        const buf = try gpa.alloc(f64, 2 * n * n + 3 * n);
        defer gpa.free(buf);
        const a0 = buf[0 .. n * n];
        const a = buf[n * n .. 2 * n * n];
        const b = buf[2 * n * n ..][0..n];
        const x = buf[2 * n * n + n ..][0..n];
        const x2 = buf[2 * n * n + 2 * n ..][0..n];
        const piv = try gpa.alloc(u32, n);
        defer gpa.free(piv);
        for (a0, 0..) |*v, k| v.* = if (k / n == k % n) @as(f64, @floatFromInt(n)) else 2 * r.float(f64) - 1;
        for (b) |*v| v.* = 2 * r.float(f64) - 1;
        // Unknown 1 appears in no equation and equation 1 holds no unknown.
        for (0..n) |k| {
            a0[n + k] = 0;
            a0[k * n + 1] = 0;
        }
        @memcpy(a, a0);
        try testing.expectError(error.Singular, factorize(n, a, piv));
        @memcpy(a, a0);
        pinVoid(n, a);
        try factorize(n, a, piv);
        solveFactored(n, a, piv, b, x);
        @memcpy(a, a0);
        pinVoid(n, a);
        try factorizeSolve(n, a, b, x2);
        try testing.expectEqual(b[1], x[1]);
        try testing.expectEqual(b[1], x2[1]);
        // The other equations hold: A x = b with x_1 free.
        a0[n + 1] = 1;
        try testing.expect(scaledResidual(n, a0, x, b, false) <= 1e4);
        try testing.expect(scaledResidual(n, a0, x2, b, false) <= 1e4);
    }
}

test "the singular threshold is |pivot| < eps^2 exactly, blocked and unblocked" {
    const gpa = testing.allocator;
    for ([_]usize{ 3, blocked_min + 1 }) |n| {
        const buf = try gpa.alloc(f64, n * n + 2 * n);
        defer gpa.free(buf);
        const a = buf[0 .. n * n];
        const b = buf[n * n ..][0..n];
        const x = buf[n * n + n ..][0..n];
        const piv = try gpa.alloc(u32, n);
        defer gpa.free(piv);
        @memset(b, 1);
        // c I with c = eps^2 factors and solves to 1/c exactly; one ulp
        // below is singular.
        for ([_]f64{ singular_tol, std.math.nextAfter(f64, singular_tol, 0) }, [_]bool{ true, false }) |c, ok| {
            for (a, 0..) |*v, k| v.* = if (k / n == k % n) c else 0;
            if (factorizeSolve(n, a, b, x)) |_| {
                try testing.expect(ok);
                for (x) |v| try testing.expectEqual(1 / c, v);
            } else |_| try testing.expect(!ok);
            for (a, 0..) |*v, k| v.* = if (k / n == k % n) c else 0;
            try testing.expectEqual(ok, if (factorize(n, a, piv)) |_| true else |_| false);
        }
    }
}

test "a NaN or inf entry anywhere fails the factor, blocked and unblocked" {
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x7a7);
    const r = prng.random();
    for ([_]usize{ 1, 2, 5, blocked_min + 3 }) |n| for (0..20) |i| {
        const buf = try gpa.alloc(f64, 2 * n * n + 2 * n);
        defer gpa.free(buf);
        const a = buf[0 .. n * n];
        const a2 = buf[n * n ..][0 .. n * n];
        const b = buf[2 * n * n ..][0..n];
        const x = buf[2 * n * n + n ..][0..n];
        const piv = try gpa.alloc(u32, n);
        defer gpa.free(piv);
        for (a) |*v| v.* = 2 * r.float(f64) - 1;
        for (b) |*v| v.* = 1 + r.float(f64);
        // The diagonal first: a NaN pivot used to pass the eps^2 test.
        const at = if (i == 0) 0 else r.uintLessThan(usize, n * n);
        a[at] = if (i % 2 == 0) std.math.nan(f64) else -std.math.inf(f64);
        @memcpy(a2, a);
        try testing.expectError(error.Singular, factorizeSolve(n, a, b, x));
        try testing.expectError(error.Singular, factorize(n, a2, piv));
    };
}

test "below the crossover, factorize and the fused solve are bitwise the textbook elimination" {
    // Oracle: the textbook right-looking loop written out here: the first
    // largest pivot of the column, reciprocal-pivot multipliers stored in L,
    // each row updated in increasing column, the right-hand side carried
    // along. Every order below blocked_min, random entries, then the same
    // with a zero diagonal so that every step swaps.
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x5e9d);
    const r = prng.random();
    for (1..blocked_min) |n| for (0..2) |trial| {
        const buf = try gpa.alloc(f64, 3 * n * n + 3 * n);
        defer gpa.free(buf);
        const a0 = buf[0 .. n * n];
        const ao = buf[n * n .. 2 * n * n];
        const ak = buf[2 * n * n .. 3 * n * n];
        const b = buf[3 * n * n ..][0..n];
        const xo = buf[3 * n * n + n ..][0..n];
        const xk = buf[3 * n * n + 2 * n ..][0..n];
        const piv = try gpa.alloc(u32, 2 * n);
        defer gpa.free(piv);
        const po = piv[0..n];
        const pk = piv[n..];
        for (a0) |*v| v.* = 2 * r.float(f64) - 1;
        if (trial == 1) for (0..n) |i| {
            a0[i * n + i] = 0;
        };
        for (b) |*v| v.* = 2 * r.float(f64) - 1;

        @memcpy(ao, a0);
        @memcpy(xo, b);
        var singular = false;
        for (0..n) |k| {
            var p = k;
            for (k + 1..n) |i| {
                if (@abs(ao[i * n + k]) > @abs(ao[p * n + k])) p = i;
            }
            po[k] = @intCast(p);
            if (@abs(ao[p * n + k]) < singular_tol) {
                singular = true;
                break;
            }
            if (p != k) {
                for (0..n) |j| std.mem.swap(f64, &ao[k * n + j], &ao[p * n + j]);
                std.mem.swap(f64, &xo[k], &xo[p]);
            }
            const inv = 1.0 / ao[k * n + k];
            for (k + 1..n) |i| {
                const f = ao[i * n + k] * inv;
                ao[i * n + k] = f;
                for (k + 1..n) |j| ao[i * n + j] -= f * ao[k * n + j];
                xo[i] -= f * xo[k];
            }
        }

        @memcpy(ak, a0);
        if (factorize(n, ak, pk)) |_| {
            try testing.expect(!singular);
            try testing.expectEqualSlices(u32, po, pk);
            try testing.expectEqualSlices(u64, @ptrCast(ao), @ptrCast(ak));
        } else |_| try testing.expect(singular);

        @memcpy(ak, a0);
        if (factorizeSolve(n, ak, b, xk)) |_| {
            try testing.expect(!singular);
            backSubstitute(n, ao, xo);
            try testing.expectEqualSlices(u64, @ptrCast(xo), @ptrCast(xk));
        } else |_| try testing.expect(singular);
    };
}
