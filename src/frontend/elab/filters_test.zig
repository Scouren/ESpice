//! Tests of `filters.zig`: a `pole` form multiplied out and a transfer's
//! properness. Oracles: language.md "Behavioural sources" (a `pole`'s
//! transfer gain·(s − z1)…/((s − p1)…), each root s = −α + j2πf) and the
//! old pass's rules (net_filters.zig `addLaplace`, `addPole`), each
//! polynomial expanded by hand; the DC gain num0/den0 and the pole as
//! the transfer's own facts.

const std = @import("std");
const testing = std.testing;
const filters = @import("filters.zig");

test "one pole: gain/(s + 1000), a DC gain of gain/1000 and a pole at s = -1000" {
    // Oracle: by hand. pole(v, 2, poles=[(1k, 0)]): the root s = -1000,
    // so the transfer is 2/(s + 1000): num [2], den [1000, 1]. Its DC
    // gain 2/1000 and its pole, the root of den, -den0/den1 = -1000.
    var num: [1]f64 = undefined;
    var den: [2]f64 = undefined;
    try filters.multiply(2, &.{}, &.{ 1000, 0 }, &num, &den);
    try testing.expectEqualSlices(f64, &.{2}, &num);
    try testing.expectEqualSlices(f64, &.{ 1000, 1 }, &den);
    try testing.expectEqual(0.002, num[0] / den[0]);
    try testing.expectEqual(-1000, -den[0] / den[1]);
}

test "two real poles and a zero: 4(s + 3)/((s + 1)(s + 2)), in the order written" {
    // Oracle: by hand. (s + 3) = 3 + s; (s + 1)(s + 2) = 2 + 3s + s^2.
    // num = 4·[3, 1] = [12, 4]; the DC gain 12/2 = 6 = 4·3/(1·2).
    var num: [2]f64 = undefined;
    var den: [3]f64 = undefined;
    try filters.multiply(4, &.{ 3, 0 }, &.{ 1, 0, 2, 0 }, &num, &den);
    try testing.expectEqualSlices(f64, &.{ 12, 4 }, &num);
    try testing.expectEqualSlices(f64, &.{ 2, 3, 1 }, &den);
    try testing.expectEqual(6, num[0] / den[0]);
}

test "a complex pair: (s - r)(s - conj r) = s^2 + 2a s + a^2 + w^2, real coefficients" {
    // Oracle: by hand. Roots -1 ± j2π (α 1, f ±1 Hz): the product is
    // s^2 + 2s + 1 + (2π)^2. The relative tolerance is one rounding of
    // the square and one of the sum.
    var num: [1]f64 = undefined;
    var den: [3]f64 = undefined;
    try filters.multiply(1, &.{}, &.{ 1, 1, 1, -1 }, &num, &den);
    try testing.expectEqual(1, num[0]);
    try testing.expectApproxEqRel(1 + 4 * std.math.pi * std.math.pi, den[0], 1e-15);
    try testing.expectEqual(2, den[1]);
    try testing.expectEqual(1, den[2]);
}

test "a complex root without its conjugate is refused" {
    // Oracle: net_filters.zig `rootProduct` (UnpairedPoleRoot): a complex
    // root alone gives no real transfer.
    var num: [1]f64 = undefined;
    var den: [2]f64 = undefined;
    try testing.expectError(error.UnpairedRoot, filters.multiply(1, &.{}, &.{ 1, 1 }, &num, &den));
    var den3: [3]f64 = undefined;
    try testing.expectError(error.UnpairedRoot, filters.multiply(1, &.{}, &.{ 1, 1, 2, -1 }, &num, &den3));
}

test "proper: trailing zeros dropped, a denominator left, a numerator no longer" {
    // Oracle: net_filters.zig `addLaplace`, by hand.
    try testing.expect(filters.proper(&.{ 1, 0, 0 }, &.{1}));
    try testing.expect(filters.proper(&.{ 0, 0 }, &.{ 1, 1 }));
    try testing.expect(!filters.proper(&.{ 1, 2 }, &.{1}));
    try testing.expect(!filters.proper(&.{1}, &.{ 0, 0 }));
}
