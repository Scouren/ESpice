//! D2 step 2 tests: the vector finite check against its scalar oracle.
//! Oracles: `allFiniteScalar` for the differential test (a different form
//! of the same question: one `isFinite` per value), and verdicts written by
//! hand for the oracle itself.

const std = @import("std");
const testing = std.testing;
const finite = @import("finite.zig");

test "allFiniteScalar: the oracle, on verdicts written by hand" {
    try testing.expect(finite.allFiniteScalar(&.{}));
    try testing.expect(finite.allFiniteScalar(&.{ 0, -0.0, 1.0e308, -1.0e-308, 4.9e-324 }));
    try testing.expect(!finite.allFiniteScalar(&.{ 1, std.math.nan(f64), 3 }));
    try testing.expect(!finite.allFiniteScalar(&.{ 1, 2, std.math.inf(f64) }));
    try testing.expect(!finite.allFiniteScalar(&.{-std.math.inf(f64)}));
}

test "allFinite agrees with the scalar oracle for every length and every place a bad value can sit" {
    // Oracle: allFiniteScalar. Seeded random finite values; lengths from 0
    // to past four blocks, so no length class is missed (a multiple of the
    // vector width, one less, one more); each of NaN, +inf and -inf at
    // every index, so every block boundary and the tail are hit.
    var prng = std.Random.DefaultPrng.init(0x5eed_d2);
    const random = prng.random();
    var buf: [4 * 64 + 3]f64 = undefined;
    const top = 4 * finite.lanes + 3;
    try testing.expect(top <= buf.len);
    const bads = [_]f64{ std.math.nan(f64), std.math.inf(f64), -std.math.inf(f64) };
    var cases: usize = 0;
    for (0..top + 1) |len| {
        const values = buf[0..len];
        for (values) |*v| v.* = (random.float(f64) - 0.5) * 1.0e300;
        try testing.expectEqual(finite.allFiniteScalar(values), finite.allFinite(values));
        try testing.expect(finite.allFinite(values));
        for (0..len) |at| {
            for (bads) |bad| {
                const keep = values[at];
                values[at] = bad;
                try testing.expectEqual(finite.allFiniteScalar(values), finite.allFinite(values));
                try testing.expect(!finite.allFinite(values));
                values[at] = keep;
                cases += 1;
            }
        }
    }
    // Every (length, index, bad value) triple ran: 3 * top * (top + 1) / 2.
    try testing.expectEqual(3 * top * (top + 1) / 2, cases);
}

test "allFinite: the largest and the smallest finite values are finite" {
    // Oracle: by hand; a full block of extremes, where `x - x` must be 0.
    var values: [64]f64 = undefined;
    for (&values, 0..) |*v, k| v.* = if (k % 2 == 0) std.math.floatMax(f64) else -std.math.floatTrueMin(f64);
    try testing.expect(finite.allFinite(&values));
    try testing.expect(finite.allFinite(values[0..finite.lanes]));
}
