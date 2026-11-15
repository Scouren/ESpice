//! Tests of `ComplexLaneLu(W)`: the scaled residual of each lane's solves.
//! Test code only. In: nothing. Out: test verdicts. Cites nothing.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const SparseLu = @import("../sparse_lu.zig").SparseLu;
const ComplexLaneLu = @import("clu.zig").ComplexLaneLu;

fn expectComplexLanes(comptime W: usize) !void {
    const gpa = testing.allocator;
    const L = ComplexLaneLu(W);
    const Sys = SparseLu.test_access.TestSystem;
    var prng = std.Random.DefaultPrng.init(0xc0de);
    const r = prng.random();
    var solved: usize = 0;
    for (0..64) |t| {
        const n: u32 = @intCast(2 + t % 20);
        const sys = try Sys.init(gpa, r, n, 0.3);
        defer sys.deinit(gpa);
        const nnz = sys.vals.len;
        const q = try gpa.alloc(u32, n);
        defer gpa.free(q);
        for (q, 0..) |*c, i| c.* = @intCast(i);
        var base = try SparseLu.init(gpa, n, sys.col_ptr, q);
        defer base.deinit(gpa);
        // The tape: the real proxy of moduli, as freq_solve lays it.
        const im = try gpa.alloc([W]f64, nnz);
        defer gpa.free(im);
        const re = try gpa.alloc([W]f64, nnz);
        defer gpa.free(re);
        for (re, im, sys.vals) |*a, *b, v| for (0..W) |l| {
            a[l] = v * (0.9 + 0.2 * r.float(f64));
            b[l] = (2 * r.float(f64) - 1) * @abs(v);
        };
        const proxy = try gpa.alloc(f64, nnz);
        defer gpa.free(proxy);
        for (proxy, re, im) |*p, a, b| p.* = std.math.hypot(a[0], b[0]);
        base.factor(gpa, sys.col_ptr, sys.row_idx, proxy, 1e-3) catch continue;
        var ll = try L.init(gpa, &base);
        defer ll.deinit(gpa);
        // The last lane gets a NaN (W > 1): it must fail.
        if (W > 1) im[r.uintLessThan(usize, nnz)][W - 1] = std.math.nan(f64);
        const pr = try gpa.alloc(L.V, nnz);
        defer gpa.free(pr);
        const pi = try gpa.alloc(L.V, nnz);
        defer gpa.free(pi);
        for (pr, pi, re, im) |*a, *b, x, y| {
            a.* = x;
            b.* = y;
        }
        const bad = ll.refactor(L.Plane{ .col_ptr = sys.col_ptr, .re = pr, .im = pi }, 1e-3);
        if (W > 1) try testing.expect((bad >> (W - 1)) & 1 != 0);
        for (ll.wr, ll.wi) |a, b| try testing.expect(@reduce(.And, a == @as(L.V, @splat(0))) and @reduce(.And, b == @as(L.V, @splat(0))));
        const v = try gpa.alloc(L.V, 4 * @as(usize, n));
        defer gpa.free(v);
        const br = v[0..n];
        const bi = v[n .. 2 * n];
        const xr = v[2 * n .. 3 * n];
        const xi = v[3 * n ..];
        for (br, bi) |*a, *b| {
            a.* = @splat(2 * r.float(f64) - 1);
            b.* = @splat(2 * r.float(f64) - 1);
        }
        const A = struct {
            fn at(vec: L.V, l: usize) f64 {
                const arr: [W]f64 = vec;
                return arr[l];
            }
        }.at;
        for ([_]bool{ false, true }) |herm| {
            if (herm) ll.solveH(br, bi, xr, xi) else ll.solve(br, bi, xr, xi);
            for (0..W) |l| {
                if ((bad >> @intCast(l)) & 1 != 0) continue;
                solved += 1;
                // Residual b - op(A) x, scaled by |A||x| + |b|.
                var worst: f64 = 0;
                const res = try gpa.alloc(f64, 3 * @as(usize, n));
                defer gpa.free(res);
                const rr = res[0..n];
                const ri = res[n .. 2 * n];
                const sc = res[2 * n ..];
                for (0..n) |i| {
                    rr[i] = A(br[i], l);
                    ri[i] = A(bi[i], l);
                    sc[i] = @abs(A(br[i], l)) + @abs(A(bi[i], l));
                }
                for (0..n) |j| for (sys.col_ptr[j]..sys.col_ptr[j + 1]) |p| {
                    const i = sys.row_idx[p];
                    const ar = re[p][l];
                    const ai = if (herm) -im[p][l] else im[p][l];
                    const row = if (herm) j else i;
                    const col = if (herm) i else j;
                    rr[row] -= ar * A(xr[col], l) - ai * A(xi[col], l);
                    ri[row] -= ar * A(xi[col], l) + ai * A(xr[col], l);
                    sc[row] += (@abs(ar) + @abs(ai)) * (@abs(A(xr[col], l)) + @abs(A(xi[col], l)));
                };
                for (0..n) |i| worst = @max(worst, (@abs(rr[i]) + @abs(ri[i])) / sc[i]);
                try testing.expect(worst < 1e-12);
            }
        }
    }
    try testing.expect(solved > 20 * @as(usize, @max(W - 1, 1)));
}

test "ComplexLaneLu solves A x = b and A^H x = b on random complex systems; bad lanes are masked" {
    // W = 8 is the AVX-512 width (TODO 9.7): built and checked here even
    // on AVX2 hosts, where it lowers to two registers per vector.
    inline for (.{ 1, 4, 8 }) |w| try expectComplexLanes(w);
}
